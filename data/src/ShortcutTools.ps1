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
    <#
        Recursively scans Windows Shell Links (.lnk) and native Internet
        Shortcuts (.url). Storefront-specific commands remain opaque; icon
        updates never rewrite launch targets or command-line arguments.
    #>
    param([Parameter(Mandatory)][string]$Folder)

    $results = New-Object System.Collections.Generic.List[object]
    $files = @()
    try {
        $files = @(Get-ChildItem -LiteralPath $Folder -Recurse -File -Force -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -in @('.lnk','.url') })
    } catch {
        Write-Log "Failed to enumerate folder '$Folder': $($_.Exception.Message)" 'ERROR'
        return $results
    }

    $wsh = Get-WshShell
    foreach ($file in $files) {
        try {
            if ($file.Extension -ieq '.url') {
                $internet = Get-InternetShortcutInfo -Path $file.FullName
                if (-not (Test-SupportedLauncherUri -Url $internet.Url)) {
                    Write-Log "Unsupported or unregistered URL protocol skipped: $($file.FullName) -> $($internet.Url)" 'WARN'
                    continue
                }
                $results.Add([PSCustomObject]@{
                    Path = $internet.Path
                    Name = $internet.Name
                    Target = [string]$internet.Url
                    Arguments = ''
                    WorkingDirectory = [System.IO.Path]::GetDirectoryName($internet.Path)
                    IconLocation = if ([string]::IsNullOrWhiteSpace($internet.IconFile)) { '' } else { '"' + [string]$internet.IconFile + '",' + [int]$internet.IconIndex }
                    InternetUrl = [string]$internet.Url
                    IsInternetShortcut = $true
                    NormalizedName = $null
                    Status = 'Pending'
                    Detail = 'Native Internet Shortcut. The original URL and launcher protocol will be preserved.'
                })
                continue
            }

            $lnk = $wsh.CreateShortcut($file.FullName)
            $results.Add([PSCustomObject]@{
                Path             = $file.FullName
                Name             = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                Target           = [string]$lnk.TargetPath
                Arguments        = [string]$lnk.Arguments
                WorkingDirectory = [string]$lnk.WorkingDirectory
                IconLocation     = [string]$lnk.IconLocation
                NormalizedName   = $null
                Status           = 'Pending'
                Detail           = ''
            })
        } catch {
            Write-Log "Invalid or unreadable shortcut skipped: $($file.FullName) ($($_.Exception.Message))" 'WARN'
            $results.Add([PSCustomObject]@{
                Path             = $file.FullName
                Name             = [System.IO.Path]::GetFileNameWithoutExtension($file.Name)
                Target           = ''
                Arguments        = ''
                WorkingDirectory = ''
                IconLocation     = ''
                NormalizedName   = $null
                Status           = 'Failed'
                Detail           = "Unreadable shortcut: $($_.Exception.Message)"
            })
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

function Get-ShortcutLauncherType {
    param(
        [AllowEmptyString()][string]$Path,
        [AllowEmptyString()][string]$Target,
        [AllowEmptyString()][string]$Arguments,
        [AllowEmptyString()][string]$Url
    )
    $extension = [System.IO.Path]::GetExtension([string]$Path).ToLowerInvariant()
    if ($extension -in @('.url','.website')) {
        $scheme = ''
        if (-not [string]::IsNullOrWhiteSpace($Url)) {
            try { $scheme = ([uri]$Url).Scheme.ToLowerInvariant() } catch { }
        }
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
    if ($extension -eq '.appref-ms') { return 'ClickOnce application reference' }
    if ($extension -eq '.lnk') {
        $combined = ([string]$Target + ' ' + [string]$Arguments).ToLowerInvariant()
        if ($combined -match 'steam\.exe|steam://') { return 'Steam Shell Link (.lnk)' }
        if ($combined -match 'galaxyclient\.exe|goggalaxy') { return 'GOG Galaxy Shell Link (.lnk)' }
        if ($combined -match 'epicgameslauncher\.exe|com\.epicgames\.launcher') { return 'Epic Games Shell Link (.lnk)' }
        if ($combined -match 'ubisoftconnect\.exe|upc\.exe|uplay://') { return 'Ubisoft Connect Shell Link (.lnk)' }
        if ($combined -match 'eadesktop\.exe|origin\.exe|link2ea|origin2') { return 'EA app Shell Link (.lnk)' }
        if ($combined -match 'battle\.net\.exe|battlenet://') { return 'Battle.net Shell Link (.lnk)' }
        if ($combined -match 'explorer\.exe.*(shell:appsfolder|!|appusermodelid)') { return 'Windows packaged app Shell Link (.lnk)' }
        return 'Standard Windows Shell Link (.lnk)'
    }
    return 'Generated Windows Shell Link (.lnk)'
}

function Get-InternetShortcutInfo {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Internet shortcut not found: $Path" }
    $extension = [System.IO.Path]::GetExtension($Path).ToLowerInvariant()
    if ($extension -notin @('.url','.website')) { throw "Unsupported internet shortcut extension: $extension" }
    $lines = [System.IO.File]::ReadAllLines($Path)
    $inSection = $false
    $url = ''
    $iconFile = ''
    $iconIndex = 0
    foreach ($line in $lines) {
        if ($line -match '^\s*\[(?<section>[^\]]+)\]\s*    try {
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

function Set-InternetShortcutIcon {
    param([Parameter(Mandatory)][string]$ShortcutPath,[Parameter(Mandatory)][string]$IcoPath)
    try {
        return (Set-InternetShortcutIconFile -Path $ShortcutPath -IcoPath $IcoPath)
    } catch {
        if ((Test-ShortcutAccessDeniedException -Exception $_.Exception) -and -not (Test-CurrentProcessIsAdministrator)) {
            throw [System.UnauthorizedAccessException]::new("ACCESS_DENIED: Internet Shortcut is protected and must be queued for the administrator retry. $($_.Exception.Message)")
        }
        throw
    }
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
) {
            $inSection = ([string]$matches['section'] -ieq 'InternetShortcut')
            continue
        }
        if (-not $inSection) { continue }
        if ($line -match '^\s*URL\s*=\s*(.*?)\s*    try {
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
) { $url = [string]$matches[1] }
        elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*    try {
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
) { $iconFile = [Environment]::ExpandEnvironmentVariables(([string]$matches[1]).Trim().Trim('"')) }
        elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)\s*    try {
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
) { $iconIndex = [int]$matches[1] }
    }
    if ([string]::IsNullOrWhiteSpace($url)) { throw "The $extension file has no URL entry in its [InternetShortcut] section." }
    [PSCustomObject]@{
        Path = [System.IO.Path]::GetFullPath($Path)
        Name = [System.IO.Path]::GetFileNameWithoutExtension($Path)
        Url = $url.Trim()
        IconFile = $iconFile
        IconIndex = $iconIndex
        Scheme = $(try { ([uri]$url).Scheme.ToLowerInvariant() } catch { '' })
        Extension = $extension
    }
}

function Set-InternetShortcutIconFile {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$IcoPath)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) { throw "Internet shortcut not found: $Path" }
    if (-not (Test-ValidIcoFile -Path $IcoPath)) { throw "Icon file is missing or invalid: $IcoPath" }

    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $fullIco = [System.IO.Path]::GetFullPath($IcoPath)
    $bytes = [System.IO.File]::ReadAllBytes($fullPath)
    $encoding = [System.Text.Encoding]::Default
    $bom = [byte[]]@()
    $offset = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $encoding = New-Object System.Text.UTF8Encoding($false)
        $bom = [byte[]](0xEF,0xBB,0xBF)
        $offset = 3
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $encoding = [System.Text.Encoding]::Unicode
        $bom = [byte[]](0xFF,0xFE)
        $offset = 2
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        $encoding = [System.Text.Encoding]::BigEndianUnicode
        $bom = [byte[]](0xFE,0xFF)
        $offset = 2
    }
    $body = $encoding.GetString($bytes,$offset,$bytes.Length-$offset)
    $crlf = ([string][char]13) + [char]10
    $lf = [string][char]10
    $cr = [string][char]13
    if ($body.Contains($crlf)) { $newline = $crlf }
    elseif ($body.Contains($lf)) { $newline = $lf }
    elseif ($body.Contains($cr)) { $newline = $cr }
    else { $newline = $crlf }
    $hadTrailingNewline = $body.EndsWith($lf) -or $body.EndsWith($cr)
    $lines = [regex]::Split($body,'\r\n|\n|\r')
    $sectionStart = -1
    $sectionEnd = $lines.Count
    for ($i=0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*\[InternetShortcut\]\s*    try {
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
) { $sectionStart = $i; break }
    }
    if ($sectionStart -lt 0) { throw "No [InternetShortcut] section was found: $fullPath" }
    for ($i=$sectionStart+1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^\s*\[[^\]]+\]\s*    try {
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
) { $sectionEnd = $i; break }
    }

    $rebuilt = New-Object 'System.Collections.Generic.List[string]'
    for ($i=0; $i -lt $sectionStart; $i++) { $rebuilt.Add([string]$lines[$i]) }
    $rebuilt.Add([string]$lines[$sectionStart])
    $rebuilt.Add('IconFile="' + $fullIco + '"')
    $rebuilt.Add('IconIndex=0')
    for ($i=$sectionStart+1; $i -lt $sectionEnd; $i++) {
        if ($lines[$i] -match '^\s*(IconFile|IconIndex)\s*=') { continue }
        $rebuilt.Add([string]$lines[$i])
    }
    for ($i=$sectionEnd; $i -lt $lines.Count; $i++) { $rebuilt.Add([string]$lines[$i]) }
    $newBody = [string]::Join($newline,$rebuilt.ToArray())
    if ($hadTrailingNewline -and -not ($newBody.EndsWith($lf) -or $newBody.EndsWith($cr))) { $newBody += $newline }

    $tempPath = Join-Path (Split-Path -Parent $fullPath) ('.gis-' + [guid]::NewGuid().ToString('N') + '.tmp')
    $attributes = [System.IO.File]::GetAttributes($fullPath)
    $wasReadOnly = (($attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0)
    try {
        if ($wasReadOnly) { [System.IO.File]::SetAttributes($fullPath,($attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly))) }
        $contentBytes = $encoding.GetBytes($newBody)
        if ($bom.Length -gt 0) {
            $complete = New-Object byte[] ($bom.Length + $contentBytes.Length)
            [Array]::Copy($bom,0,$complete,0,$bom.Length)
            [Array]::Copy($contentBytes,0,$complete,$bom.Length,$contentBytes.Length)
            [System.IO.File]::WriteAllBytes($tempPath,$complete)
        } else {
            [System.IO.File]::WriteAllBytes($tempPath,$contentBytes)
        }
        Move-Item -LiteralPath $tempPath -Destination $fullPath -Force -ErrorAction Stop
    } finally {
        if (Test-Path -LiteralPath $tempPath -PathType Leaf) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
        if ($wasReadOnly -and (Test-Path -LiteralPath $fullPath -PathType Leaf)) {
            try { [System.IO.File]::SetAttributes($fullPath,$attributes) } catch { }
        }
    }
    $verify = Get-InternetShortcutInfo -Path $fullPath
    if ([string]$verify.IconFile -ine $fullIco -or [int]$verify.IconIndex -ne 0) {
        throw "Windows shortcut icon fields were not persisted. IconFile='$($verify.IconFile)' IconIndex='$($verify.IconIndex)'"
    }
    return $true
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
