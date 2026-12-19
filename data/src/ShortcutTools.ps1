# ============================================================
#  ShortcutTools.ps1 - .lnk scanning, parsing, icon updating
#  Uses native WScript.Shell COM (no WinForms / no WPF)
# ============================================================

$script:WshShell = $null

function Get-EmulatorLauncherFamily {
    <#
        Returns the emulator family for a plain launcher shortcut target.
        Shortcuts with arguments are ROM/game launch commands, not app launchers.
    #>
    param([string]$TargetPath = '',[string]$Arguments = '')
    if ([string]::IsNullOrWhiteSpace($TargetPath) -or -not [string]::IsNullOrWhiteSpace($Arguments)) { return '' }
    $leaf = [System.IO.Path]::GetFileNameWithoutExtension($TargetPath)
    switch -Regex ($leaf) {
        '^(?i:cemu)(?:[-_].*)?$' { return 'cemu' }
        '^(?i:ryujinx|ryubing)$' { return 'ryujinx' }
        '^(?i:eden)$' { return 'eden' }
        '^(?i:yuzu)$' { return 'yuzu' }
        '^(?i:dolphin)(?:-qt)?$' { return 'dolphin' }
        '^(?i:mgba)$' { return 'mgba' }
        '^(?i:melonds)$' { return 'melonds' }
        '^(?i:azahar)$' { return 'azahar' }
        '^(?i:citra)(?:-qt)?$' { return 'citra' }
        '^(?i:pcsx2)(?:-qt)?$' { return 'pcsx2' }
    }
    return ''
}

function Get-WshShell {
    if ($null -eq $script:WshShell) {
        $script:WshShell = New-Object -ComObject WScript.Shell
    }
    return $script:WshShell
}

function Get-Shortcuts {
    param([Parameter(Mandatory)][string]$Folder)
    $results=New-Object System.Collections.Generic.List[object]
    $files=@(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue | Where-Object {$_.Extension -in @('.lnk','.url')})
    $wsh=Get-WshShell
    foreach($file in $files){
        try{
            if($file.Extension -ieq '.url'){
                $info=Get-InternetShortcutInfo -Path $file.FullName
                if(-not (Test-SupportedLauncherUri -Url $info.Url)){Write-Log "Unsupported URL protocol: $($info.Url)" 'WARN';continue}
                $results.Add([PSCustomObject]@{
                    Path=$info.Path;Name=$info.Name;Target=$info.Url;Arguments='';WorkingDirectory=(Split-Path -Parent $info.Path)
                    IconLocation=if($info.IconFile){'"'+$info.IconFile+'",'+$info.IconIndex}else{''}
                    InternetUrl=$info.Url;IsInternetShortcut=$true;NormalizedName=$null;Status='Pending';Detail='Native Internet Shortcut'
                })
            } else {
                $lnk=$wsh.CreateShortcut($file.FullName)
                $results.Add([PSCustomObject]@{
                    Path=$file.FullName;Name=[IO.Path]::GetFileNameWithoutExtension($file.Name);Target=[string]$lnk.TargetPath
                    Arguments=[string]$lnk.Arguments;WorkingDirectory=[string]$lnk.WorkingDirectory;IconLocation=[string]$lnk.IconLocation
                    NormalizedName=$null;Status='Pending';Detail='';IsGeneratedFileShortcut=$false
                })
            }
        } catch {
            $results.Add([PSCustomObject]@{Path=$file.FullName;Name=[IO.Path]::GetFileNameWithoutExtension($file.Name);Target='';Arguments='';WorkingDirectory='';IconLocation='';NormalizedName=$null;Status='Failed';Detail=$_.Exception.Message})
        }
    }
    return $results
}

function Test-ValidIcoFile {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { return $false }
    try {
        $stream = [System.IO.File]::OpenRead($Path)
        try {
            if ($stream.Length -lt 22) { return $false }
            $header = New-Object byte[] 6
            if ($stream.Read($header,0,6) -ne 6) { return $false }
            $count = [BitConverter]::ToUInt16($header,4)
            return ($header[0] -eq 0 -and $header[1] -eq 0 -and $header[2] -eq 1 -and $header[3] -eq 0 -and $count -gt 0)
        } finally { $stream.Dispose() }
    } catch { return $false }
}

function Get-ShortcutIconPathFromLocation {
    param([AllowEmptyString()][string]$IconLocation)
    if ([string]::IsNullOrWhiteSpace($IconLocation)) { return '' }
    $value = $IconLocation.Trim()
    if ($value -match '^"(?<path>.*)",-?\d+$') { return [string]$matches['path'] }
    if ($value -match '^(?<path>.*),-?\d+$') { return ([string]$matches['path']).Trim('"') }
    return $value.Trim('"')
}

function Test-ShortcutAccessDeniedException {
    param([Parameter(Mandatory)][System.Exception]$Exception)
    $current = $Exception
    while ($null -ne $current) {
        if ($current -is [System.UnauthorizedAccessException] -or
            $current -is [System.Security.SecurityException]) {
            return $true
        }
        try {
            if (([int]$current.HResult -band 0xFFFF) -eq 5) { return $true }
        } catch { }
        if ([string]$current.Message -match '(?i)(access is denied|access denied|permission denied|unauthorized access|e_accessdenied)') {
            return $true
        }
        $current = $current.InnerException
    }
    return $false
}

function Test-CurrentProcessIsAdministrator {
    try {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Invoke-ElevatedShortcutIconUpdates {
    <#
        Applies a batch of existing .lnk icon changes in one elevated Windows
        PowerShell process. It accepts either a new ICO path or an exact prior
        IconLocation string for Undo/Restore. The parent app stays unelevated.
    #>
    param([Parameter(Mandatory)][object[]]$Updates)

    $payload = @(
        foreach ($update in $Updates) {
            $shortcutPath = [System.IO.Path]::GetFullPath([string]$update.ShortcutPath)
            if ([System.IO.Path]::GetExtension($shortcutPath) -ine '.lnk') {
                throw "Elevated shortcut update accepts only existing .lnk files: $shortcutPath"
            }
            if (-not (Test-Path -LiteralPath $shortcutPath -PathType Leaf)) {
                throw "Shortcut not found: $shortcutPath"
            }
            if ($update.PSObject.Properties.Name -contains 'IconLocation') {
                $iconLocation = [string]$update.IconLocation
                $expectedIconPath = ''
            } else {
                $icoPath = [System.IO.Path]::GetFullPath([string]$update.IcoPath)
                if (-not (Test-ValidIcoFile -Path $icoPath)) {
                    throw "Icon file is missing or invalid: $icoPath"
                }
                $iconLocation = '"' + $icoPath + '",0'
                $expectedIconPath = $icoPath
            }
            [PSCustomObject]@{
                ShortcutPath = $shortcutPath
                IconLocation = $iconLocation
                ExpectedIconPath = $expectedIconPath
            }
        }
    )
    if ($payload.Count -eq 0) { return @() }

    $tempFolder = Join-Path ([System.IO.Path]::GetTempPath()) ('GIS-Elevated-Icons-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempFolder -Force -ErrorAction Stop | Out-Null
    # Standard-user UAC prompts may request credentials for a different local
    # administrator account. Grant the Administrators group access to this
    # short-lived exchange folder so that account can read the payload and
    # return the verified result without granting access to the full user TEMP.
    try {
        $tempAcl = Get-Acl -LiteralPath $tempFolder -ErrorAction Stop
        $adminSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
        $adminRule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $adminSid,
            [System.Security.AccessControl.FileSystemRights]::Modify,
            ([System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit),
            [System.Security.AccessControl.PropagationFlags]::None,
            [System.Security.AccessControl.AccessControlType]::Allow
        )
        [void]$tempAcl.AddAccessRule($adminRule)
        Set-Acl -LiteralPath $tempFolder -AclObject $tempAcl -ErrorAction Stop
    } catch {
        Remove-Item -LiteralPath $tempFolder -Recurse -Force -ErrorAction SilentlyContinue
        throw "Could not prepare the temporary elevated-update exchange folder: $($_.Exception.Message)"
    }
    $payloadPath = Join-Path $tempFolder 'updates.json'
    $resultPath = Join-Path $tempFolder 'results.json'

    try {
        $json = ConvertTo-Json -InputObject @($payload) -Depth 5 -Compress
        [System.IO.File]::WriteAllText($payloadPath,$json,(New-Object System.Text.UTF8Encoding($false)))

        $payloadLiteral = "'" + $payloadPath.Replace("'","''") + "'"
        $resultLiteral = "'" + $resultPath.Replace("'","''") + "'"
        $childScript = @'
$ErrorActionPreference = 'Stop'
$payloadPath = __GIS_PAYLOAD_PATH__
$resultPath = __GIS_RESULT_PATH__
$results = New-Object 'System.Collections.Generic.List[object]'
$wsh = $null
try {
    $updates = @(ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($payloadPath)))
    $wsh = New-Object -ComObject WScript.Shell
    foreach ($update in $updates) {
        $link = $null
        $verify = $null
        $attributes = $null
        $wasReadOnly = $false
        $shortcutPath = [string]$update.ShortcutPath
        try {
            $shortcutPath = [System.IO.Path]::GetFullPath($shortcutPath)
            if ([System.IO.Path]::GetExtension($shortcutPath) -ine '.lnk') { throw 'Only .lnk shortcuts can be updated by this helper.' }
            if (-not (Test-Path -LiteralPath $shortcutPath -PathType Leaf)) { throw "Shortcut not found: $shortcutPath" }

            $attributes = [System.IO.File]::GetAttributes($shortcutPath)
            $wasReadOnly = (($attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0)
            if ($wasReadOnly) {
                [System.IO.File]::SetAttributes($shortcutPath,($attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
            }

            $link = $wsh.CreateShortcut($shortcutPath)
            $originalTarget = [string]$link.TargetPath
            $originalArguments = [string]$link.Arguments
            $originalWorkingDirectory = [string]$link.WorkingDirectory
            $originalDescription = [string]$link.Description
            $originalHotkey = [string]$link.Hotkey
            $originalWindowStyle = [int]$link.WindowStyle
            $link.IconLocation = [string]$update.IconLocation
            $link.Save()
            if ($null -ne $link -and [System.Runtime.InteropServices.Marshal]::IsComObject($link)) {
                [void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($link)
            }
            $link = $null

            $verify = $wsh.CreateShortcut($shortcutPath)
            if ([string]$verify.TargetPath -ne $originalTarget -or
                [string]$verify.Arguments -ne $originalArguments -or
                [string]$verify.WorkingDirectory -ne $originalWorkingDirectory -or
                [string]$verify.Description -ne $originalDescription -or
                [string]$verify.Hotkey -ne $originalHotkey -or
                [int]$verify.WindowStyle -ne $originalWindowStyle) {
                throw "Shortcut launch settings changed unexpectedly: $shortcutPath"
            }

            $persistedIcon = [string]$verify.IconLocation
            if (-not [string]::IsNullOrWhiteSpace([string]$update.ExpectedIconPath)) {
                $persistedPath = $persistedIcon
                if ($persistedIcon -match '^"(?<path>.*)",-?\d+$') {
                    $persistedPath = [string]$matches['path']
                } elseif ($persistedIcon -match '^(?<path>.*),-?\d+$') {
                    $persistedPath = ([string]$matches['path']).Trim('"')
                } else {
                    $persistedPath = $persistedIcon.Trim('"')
                }
                if ($persistedPath -ine [string]$update.ExpectedIconPath) {
                    throw "Windows did not persist the new icon location. Expected '$([string]$update.ExpectedIconPath)', received '$persistedIcon'."
                }
            } elseif ($persistedIcon -cne [string]$update.IconLocation) {
                throw "Windows did not restore the previous icon location. Expected '$([string]$update.IconLocation)', received '$persistedIcon'."
            }

            $results.Add([PSCustomObject]@{ ShortcutPath = $shortcutPath; Success = $true; Error = '' })
        } catch {
            $results.Add([PSCustomObject]@{ ShortcutPath = $shortcutPath; Success = $false; Error = $_.Exception.Message })
        } finally {
            foreach ($comObject in @($verify,$link)) {
                if ($null -ne $comObject) {
                    try {
                        if ([System.Runtime.InteropServices.Marshal]::IsComObject($comObject)) {
                            [void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($comObject)
                        }
                    } catch { }
                }
            }
            if ($wasReadOnly -and $null -ne $attributes -and
                (Test-Path -LiteralPath $shortcutPath -PathType Leaf)) {
                try { [System.IO.File]::SetAttributes($shortcutPath,$attributes) } catch { }
            }
        }
    }
} catch {
    $results.Add([PSCustomObject]@{ ShortcutPath = ''; Success = $false; Error = $_.Exception.Message })
} finally {
    if ($null -ne $wsh -and [System.Runtime.InteropServices.Marshal]::IsComObject($wsh)) {
        try { [void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($wsh) } catch { }
    }
}
$resultJson = ConvertTo-Json -InputObject @($results.ToArray()) -Depth 5 -Compress
[System.IO.File]::WriteAllText($resultPath,$resultJson,(New-Object System.Text.UTF8Encoding($false)))
if (@($results | Where-Object { -not $_.Success }).Count -gt 0) { exit 2 }
exit 0
'@
        $childScript = $childScript.Replace('__GIS_PAYLOAD_PATH__',$payloadLiteral).Replace('__GIS_RESULT_PATH__',$resultLiteral)
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($childScript))
        $windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if (-not (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf)) {
            $command = Get-Command powershell.exe -ErrorAction Stop
            $windowsPowerShell = $command.Source
        }
        $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand ' + $encoded
        Write-Log "Requesting one administrator approval to update or restore $($payload.Count) protected shortcut(s)." 'WARN' $true
        $process = Start-Process -FilePath $windowsPowerShell -ArgumentList $arguments -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop

        if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
            if ($process.ExitCode -eq 1223) {
                throw 'Administrator approval was cancelled. No protected shortcuts were changed.'
            }
            throw "The elevated shortcut helper did not return a result (exit code $($process.ExitCode))."
        }
        $resultJson = [System.IO.File]::ReadAllText($resultPath)
        return ,@(ConvertFrom-Json -InputObject $resultJson)
    } catch {
        if ($_.Exception.Message -match '(?i)(cancel|denied|0x80070005|elevation)') {
            throw "Administrator approval was not completed. Protected shortcuts were left unchanged. $($_.Exception.Message)"
        }
        throw "Elevated shortcut update failed. $($_.Exception.Message)"
    } finally {
        try { Remove-Item -LiteralPath $tempFolder -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}
function Set-ShortcutIcon {
    <#
        Changes only IconLocation and verifies the persisted value.
        Normal user-level writes stay unelevated; protected paths are queued
        by the apply pipeline for one optional, batched UAC approval.
    #>
    param(
        [Parameter(Mandatory)][string]$ShortcutPath,
        [Parameter(Mandatory)][string]$IcoPath,
        [ValidateRange(1,6)][int]$MaxAttempts = 4
    )
    if (-not (Test-Path -LiteralPath $ShortcutPath -PathType Leaf)) { throw "Shortcut not found: $ShortcutPath" }
    if (-not (Test-ValidIcoFile -Path $IcoPath)) { throw "Icon file is missing or invalid: $IcoPath" }

    $fullShortcut = [System.IO.Path]::GetFullPath($ShortcutPath)
    $fullIco = [System.IO.Path]::GetFullPath($IcoPath)
    $lastError = ''
    $accessDenied = $false
    for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++) {
        $wsh = $null; $link = $null; $verifyShell = $null; $verify = $null
        $originalAttributes = $null; $wasReadOnly = $false
        try {
            if (-not (Test-Path -LiteralPath $fullShortcut -PathType Leaf)) { throw "Shortcut disappeared before icon update: $fullShortcut" }
            $originalAttributes = [System.IO.File]::GetAttributes($fullShortcut)
            $wasReadOnly = (($originalAttributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0)
            if ($wasReadOnly) {
                [System.IO.File]::SetAttributes($fullShortcut, ($originalAttributes -band (-bnot [System.IO.FileAttributes]::ReadOnly)))
            }

            $wsh = New-Object -ComObject WScript.Shell
            $link = $wsh.CreateShortcut($fullShortcut)
            $originalTarget = [string]$link.TargetPath
            $originalArguments = [string]$link.Arguments
            $originalWorkingDirectory = [string]$link.WorkingDirectory
            $originalDescription = [string]$link.Description
            $originalHotkey = [string]$link.Hotkey
            $originalWindowStyle = [int]$link.WindowStyle
            $link.IconLocation = '"' + $fullIco + '",0'
            $link.Save()

            if ($null -ne $link -and [System.Runtime.InteropServices.Marshal]::IsComObject($link)) {
                [void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($link)
            }
            $link = $null
            if ($null -ne $wsh -and [System.Runtime.InteropServices.Marshal]::IsComObject($wsh)) {
                [void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($wsh)
            }
            $wsh = $null

            Start-Sleep -Milliseconds (100 + (100 * $attempt))
            $verifyShell = New-Object -ComObject WScript.Shell
            $verify = $verifyShell.CreateShortcut($fullShortcut)
            if ([string]$verify.TargetPath -ne $originalTarget -or
                [string]$verify.Arguments -ne $originalArguments -or
                [string]$verify.WorkingDirectory -ne $originalWorkingDirectory -or
                [string]$verify.Description -ne $originalDescription -or
                [string]$verify.Hotkey -ne $originalHotkey -or
                [int]$verify.WindowStyle -ne $originalWindowStyle) {
                throw "Shortcut launch settings changed unexpectedly while updating its icon: $fullShortcut"
            }
            $persistedIcon = Get-ShortcutIconPathFromLocation -IconLocation ([string]$verify.IconLocation)
            if ($persistedIcon -ine $fullIco) {
                throw "Windows did not persist the new icon location. Expected '$fullIco', received '$([string]$verify.IconLocation)'."
            }
            if ($attempt -gt 1) {
                Write-Log "Shortcut icon update succeeded on retry $attempt/${MaxAttempts}: $fullShortcut" 'WARN'
            }
            return $true
        } catch {
            $lastError = $_.Exception.Message
            if (Test-ShortcutAccessDeniedException -Exception $_.Exception) {
                $accessDenied = $true
                break
            }
            if ($attempt -lt $MaxAttempts) {
                Write-Log "Shortcut icon update attempt $attempt/$MaxAttempts failed for '$fullShortcut': $lastError. Retrying with a fresh Shell COM object." 'WARN'
                Start-Sleep -Milliseconds (250 * $attempt)
            }
        } finally {
            foreach ($comObject in @($verify,$verifyShell,$link,$wsh)) {
                if ($null -ne $comObject) {
                    try {
                        if ([System.Runtime.InteropServices.Marshal]::IsComObject($comObject)) {
                            [void][System.Runtime.InteropServices.Marshal]::FinalReleaseComObject($comObject)
                        }
                    } catch { }
                }
            }
            if ($wasReadOnly -and $null -ne $originalAttributes -and (Test-Path -LiteralPath $fullShortcut -PathType Leaf)) {
                try { [System.IO.File]::SetAttributes($fullShortcut, $originalAttributes) } catch {
                    Write-Log "Could not restore original file attributes after updating '$fullShortcut': $($_.Exception.Message)" 'WARN'
                }
            }
        }
    }
    if ($accessDenied) {
        throw [System.UnauthorizedAccessException]::new("ACCESS_DENIED: $lastError")
    }
    throw "Could not persist the custom icon after $MaxAttempts attempts: $fullShortcut. Last error: $lastError"
}

function Set-FileCustomIconShortcut {
    <#
        Creates a standard Windows .lnk beside an executable, script, ROM or
        other file whose Explorer icon cannot be individually customized.
        ROMs use their registered Windows emulator association by default.
        A detected emulator profile can override the launch target/arguments.
    #>
    param(
        [Parameter(Mandatory)][string]$FilePath,
        [Parameter(Mandatory)][string]$ShortcutPath,
        [Parameter(Mandatory)][string]$IcoPath,
        [string]$LaunchTargetPath = '',
        [string]$LaunchArguments = '',
        [string]$LaunchWorkingDirectory = ''
    )
    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) { throw "Source file not found: $FilePath" }
    if (-not (Test-ValidIcoFile -Path $IcoPath)) { throw "Icon file is missing or invalid: $IcoPath" }

    $fullFile = [System.IO.Path]::GetFullPath($FilePath)
    $fullIco = [System.IO.Path]::GetFullPath($IcoPath)
    $extension = [System.IO.Path]::GetExtension($fullFile).ToLowerInvariant()
    $directory = [System.IO.Path]::GetDirectoryName($fullFile)
    $shell = Get-WshShell
    $link = $shell.CreateShortcut($ShortcutPath)

    if (-not [string]::IsNullOrWhiteSpace($LaunchTargetPath)) {
        if (-not (Test-Path -LiteralPath $LaunchTargetPath -PathType Leaf)) { throw "Configured emulator or launcher was not found: $LaunchTargetPath" }
        $link.TargetPath = [System.IO.Path]::GetFullPath($LaunchTargetPath)
        $link.Arguments = [string]$LaunchArguments
        $link.WorkingDirectory = if (-not [string]::IsNullOrWhiteSpace($LaunchWorkingDirectory)) { $LaunchWorkingDirectory } else { [System.IO.Path]::GetDirectoryName($LaunchTargetPath) }
    } elseif ($extension -in @('.ps1','.psm1','.psd1')) {
        $psExe = $null
        try { $psExe = (Get-Command pwsh.exe -ErrorAction Stop).Source } catch { }
        if ([string]::IsNullOrWhiteSpace($psExe)) {
            try { $psExe = (Get-Command powershell.exe -ErrorAction Stop).Source } catch { }
        }
        if ([string]::IsNullOrWhiteSpace($psExe)) { throw 'PowerShell executable was not found.' }
        $link.TargetPath = $psExe
        $link.Arguments = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + $fullFile + '"'
        $link.WorkingDirectory = $directory
    } elseif ($extension -in @('.bat','.cmd')) {
        $cmdExe = [string]$env:ComSpec
        if ([string]::IsNullOrWhiteSpace($cmdExe)) { $cmdExe = Join-Path $env:SystemRoot 'System32\cmd.exe' }
        $link.TargetPath = $cmdExe
        $link.Arguments = '/d /c ""' + $fullFile + '""'
        $link.WorkingDirectory = $directory
    } else {
        # ShellExecute opens ROMs and other registered document/file types
        # with their Windows default application (e.g. an installed emulator).
        $link.TargetPath = $fullFile
        $link.Arguments = ''
        $link.WorkingDirectory = $directory
    }

    $link.IconLocation = "$fullIco,0"
    $link.Save()

    if (-not (Test-Path -LiteralPath $ShortcutPath -PathType Leaf)) { throw "Windows did not create the shortcut: $ShortcutPath" }
    $verify = $shell.CreateShortcut($ShortcutPath)
    if (([string]$verify.IconLocation -split ',')[0].Trim('"') -ine $fullIco) {
        throw "Windows did not persist the custom icon on: $ShortcutPath"
    }
    if (-not [string]::IsNullOrWhiteSpace($LaunchTargetPath)) {
        if ([string]$verify.TargetPath -ine [System.IO.Path]::GetFullPath($LaunchTargetPath) -or
            [string]$verify.Arguments -ne [string]$LaunchArguments) {
            throw "The emulator launch command was not saved correctly: $ShortcutPath"
        }
    } elseif ($extension -notin @('.ps1','.psm1','.psd1','.bat','.cmd')) {
        if ([string]$verify.TargetPath -ine $fullFile) { throw "The file association target was not saved correctly: $ShortcutPath" }
    }
}

function Get-CurrentIconFile {
    <#
        Extracts the file part of an IconLocation string ("C:\path\x.ico,0").
        Returns $null when the icon lives inside an EXE/DLL or path is empty.
    #>
    param([string]$IconLocation)

    if ([string]::IsNullOrWhiteSpace($IconLocation)) { return $null }

    $pathPart = ($IconLocation -split ',')[0].Trim().Trim('"')
    if ([string]::IsNullOrWhiteSpace($pathPart)) { return $null }

    $ext = [System.IO.Path]::GetExtension($pathPart).ToLowerInvariant()
    if ($ext -ne '.ico') { return $null }
    if (-not (Test-Path $pathPart)) { return $null }

    return $pathPart
}

function Get-ShortcutLauncherType {
    param([string]$Path,[string]$Target,[string]$Arguments,[string]$Url)
    $ext=[System.IO.Path]::GetExtension([string]$Path).ToLowerInvariant()
    if ($ext -in @('.url','.website')) {
        $scheme=''
        try { $scheme=([uri]$Url).Scheme.ToLowerInvariant() } catch { }
        switch ($scheme) {
            'steam' { return 'Steam URI shortcut (.url)' }
            'com.epicgames.launcher' { return 'Epic Games URI shortcut (.url)' }
            { $_ -in @('uplay','ubisoft') } { return 'Ubisoft Connect URI shortcut (.url)' }
            { $_ -in @('origin2','link2ea','eaapp') } { return 'EA app URI shortcut (.url)' }
            'battlenet' { return 'Battle.net URI shortcut (.url)' }
            { $_ -in @('ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox') } { return 'Xbox URI shortcut (.url)' }
            'goggalaxy' { return 'GOG Galaxy URI shortcut (.url)' }
            default { return 'Windows Internet Shortcut (.url)' }
        }
    }
    if ($ext -eq '.appref-ms') { return 'ClickOnce application reference' }
    if ($ext -eq '.lnk') {
        $value=([string]$Target+' '+[string]$Arguments).ToLowerInvariant()
        if ($value -match 'steam\.exe|steam://') { return 'Steam Shell Link (.lnk)' }
        if ($value -match 'galaxyclient\.exe|goggalaxy') { return 'GOG Galaxy Shell Link (.lnk)' }
        if ($value -match 'epicgameslauncher\.exe|com\.epicgames\.launcher') { return 'Epic Games Shell Link (.lnk)' }
        if ($value -match 'ubisoftconnect\.exe|upc\.exe|uplay://') { return 'Ubisoft Connect Shell Link (.lnk)' }
        if ($value -match 'eadesktop\.exe|origin\.exe|link2ea|origin2') { return 'EA app Shell Link (.lnk)' }
        if ($value -match 'battle\.net\.exe|battlenet://') { return 'Battle.net Shell Link (.lnk)' }
        if ($value -match 'explorer\.exe.*(shell:appsfolder|!|appusermodelid)') { return 'Windows packaged app Shell Link (.lnk)' }
        return 'Standard Windows Shell Link (.lnk)'
    }
    return 'Generated Windows Shell Link (.lnk)'
}

function Get-InternetShortcutInfo {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Internet shortcut not found: $Path" }
    $url=''; $iconFile=''; $iconIndex=0; $inSection=$false
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        if ($line -match '^\s*\[(?<section>[^\]]+)\]\s*    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            if ($extension -ieq '.url') {
                $info = Get-InternetShortcutInfo -Path $fullPath
                if (-not (Test-SupportedLauncherUri -Url $info.Url)) { throw "Unsupported or unregistered launcher URI: $($info.Url)" }
                $results.Add([PSCustomObject]@{
                    Path=$fullPath;Name=$stem;Target=$info.Url;Arguments='';WorkingDirectory=$dir
                    IconLocation=if($info.IconFile){'"'+$info.IconFile+'",'+$info.IconIndex}else{''}
                    InternetUrl=$info.Url;IsInternetShortcut=$true;NormalizedName=$null;Status='Pending';Detail='Native Internet Shortcut'
                })
                continue
            }
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
) {
            $inSection=([string]$matches['section'] -ieq 'InternetShortcut'); continue
        }
        if (-not $inSection) { continue }
        if ($line -match '^\s*URL\s*=\s*(.*?)\s*    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
) { $url=[string]$matches[1] }
        elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
) { $iconFile=[Environment]::ExpandEnvironmentVariables(([string]$matches[1]).Trim().Trim('"')) }
        elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)\s*    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
) { $iconIndex=[int]$matches[1] }
    }
    if ([string]::IsNullOrWhiteSpace($url)) { throw "The file has no URL entry in its [InternetShortcut] section: $Path" }
    [PSCustomObject]@{ Path=[System.IO.Path]::GetFullPath($Path); Name=[System.IO.Path]::GetFileNameWithoutExtension($Path); Url=$url.Trim(); IconFile=$iconFile; IconIndex=$iconIndex; Scheme=$(try{([uri]$url).Scheme.ToLowerInvariant()}catch{''}) }
}

function Set-InternetShortcutIconFile {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$IcoPath)
    if (-not (Test-ValidIcoFile -Path $IcoPath)) { throw "Icon file is missing or invalid: $IcoPath" }
    $fullPath=[System.IO.Path]::GetFullPath($Path); $fullIco=[System.IO.Path]::GetFullPath($IcoPath)
    $bytes=[System.IO.File]::ReadAllBytes($fullPath); $encoding=[System.Text.Encoding]::Default; $bom=[byte[]]@(); $offset=0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $encoding=New-Object System.Text.UTF8Encoding($false); $bom=[byte[]](0xEF,0xBB,0xBF); $offset=3 }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) { $encoding=[System.Text.Encoding]::Unicode; $bom=[byte[]](0xFF,0xFE); $offset=2 }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) { $encoding=[System.Text.Encoding]::BigEndianUnicode; $bom=[byte[]](0xFE,0xFF); $offset=2 }
    $body=$encoding.GetString($bytes,$offset,$bytes.Length-$offset)
    $crlf=([string][char]13)+[char]10; $lf=[string][char]10; $cr=[string][char]13
    if ($body.Contains($crlf)) {$nl=$crlf} elseif ($body.Contains($lf)) {$nl=$lf} elseif ($body.Contains($cr)) {$nl=$cr} else {$nl=$crlf}
    $trailing=$body.EndsWith($lf)-or $body.EndsWith($cr)
    $lines=[regex]::Split($body,'\r\n|\n|\r'); $start=-1; $end=$lines.Count
    for($i=0;$i -lt $lines.Count;$i++){if($lines[$i] -match '^\s*\[InternetShortcut\]\s*    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
){$start=$i;break}}
    if($start -lt 0){throw "No [InternetShortcut] section was found: $fullPath"}
    for($i=$start+1;$i -lt $lines.Count;$i++){if($lines[$i] -match '^\s*\[[^\]]+\]\s*    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
){$end=$i;break}}
    $out=New-Object 'System.Collections.Generic.List[string]'
    for($i=0;$i -lt $start;$i++){$out.Add([string]$lines[$i])}
    $out.Add([string]$lines[$start]); $out.Add('IconFile="' + $fullIco + '"'); $out.Add('IconIndex=0')
    for($i=$start+1;$i -lt $end;$i++){if($lines[$i] -notmatch '^\s*(IconFile|IconIndex)\s*='){$out.Add([string]$lines[$i])}}
    for($i=$end;$i -lt $lines.Count;$i++){$out.Add([string]$lines[$i])}
    $newBody=[string]::Join($nl,$out.ToArray()); if($trailing -and -not ($newBody.EndsWith($lf)-or $newBody.EndsWith($cr))){$newBody+=$nl}
    $attrs=[System.IO.File]::GetAttributes($fullPath); $readonly=(($attrs -band [System.IO.FileAttributes]::ReadOnly) -ne 0)
    $tmp=Join-Path (Split-Path -Parent $fullPath) ('.gis-'+[guid]::NewGuid().ToString('N')+'.tmp')
    try {
        if($readonly){[System.IO.File]::SetAttributes($fullPath,($attrs -band (-bnot [System.IO.FileAttributes]::ReadOnly)))}
        $content=$encoding.GetBytes($newBody)
        if($bom.Length -gt 0){$all=New-Object byte[] ($bom.Length+$content.Length);[Array]::Copy($bom,0,$all,0,$bom.Length);[Array]::Copy($content,0,$all,$bom.Length,$content.Length);[System.IO.File]::WriteAllBytes($tmp,$all)}
        else{[System.IO.File]::WriteAllBytes($tmp,$content)}
        Move-Item -LiteralPath $tmp -Destination $fullPath -Force -ErrorAction Stop
    } finally {
        if(Test-Path -LiteralPath $tmp -PathType Leaf){Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue}
        if($readonly -and (Test-Path -LiteralPath $fullPath -PathType Leaf)){try{[System.IO.File]::SetAttributes($fullPath,$attrs)}catch{}}
    }
    $verify=Get-InternetShortcutInfo -Path $fullPath
    if($verify.IconFile -ine $fullIco -or $verify.IconIndex -ne 0){throw "Windows did not persist IconFile/IconIndex in '$fullPath'."}
    return $true
}
function Set-InternetShortcutIcon { param([string]$ShortcutPath,[string]$IcoPath) return (Set-InternetShortcutIconFile -Path $ShortcutPath -IcoPath $IcoPath) }

function Get-GisFailureDiagnostic {
    param([Parameter(Mandatory)]$Item,[Parameter(Mandatory)][System.Exception]$Exception,[string]$Stage='Icon update',[string]$IcoPath='')
    $url=if($Item.PSObject.Properties.Name -contains 'InternetUrl'){[string]$Item.InternetUrl}else{''}
    $hr=''; try{$hr='0x{0:X8}' -f [int]$Exception.HResult}catch{}
    $message=[string]$Exception.Message
    $advice='Check the shortcut path, destination folder permissions and ICO validity.'
    if((Test-ShortcutAccessDeniedException -Exception $Exception)-or $message -match '(?i)ACCESS_DENIED|access is denied|unauthorized'){$advice='Windows denied access. Close shortcut Properties/launcher editors and retry. For a protected folder, approve the one administrator prompt; also check Controlled Folder Access or antivirus.'}
    elseif($hr -eq '0x80070020' -or $message -match '(?i)sharing violation|being used by another process'){$advice='Another process is holding the shortcut open. Close its Properties dialog or launcher manager, then retry.'}
    elseif($message -match '(?i)invalid ico|icon file is missing'){$advice='The ICO file is missing or invalid. Rebuild the artwork/icon and retry.'}
    elseif($message -match '(?i)url|internet shortcut|protocol'){$advice='This is an Internet Shortcut. Check that its URI protocol handler is registered in Windows.'}
    [PSCustomObject]@{Timestamp=(Get-Date).ToString('yyyy-MM-dd HH:mm:ss');Name=[string]$Item.Name;Path=[string]$Item.Path;LauncherType=(Get-ShortcutLauncherType -Path ([string]$Item.Path) -Target ([string]$Item.Target) -Arguments ([string]$Item.Arguments) -Url $url);Stage=$Stage;Target=[string]$Item.Target;Arguments=[string]$Item.Arguments;WorkingDirectory=[string]$Item.WorkingDirectory;IconPath=$IcoPath;ErrorType=$Exception.GetType().FullName;HResult=$hr;Message=$message;Advice=$advice;StackTrace=[string]$Exception.StackTrace}
}

function Save-GisFailureDiagnostics {
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][object[]]$Failures)
    if($Failures.Count -eq 0){return ''}
    $folder=Join-Path $Root 'Logs'; New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $path=Join-Path $folder ('Failed-Operations-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'.json')
    $data=[ordered]@{App='Game Icons Studio';Version='6.56';CreatedAt=(Get-Date).ToString('o');Failures=@($Failures)}
    [System.IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $data -Depth 9),(New-Object System.Text.UTF8Encoding($true)))
    Write-Log "Failure diagnostics saved: $path" 'ERROR' $true
    return $path
}

function Invoke-ElevatedShortcutFileOperations {
    param([Parameter(Mandatory)][object[]]$Operations)
    $payload=@(
        foreach($op in $Operations){
            $action=[string]$op.Action; $path=[System.IO.Path]::GetFullPath([string]$op.Path); $ico=[System.IO.Path]::GetFullPath([string]$op.IcoPath)
            if($action -notin @('UpdateLink','CreateLink','UrlIcon')){throw "Unsupported elevated shortcut operation: $action"}
            if(-not (Test-ValidIcoFile -Path $ico)){throw "Icon file is missing or invalid: $ico"}
            if($action -in @('UpdateLink','CreateLink') -and [System.IO.Path]::GetExtension($path) -ine '.lnk'){throw "Shell Link operation needs a .lnk path: $path"}
            if($action -eq 'UrlIcon' -and [System.IO.Path]::GetExtension($path) -notin @('.url','.website')){throw "Internet Shortcut operation needs .url: $path"}
            if($action -ne 'CreateLink' -and -not (Test-Path -LiteralPath $path -PathType Leaf)){throw "Shortcut not found: $path"}
            if($action -eq 'CreateLink' -and (Test-Path -LiteralPath $path -PathType Leaf)){
                $probe=(Get-WshShell).CreateShortcut($path)
                if([string]$probe.TargetPath -ne [string]$op.TargetPath -or [string]$probe.Arguments -ne [string]$op.Arguments -or [string]$probe.WorkingDirectory -ne [string]$op.WorkingDirectory){throw "Refusing to overwrite unrelated shortcut: $path"}
            }
            [PSCustomObject]@{Action=$action;Path=$path;IcoPath=$ico;TargetPath=[string]$op.TargetPath;Arguments=[string]$op.Arguments;WorkingDirectory=[string]$op.WorkingDirectory}
        }
    )
    if($payload.Count -eq 0){return @()}
    $temp=Join-Path ([IO.Path]::GetTempPath()) ('GIS-ShortcutOps-'+[guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $temp -Force -ErrorAction Stop | Out-Null
    try {
        $acl=Get-Acl -LiteralPath $temp
        $sid=[Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
        $rule=[Security.AccessControl.FileSystemAccessRule]::new($sid,[Security.AccessControl.FileSystemRights]::Modify,([Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [Security.AccessControl.InheritanceFlags]::ObjectInherit),[Security.AccessControl.PropagationFlags]::None,[Security.AccessControl.AccessControlType]::Allow)
        [void]$acl.AddAccessRule($rule); Set-Acl -LiteralPath $temp -AclObject $acl -ErrorAction Stop
        $payloadPath=Join-Path $temp 'operations.json'; $resultPath=Join-Path $temp 'results.json'
        [IO.File]::WriteAllText($payloadPath,(ConvertTo-Json -InputObject @($payload) -Depth 5 -Compress),(New-Object Text.UTF8Encoding($false)))
        $payloadLiteral="'"+$payloadPath.Replace("'","''")+"'"; $resultLiteral="'"+$resultPath.Replace("'","''")+"'"
        $child=@'
$ErrorActionPreference='Stop'
$payloadPath=__GIS_PAYLOAD__
$resultPath=__GIS_RESULT__
$list=New-Object 'System.Collections.Generic.List[object]'
$wsh=New-Object -ComObject WScript.Shell
try {
 foreach($op in @(ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($payloadPath)))){
  $path=[string]$op.Path; $ok=$false; $err=''
  try {
   if([string]$op.Action -in @('UpdateLink','CreateLink')){
    $exists=Test-Path -LiteralPath $path -PathType Leaf
    $link=$wsh.CreateShortcut($path)
    if($exists){
     $target=[string]$link.TargetPath; $args=[string]$link.Arguments; $working=[string]$link.WorkingDirectory
     if([string]$op.Action -eq 'CreateLink' -and ($target -ne [string]$op.TargetPath -or $args -ne [string]$op.Arguments -or $working -ne [string]$op.WorkingDirectory)){throw 'Refusing to overwrite an unrelated shortcut.'}
    } else {
     $link.TargetPath=[string]$op.TargetPath; $link.Arguments=[string]$op.Arguments; $link.WorkingDirectory=[string]$op.WorkingDirectory
     $target=[string]$link.TargetPath; $args=[string]$link.Arguments; $working=[string]$link.WorkingDirectory
    }
    $description=[string]$link.Description; $hotkey=[string]$link.Hotkey; $window=[int]$link.WindowStyle
    $link.IconLocation='"'+[string]$op.IcoPath+'",0'; $link.Save()
    $verify=$wsh.CreateShortcut($path)
    if([string]$verify.TargetPath -ne $target -or [string]$verify.Arguments -ne $args -or [string]$verify.WorkingDirectory -ne $working -or [string]$verify.Description -ne $description -or [string]$verify.Hotkey -ne $hotkey -or [int]$verify.WindowStyle -ne $window){throw 'Shortcut launch metadata changed unexpectedly.'}
    $icon=[string]$verify.IconLocation
    if($icon -match '^"(?<p>.*)",-?\d+    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
){$iconPath=[string]$matches['p']}elseif($icon -match '^(?<p>.*),-?\d+    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
){$iconPath=([string]$matches['p']).Trim('"')}else{$iconPath=$icon.Trim('"')}
    if($iconPath -ine [string]$op.IcoPath){throw 'Windows did not persist the shortcut icon location.'}
    $ok=$true
   } elseif([string]$op.Action -eq 'UrlIcon'){
    $bytes=[IO.File]::ReadAllBytes($path); $encoding=[Text.Encoding]::Default; $bom=[byte[]]@(); $offset=0
    if($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF){$encoding=New-Object Text.UTF8Encoding($false);$bom=[byte[]](0xEF,0xBB,0xBF);$offset=3}
    elseif($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE){$encoding=[Text.Encoding]::Unicode;$bom=[byte[]](0xFF,0xFE);$offset=2}
    elseif($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF){$encoding=[Text.Encoding]::BigEndianUnicode;$bom=[byte[]](0xFE,0xFF);$offset=2}
    $body=$encoding.GetString($bytes,$offset,$bytes.Length-$offset)
    $crlf=([string][char]13)+[char]10;$lf=[string][char]10;$cr=[string][char]13
    if($body.Contains($crlf)){$nl=$crlf}elseif($body.Contains($lf)){$nl=$lf}elseif($body.Contains($cr)){$nl=$cr}else{$nl=$crlf}
    $lines=[regex]::Split($body,'\r\n|\n|\r');$start=-1;$end=$lines.Count
    for($i=0;$i -lt $lines.Count;$i++){if($lines[$i] -match '^\s*\[InternetShortcut\]\s*    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
){$start=$i;break}}
    if($start -lt 0){throw 'No [InternetShortcut] section exists.'}
    for($i=$start+1;$i -lt $lines.Count;$i++){if($lines[$i] -match '^\s*\[[^\]]+\]\s*    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
){$end=$i;break}}
    $out=New-Object 'System.Collections.Generic.List[string]'
    for($i=0;$i -lt $start;$i++){$out.Add([string]$lines[$i])}
    $out.Add([string]$lines[$start]);$out.Add('IconFile="'+[string]$op.IcoPath+'"');$out.Add('IconIndex=0')
    for($i=$start+1;$i -lt $end;$i++){if($lines[$i] -notmatch '^\s*(IconFile|IconIndex)\s*='){$out.Add([string]$lines[$i])}}
    for($i=$end;$i -lt $lines.Count;$i++){$out.Add([string]$lines[$i])}
    $newBody=[string]::Join($nl,$out.ToArray());$content=$encoding.GetBytes($newBody)
    if($bom.Length -gt 0){$all=New-Object byte[] ($bom.Length+$content.Length);[Array]::Copy($bom,0,$all,0,$bom.Length);[Array]::Copy($content,0,$all,$bom.Length,$content.Length);[IO.File]::WriteAllBytes($path,$all)}else{[IO.File]::WriteAllBytes($path,$content)}
    $check=[IO.File]::ReadAllText($path)
    if($check -notmatch '(?im)^\s*IconFile\s*=' -or $check -notmatch '(?im)^\s*IconIndex\s*=\s*0\s*    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
){throw 'Internet Shortcut icon fields did not persist.'}
    $ok=$true
   }
  } catch {$err=$_.Exception.Message}
  $list.Add([PSCustomObject]@{Path=$path;Success=$ok;Error=$err})
 }
} finally {if($null -ne $wsh -and [Runtime.InteropServices.Marshal]::IsComObject($wsh)){[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($wsh)}}
[IO.File]::WriteAllText($resultPath,(ConvertTo-Json -InputObject @($list.ToArray()) -Depth 5 -Compress),(New-Object Text.UTF8Encoding($false)))
'@
        $child=$child.Replace('__GIS_PAYLOAD__',$payloadLiteral).Replace('__GIS_RESULT__',$resultLiteral)
        $encoded=[Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($child))
        $engine=Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if(-not (Test-Path -LiteralPath $engine -PathType Leaf)){$engine=(Get-Command powershell.exe -ErrorAction Stop).Source}
        Write-Log "Requesting one administrator approval for $($payload.Count) shortcut operation(s)." 'WARN' $true
        $process=Start-Process -FilePath $engine -ArgumentList ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -EncodedCommand '+$encoded) -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop
        if(-not (Test-Path -LiteralPath $resultPath -PathType Leaf)){if($process.ExitCode -eq 1223){throw 'Administrator approval was cancelled.'};throw "Elevated helper returned no result (exit code $($process.ExitCode))."}
        return ,@(ConvertFrom-Json -InputObject ([IO.File]::ReadAllText($resultPath)))
    } catch {throw "Elevated shortcut operation failed: $($_.Exception.Message)"}
    finally {try{Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue}catch{}}
}

function Get-NormalizedGameName {
    <#
        Cleans a shortcut name into a searchable game title.
        Removes edition suffixes, trademark symbols, bracketed tags.
    #>
    param([Parameter(Mandatory)][string]$Name)

    $n = $Name

    # Remove trademark / registered symbols
    $n = $n -replace '[\u2122\u00AE\u00A9]', ''

    # Remove bracketed/parenthesized tags: (2016), [GOG], etc.
    $n = $n -replace '\s*[\(\[\{][^\)\]\}]*[\)\]\}]', ''

    # Remove edition keywords (case-insensitive, word-boundary safe)
    $editionPatterns = @(
        'Game of the Year Edition',
        'Game of the Year',
        'GOTY Edition',
        'GOTY',
        "Director'?s Cut",
        'Deluxe Edition',
        'Digital Deluxe Edition',
        'Gold Edition',
        'Complete Edition',
        'Definitive Edition',
        'Ultimate Edition',
        'Enhanced Edition',
        'Anniversary Edition',
        'HD Remaster(ed)?',
        'Remastered',
        'Remaster'
    )
    foreach ($pattern in $editionPatterns) {
        $n = [regex]::Replace($n, "(?i)[\s:\-]*\b$pattern\b", '')
    }

    # Collapse separators and whitespace
    $n = $n -replace '[_]+', ' '
    $n = $n -replace '\s{2,}', ' '
    $n = $n.Trim(' ', '-', ':', '.')

    if ([string]::IsNullOrWhiteSpace($n)) { $n = $Name.Trim() }
    return $n
}

function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $invalid = [System.IO.Path]::GetInvalidFileNameChars() -join ''
    $pattern = "[{0}]" -f [regex]::Escape($invalid)
    return ($Name -replace $pattern, '_').Trim()
}

# ---------------- v5 additions: shortcut metadata ----------------

function Get-ShortcutSteamAppId {
    <#
        Extracts a Steam AppID from a shortcut's target/arguments.
        Recognizes steam://rungameid/NNN and -applaunch NNN.
        Huge rungameid values are non-Steam shortcuts, so only
        plausible AppIDs (< 3,000,000) are accepted.
    #>
    param(
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments
    )

    $combined = "$Target $Arguments"
    if ($combined -match 'steam://rungameid/(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
        return 0
    }
    if ($combined -match '-applaunch\s+(\d+)') {
        $value = [int64]$matches[1]
        if ($value -gt 0 -and $value -lt 3000000) { return $value }
    }
    return 0
}

function Get-GameYearFromName {
    <#
        Extracts a release year from a raw shortcut name, but ONLY
        when parenthesized - "(2018)" - so sequel numbers and titles
        like "Cyberpunk 2077" are never misread as years.
    #>
    param([AllowEmptyString()][string]$Name)

    if ([string]::IsNullOrWhiteSpace($Name)) { return 0 }
    if ($Name -match '\(((19|20)\d{2})\)') {
        return [int]$matches[1]
    }
    return 0
}

# ---------------- v5.4: native multi-file picker ----------------

function Select-ShortcutFiles {
    <#
        Opens the native Windows multi-file picker and forces it to
        the FOREGROUND (topmost owner) so it never hides behind the
        browser or console. Returns an array of full .lnk paths, or
        an empty array if cancelled.

        Runs the dialog on a dedicated STA thread, because PowerShell 7
        (pwsh) is MTA by default and WinForms dialogs need STA - that
        mismatch is why the picker could silently fail to appear.
    #>
    param([string]$InitialFolder = '')

    $scriptBlock = {
        param($InitialFolder)
        try {
            Add-Type -AssemblyName System.Windows.Forms -ErrorAction Stop
            Add-Type -AssemblyName System.Drawing -ErrorAction Stop
        } catch { return @() }

        # A hidden topmost form to own the dialog and pull it to front.
        $owner = New-Object System.Windows.Forms.Form
        $owner.TopMost = $true
        $owner.ShowInTaskbar = $false
        $owner.Width = 0; $owner.Height = 0
        $owner.StartPosition = 'CenterScreen'
        $owner.Opacity = 0
        $owner.Show()
        $owner.Activate()

        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select shortcuts or files whose icons you want to customize (Ctrl+click for multiple)'
        $dialog.Filter = 'All supported files (*.*)|*.*'
        $dialog.Multiselect = $true
        $dialog.CheckFileExists = $true
        if (-not [string]::IsNullOrWhiteSpace($InitialFolder) -and (Test-Path $InitialFolder)) {
            $dialog.InitialDirectory = $InitialFolder
        }

        $picked = @()
        $result = $dialog.ShowDialog($owner)
        if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = @($dialog.FileNames) }
        $owner.Close(); $owner.Dispose()
        return ,$picked
    }

    # If we are already STA, just run it; otherwise spin a STA thread.
    try {
        if ([System.Threading.Thread]::CurrentThread.GetApartmentState() -eq [System.Threading.ApartmentState]::STA) {
            return @((& $scriptBlock $InitialFolder))
        }
    } catch { }

    try {
        $ps = [PowerShell]::Create()
        $ps.Runspace = [RunspaceFactory]::CreateRunspace()
        $ps.Runspace.ApartmentState = 'STA'
        $ps.Runspace.ThreadOptions = 'ReuseThread'
        $ps.Runspace.Open()
        [void]$ps.AddScript($scriptBlock).AddArgument($InitialFolder)
        $out = $ps.Invoke()
        $ps.Runspace.Close(); $ps.Dispose()
        return @($out)
    } catch {
        Write-Log "File picker failed: $($_.Exception.Message)" 'WARN'
        return @()
    }
}

function Get-ShortcutsFromPaths {
    <#
        Builds scan targets from selected shortcut/file paths. Existing .lnk
        files are edited in place. Other launchable files get a clean, standard
        sibling .lnk; if that name is occupied by an unrelated shortcut, a
        clearly labelled companion name is used.
    #>
    param([Parameter(Mandatory)][string[]]$Paths)

    $results = New-Object System.Collections.Generic.List[object]
    $wsh = Get-WshShell

    foreach ($p in $Paths) {
        if ([string]::IsNullOrWhiteSpace($p) -or -not (Test-Path -LiteralPath $p -PathType Leaf)) { continue }
        try {
            $fullPath = [System.IO.Path]::GetFullPath($p)
            $extension = [System.IO.Path]::GetExtension($fullPath)
            if ($extension -ieq '.lnk') {
                $lnk = $wsh.CreateShortcut($fullPath)
                $results.Add([PSCustomObject]@{
                    Path = $fullPath
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
                    Target = [string]$lnk.TargetPath
                    Arguments = [string]$lnk.Arguments
                    WorkingDirectory = [string]$lnk.WorkingDirectory
                    IconLocation = [string]$lnk.IconLocation
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = ''
                    IsGeneratedFileShortcut = $false
                })
                continue
            }

            $dir = [System.IO.Path]::GetDirectoryName($fullPath)
            $stem = [System.IO.Path]::GetFileNameWithoutExtension($fullPath)
            $shortcutPath = Join-Path $dir ($stem + '.lnk')
            $suffix = 2
            $reuseExisting = $false
            while (Test-Path -LiteralPath $shortcutPath -PathType Leaf) {
                $existing = $wsh.CreateShortcut($shortcutPath)
                $isSame = ([string]$existing.TargetPath -ieq $fullPath) -or
                    ([string]$existing.Arguments).IndexOf($fullPath,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
                if ($isSame) { $reuseExisting = $true; break }
                if ($suffix -eq 2) { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon).lnk') }
                else { $shortcutPath = Join-Path $dir ($stem + ' (Custom Icon ' + $suffix + ').lnk') }
                $suffix++
            }

            $results.Add([PSCustomObject]@{
                Path = $shortcutPath
                Name = $stem
                Target = $fullPath
                Arguments = ''
                WorkingDirectory = $dir
                IconLocation = ''
                NormalizedName = $null
                Status = 'Pending'
                Detail = if ($reuseExisting) { 'An existing matching shortcut will be updated.' } else { 'A standard Windows .lnk will be created beside the original file; the source remains untouched.' }
                IsGeneratedFileShortcut = (-not $reuseExisting)
                SourcePath = $fullPath
                LaunchTargetPath = ''
                LaunchArguments = ''
                LaunchWorkingDirectory = $dir
            })
        } catch {
            Write-Log "File target skipped: $p ($($_.Exception.Message))" 'WARN'
        }
    }
    return $results
}

function Test-SupportedLauncherUri {
    param([Parameter(Mandatory)][string]$Url)
    if ([string]::IsNullOrWhiteSpace($Url) -or $Url -match '[\r\n\x00"]') { return $false }
    $parsed = $null
    if (-not [Uri]::TryCreate($Url,[UriKind]::Absolute,[ref]$parsed)) { return $false }
    $scheme = ([string]$parsed.Scheme).ToLowerInvariant()
    if ($scheme -in @('http','https','steam','uplay','battlenet','origin2','link2ea','eaapp',
        'com.epicgames.launcher','ms-xbox','ms-xboxgamepass','ms-xbox-gamepass','xbox',
        'roblox-player','minecraft','discord','spotify','goggalaxy')) { return $true }
    # Also allow other protocols only when Windows has a registered URL handler.
    try {
        $protocolKey = "Registry::HKEY_CLASSES_ROOT\$scheme"
        if (-not (Test-Path -LiteralPath $protocolKey)) { return $false }
        $item = Get-Item -LiteralPath $protocolKey -ErrorAction Stop
        return ($item.GetValueNames() -contains 'URL Protocol')
    } catch { return $false }
}

function Get-InternetShortcuts {
    <#
        Recursively reads Windows Internet Shortcuts using literal folder paths.
        Supports Steam, Epic, Ubisoft, Battle.net, EA, Xbox and other registered
        application URI protocols. The discovery operation is read-only.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $found = New-Object System.Collections.Generic.List[object]
    if ([string]::IsNullOrWhiteSpace($Folder) -or -not (Test-Path -LiteralPath $Folder -PathType Container)) { return $found }
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -ieq '.url' })
    } catch { return $found }

    foreach ($file in $files) {
        try {
            $url = ''
            $iconFile = ''
            $iconIndex = 0
            foreach ($line in [System.IO.File]::ReadAllLines($file.FullName)) {
                if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = $Matches[1].Trim() }
                elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables($Matches[1].Trim().Trim('"')) }
                elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)') { $iconIndex = [int]$Matches[1] }
            }
            if (Test-SupportedLauncherUri -Url $url) {
                $found.Add([PSCustomObject]@{
                    Path = $file.FullName
                    Name = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                    Url = $url
                    IconFile = $iconFile
                    IconIndex = $iconIndex
                    Scheme = ([Uri]$url).Scheme.ToLowerInvariant()
                })
            } elseif (-not [string]::IsNullOrWhiteSpace($url)) {
                Write-Log "Unsupported or unregistered launcher protocol in '$($file.FullName)': $url" 'WARN'
            }
        } catch {
            Write-Log "Could not read .url shortcut: $($file.FullName) ($($_.Exception.Message))" 'WARN'
        }
    }
    return $found
}

function Convert-InternetShortcut {
    <#
        Converts a .url launcher into a standard, verified .lnk that delegates
        its URI to Windows Explorer and the registered protocol handler.
        The source URL is removed only when requested and only after verifying
        the destination shortcut can be read back with the original URI.
    #>
    param(
        [Parameter(Mandatory)]$Shortcut,
        [bool]$RemoveOriginal = $true
    )

    try {
        if (-not (Test-SupportedLauncherUri -Url ([string]$Shortcut.Url))) {
            throw "Unsupported or unregistered launcher URI: $([string]$Shortcut.Url)"
        }
        $dir = Split-Path -Parent $Shortcut.Path
        $stem = [string]$Shortcut.Name
        $lnkPath = Join-Path $dir ($stem + '.lnk')
        $suffix = 2
        $wsh = Get-WshShell
        while (Test-Path -LiteralPath $lnkPath -PathType Leaf) {
            $existing = $wsh.CreateShortcut($lnkPath)
            $sameUri = ([string]$existing.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -ge 0
            if ([string]$existing.TargetPath -ieq (Join-Path $env:WINDIR 'explorer.exe') -and $sameUri) {
                if ($RemoveOriginal -and (Test-Path -LiteralPath $Shortcut.Path -PathType Leaf)) {
                    Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop
                }
                return $lnkPath
            }
            if ($suffix -eq 2) { $lnkPath = Join-Path $dir ($stem + ' (converted).lnk') }
            else { $lnkPath = Join-Path $dir ($stem + ' (converted ' + $suffix + ').lnk') }
            $suffix++
        }

        $lnk = $wsh.CreateShortcut($lnkPath)
        $lnk.TargetPath = Join-Path $env:WINDIR 'explorer.exe'
        $lnk.Arguments = '"' + [string]$Shortcut.Url + '"'
        $lnk.WorkingDirectory = $env:WINDIR
        if (-not [string]::IsNullOrWhiteSpace([string]$Shortcut.IconFile) -and
            (Test-Path -LiteralPath ([string]$Shortcut.IconFile) -PathType Leaf)) {
            $lnk.IconLocation = '"' + [string]$Shortcut.IconFile + '",' + [int]$Shortcut.IconIndex
        }
        $lnk.Save()

        if (-not (Test-Path -LiteralPath $lnkPath -PathType Leaf)) { throw 'Windows did not create the converted .lnk.' }
        $verify = $wsh.CreateShortcut($lnkPath)
        if ([string]$verify.TargetPath -ine (Join-Path $env:WINDIR 'explorer.exe') -or
            ([string]$verify.Arguments).IndexOf([string]$Shortcut.Url,[System.StringComparison]::OrdinalIgnoreCase) -lt 0) {
            throw 'The converted shortcut did not preserve the original launcher URI.'
        }
        if ($RemoveOriginal) { Remove-Item -LiteralPath $Shortcut.Path -Force -ErrorAction Stop }
        return $lnkPath
    } catch {
        Write-Log "Failed to convert .url shortcut '$($Shortcut.Path)': $($_.Exception.Message)" 'WARN'
        return ''
    }
}

function Get-FolderHealth {
    <#
        Read-only recursive health summary. Uses LiteralPath + Force so
        folders containing wildcard characters and hidden entries are handled.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $lnk = 0; $broken = 0; $url = 0
    try {
        $allFiles = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue)
        $lnkFiles = @($allFiles | Where-Object { $_.Extension -ieq '.lnk' })
        $urlFiles = @($allFiles | Where-Object { $_.Extension -ieq '.url' })
        $lnk = $lnkFiles.Count
        $url = $urlFiles.Count
        $wsh = Get-WshShell
        foreach ($file in $lnkFiles) {
            try {
                $shortcut = $wsh.CreateShortcut($file.FullName)
                $target = [string]$shortcut.TargetPath
                if (-not [string]::IsNullOrWhiteSpace($target) -and
                    ($target -match '^[A-Za-z]:\\|^\\\\') -and
                    -not (Test-Path -LiteralPath $target)) { $broken++ }
            } catch { $broken++ }
        }
    } catch {
        Write-Log "Folder health scan failed for '$Folder': $($_.Exception.Message)" 'WARN'
    }
    return @{ lnk = $lnk; broken = $broken; url = $url }
}
