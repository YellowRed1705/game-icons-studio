# ============================================================
# ShortcutFormats.ps1 - native launcher formats and diagnostics
# ============================================================

function Get-ShortcutLauncherType {
    param([string]$Path,[string]$Target,[string]$Arguments,[string]$Url)
    $ext = [System.IO.Path]::GetExtension([string]$Path).ToLowerInvariant()
    if ($ext -in @('.url','.website')) {
        $scheme = ''
        if ([string]$Url -match '^(?<scheme>[A-Za-z][A-Za-z0-9+.-]*):') { $scheme = ([string]$matches['scheme']).ToLowerInvariant() }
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
        $value = ([string]$Target + ' ' + [string]$Arguments).ToLowerInvariant()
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
    $url = ''; $iconFile = ''; $iconIndex = 0; $inSection = $false
    foreach ($line in [System.IO.File]::ReadAllLines($Path)) {
        if ($line -match '^\s*\[(?<section>[^\]]+)\]\s*$') {
            $inSection = ([string]$matches['section'] -ieq 'InternetShortcut')
            continue
        }
        if (-not $inSection) { continue }
        if ($line -match '^\s*URL\s*=\s*(.*?)\s*$') { $url = [string]$matches[1] }
        elseif ($line -match '^\s*IconFile\s*=\s*(.*?)\s*$') { $iconFile = [Environment]::ExpandEnvironmentVariables(([string]$matches[1]).Trim().Trim('"')) }
        elseif ($line -match '^\s*IconIndex\s*=\s*(-?\d+)\s*$') { $iconIndex = [int]$matches[1] }
    }
    if ([string]::IsNullOrWhiteSpace($url)) { throw "The file has no URL entry in its [InternetShortcut] section: $Path" }
    [PSCustomObject]@{
        Path = [System.IO.Path]::GetFullPath($Path)
        Name = [System.IO.Path]::GetFileNameWithoutExtension($Path)
        Url = $url.Trim()
        IconFile = $iconFile
        IconIndex = $iconIndex
        Scheme = $(if ($url -match '^(?<scheme>[A-Za-z][A-Za-z0-9+.-]*):') { ([string]$matches['scheme']).ToLowerInvariant() } else { '' })
    }
}

function Set-InternetShortcutIconFile {
    param([Parameter(Mandatory)][string]$Path,[Parameter(Mandatory)][string]$IcoPath)
    if (-not (Test-ValidIcoFile -Path $IcoPath)) { throw "Icon file is missing or invalid: $IcoPath" }
    $fullPath = [System.IO.Path]::GetFullPath($Path)
    $fullIco = [System.IO.Path]::GetFullPath($IcoPath)
    $bytes = [System.IO.File]::ReadAllBytes($fullPath)
    $encoding = [System.Text.Encoding]::Default
    $bom = [byte[]]@()
    $offset = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) {
        $encoding = New-Object System.Text.UTF8Encoding($false); $bom = [byte[]](0xEF,0xBB,0xBF); $offset = 3
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE) {
        $encoding = [System.Text.Encoding]::Unicode; $bom = [byte[]](0xFF,0xFE); $offset = 2
    } elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF) {
        $encoding = [System.Text.Encoding]::BigEndianUnicode; $bom = [byte[]](0xFE,0xFF); $offset = 2
    }
    $body = $encoding.GetString($bytes,$offset,$bytes.Length-$offset)
    $crlf = ([string][char]13) + [char]10; $lf = [string][char]10; $cr = [string][char]13
    if ($body.Contains($crlf)) { $newline = $crlf } elseif ($body.Contains($lf)) { $newline = $lf } elseif ($body.Contains($cr)) { $newline = $cr } else { $newline = $crlf }
    $trailing = $body.EndsWith($lf) -or $body.EndsWith($cr)
    $lines = [regex]::Split($body,'\r\n|\n|\r')
    $start = -1; $end = $lines.Count
    for ($i=0; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\s*\[InternetShortcut\]\s*$') { $start=$i; break } }
    if ($start -lt 0) { throw "No [InternetShortcut] section was found: $fullPath" }
    for ($i=$start+1; $i -lt $lines.Count; $i++) { if ($lines[$i] -match '^\s*\[[^\]]+\]\s*$') { $end=$i; break } }
    $out = New-Object 'System.Collections.Generic.List[string]'
    for ($i=0; $i -lt $start; $i++) { $out.Add([string]$lines[$i]) }
    $out.Add([string]$lines[$start]); $out.Add('IconFile=' + $fullIco); $out.Add('IconIndex=0')
    for ($i=$start+1; $i -lt $end; $i++) { if ($lines[$i] -notmatch '^\s*(IconFile|IconIndex)\s*=') { $out.Add([string]$lines[$i]) } }
    for ($i=$end; $i -lt $lines.Count; $i++) { $out.Add([string]$lines[$i]) }
    $newBody = [string]::Join($newline,$out.ToArray())
    if ($trailing -and -not ($newBody.EndsWith($lf) -or $newBody.EndsWith($cr))) { $newBody += $newline }
    $attributes = [System.IO.File]::GetAttributes($fullPath)
    $wasReadOnly = (($attributes -band [System.IO.FileAttributes]::ReadOnly) -ne 0)
    $tempPath = Join-Path (Split-Path -Parent $fullPath) ('.gis-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        if ($wasReadOnly) { [System.IO.File]::SetAttributes($fullPath,($attributes -band (-bnot [System.IO.FileAttributes]::ReadOnly))) }
        $content = $encoding.GetBytes($newBody)
        if ($bom.Length -gt 0) {
            $complete = New-Object byte[] ($bom.Length + $content.Length)
            [Array]::Copy($bom,0,$complete,0,$bom.Length)
            [Array]::Copy($content,0,$complete,$bom.Length,$content.Length)
            [System.IO.File]::WriteAllBytes($tempPath,$complete)
        } else { [System.IO.File]::WriteAllBytes($tempPath,$content) }
        Move-Item -LiteralPath $tempPath -Destination $fullPath -Force -ErrorAction Stop
    } finally {
        if (Test-Path -LiteralPath $tempPath -PathType Leaf) { Remove-Item -LiteralPath $tempPath -Force -ErrorAction SilentlyContinue }
        if ($wasReadOnly -and (Test-Path -LiteralPath $fullPath -PathType Leaf)) { try { [System.IO.File]::SetAttributes($fullPath,$attributes) } catch { } }
    }
    $verify = Get-InternetShortcutInfo -Path $fullPath
    if ($verify.IconFile -ine $fullIco -or $verify.IconIndex -ne 0) { throw "Windows did not persist IconFile/IconIndex in '$fullPath'." }
    return $true
}

function Set-InternetShortcutIcon {
    param([Parameter(Mandatory)][string]$ShortcutPath,[Parameter(Mandatory)][string]$IcoPath)
    return (Set-InternetShortcutIconFile -Path $ShortcutPath -IcoPath $IcoPath)
}

function Get-GisFailureDiagnostic {
    param([Parameter(Mandatory)]$Item,[Parameter(Mandatory)][System.Exception]$Exception,[string]$Stage='Icon update',[string]$IcoPath='')
    $url = if ($Item.PSObject.Properties.Name -contains 'InternetUrl') { [string]$Item.InternetUrl } else { '' }
    $hresult = ''; try { $hresult = '0x{0:X8}' -f [int]$Exception.HResult } catch { }
    $message = [string]$Exception.Message
    $advice = 'Check the shortcut path, destination folder permissions and ICO validity.'
    if ((Test-ShortcutAccessDeniedException -Exception $Exception) -or $message -match '(?i)ACCESS_DENIED|access is denied|unauthorized') {
        $advice = 'Windows denied access. Close shortcut Properties/launcher editors and retry. For a protected folder, approve the administrator prompt; also check Controlled Folder Access or antivirus.'
    } elseif ($hresult -eq '0x80070020' -or $message -match '(?i)sharing violation|being used by another process') {
        $advice = 'Another process is holding the shortcut open. Close its Properties dialog or launcher manager, then retry.'
    } elseif ($message -match '(?i)invalid ico|icon file is missing') {
        $advice = 'The ICO file is missing or invalid. Rebuild the artwork/icon and retry.'
    } elseif ($message -match '(?i)url|internet shortcut|protocol') {
        $advice = 'This is an Internet Shortcut. Check that its URI protocol handler is registered in Windows.'
    }
    [PSCustomObject]@{
        Timestamp=(Get-Date).ToString('yyyy-MM-dd HH:mm:ss')
        Name=[string]$Item.Name
        Path=[string]$Item.Path
        LauncherType=(Get-ShortcutLauncherType -Path ([string]$Item.Path) -Target ([string]$Item.Target) -Arguments ([string]$Item.Arguments) -Url $url)
        Stage=$Stage
        Target=[string]$Item.Target
        Arguments=[string]$Item.Arguments
        WorkingDirectory=[string]$Item.WorkingDirectory
        IconPath=$IcoPath
        ErrorType=$Exception.GetType().FullName
        HResult=$hresult
        Message=$message
        Advice=$advice
        StackTrace=[string]$Exception.StackTrace
    }
}

function Save-GisFailureDiagnostics {
    param([Parameter(Mandatory)][string]$Root,[Parameter(Mandatory)][object[]]$Failures)
    if ($Failures.Count -eq 0) { return '' }
    $folder=Join-Path $Root 'Logs'; New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $path=Join-Path $folder ('Failed-Operations-'+(Get-Date -Format 'yyyyMMdd-HHmmss')+'.json')
    $data=[ordered]@{App='Game Icons Studio';Version='6.58';CreatedAt=(Get-Date).ToString('o');Failures=@($Failures)}
    [System.IO.File]::WriteAllText($path,(ConvertTo-Json -InputObject $data -Depth 9),(New-Object System.Text.UTF8Encoding($true)))
    Write-Log "Failure diagnostics saved: $path" 'ERROR' $true
    return $path
}

function ConvertFrom-GisElevatedShortcutResultJson {
    <#
        Parses the helper's result file into a flat sequence of per-path result
        objects. Returning the array normally is important: callers use @()
        and Where-Object to match each result by its shortcut path.
    #>
    param([Parameter(Mandatory)][string]$Json)
    $results = @(ConvertFrom-Json -InputObject $Json)
    if ($results.Count -eq 0) {
        throw 'The elevated shortcut worker returned an empty result set.'
    }
    # Be defensive when an older PowerShell serializer wrapped the result array
    # in one extra array layer.
    if ($results.Count -eq 1 -and $results[0] -is [System.Array]) {
        $results = @($results[0])
    }
    return $results
}

function Invoke-ElevatedShortcutFileOperations {
    <#
        Runs one shared, Unicode-safe worker for protected .lnk/.url operations.
        The worker returns one real result (including the exception text) per path.
    #>
    param([Parameter(Mandatory)][object[]]$Operations)

    $payload = @(
        foreach ($operation in $Operations) {
            $action = [string]$operation.Action
            $path = [System.IO.Path]::GetFullPath([string]$operation.Path)
            if ($action -notin @('UpdateLink','CreateLink','RestoreLink','UrlIcon')) {
                throw "Unsupported elevated shortcut action: $action"
            }
            if ($action -in @('UpdateLink','CreateLink','RestoreLink') -and [System.IO.Path]::GetExtension($path) -ine '.lnk') {
                throw "Shell Link operation requires a .lnk file: $path"
            }
            if ($action -eq 'UrlIcon' -and [System.IO.Path]::GetExtension($path) -notin @('.url','.website')) {
                throw "Internet Shortcut operation requires a .url/.website file: $path"
            }
            if ($action -in @('UpdateLink','RestoreLink','UrlIcon') -and -not (Test-Path -LiteralPath $path -PathType Leaf)) {
                throw "Shortcut not found: $path"
            }
            $icoPath = ''
            if ($action -in @('UpdateLink','CreateLink','UrlIcon')) {
                $icoPath = [System.IO.Path]::GetFullPath([string]$operation.IcoPath)
                if (-not (Test-ValidIcoFile -Path $icoPath)) { throw "Icon file is missing or invalid: $icoPath" }
            }
            [PSCustomObject]@{
                Action = $action
                Path = $path
                IcoPath = $icoPath
                IconLocation = [string]$operation.IconLocation
                TargetPath = [string]$operation.TargetPath
                Arguments = [string]$operation.Arguments
                WorkingDirectory = [string]$operation.WorkingDirectory
            }
        }
    )
    if ($payload.Count -eq 0) { return @() }

    $workerSourcePath = Join-Path $PSScriptRoot 'ShortcutElevatedWorker.ps1'
    if (-not (Test-Path -LiteralPath $workerSourcePath -PathType Leaf)) {
        throw "The Unicode-safe elevated worker is missing: $workerSourcePath"
    }
    foreach ($moduleName in @('NativeShellLinks.ps1','ShortcutTools.ps1','ShortcutFormats.ps1')) {
        if (-not (Test-Path -LiteralPath (Join-Path $PSScriptRoot $moduleName) -PathType Leaf)) {
            throw "The elevated worker dependency is missing: $moduleName"
        }
    }

    $tempFolder = Join-Path ([System.IO.Path]::GetTempPath()) ('GIS-Elevated-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempFolder -Force -ErrorAction Stop | Out-Null
    try {
        $acl = Get-Acl -LiteralPath $tempFolder -ErrorAction Stop
        $adminSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
        $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
            $adminSid,
            [System.Security.AccessControl.FileSystemRights]::Modify,
            ([System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit),
            [System.Security.AccessControl.PropagationFlags]::None,
            [System.Security.AccessControl.AccessControlType]::Allow
        )
        [void]$acl.AddAccessRule($rule)
        Set-Acl -LiteralPath $tempFolder -AclObject $acl -ErrorAction Stop

        # Run from the short-lived exchange folder so a different local
        # administrator account never has to read modules inside the user's
        # OneDrive/profile directory.
        foreach ($moduleName in @('ShortcutElevatedWorker.ps1','NativeShellLinks.ps1','ShortcutTools.ps1','ShortcutFormats.ps1')) {
            Copy-Item -LiteralPath (Join-Path $PSScriptRoot $moduleName) -Destination (Join-Path $tempFolder $moduleName) -Force -ErrorAction Stop
        }
        $workerPath = Join-Path $tempFolder 'ShortcutElevatedWorker.ps1'
        $payloadPath = Join-Path $tempFolder 'operations.json'
        $resultPath = Join-Path $tempFolder 'results.json'
        $json = ConvertTo-Json -InputObject @($payload) -Depth 7 -Compress
        [System.IO.File]::WriteAllText($payloadPath,$json,(New-Object System.Text.UTF8Encoding($false)))

        $engine = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        if (-not (Test-Path -LiteralPath $engine -PathType Leaf)) {
            $engine = (Get-Command powershell.exe -ErrorAction Stop).Source
        }
        $arguments = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' +
            $workerPath + '" -PayloadPath "' + $payloadPath + '" -ResultPath "' + $resultPath + '"'
        Write-Log "Requesting one administrator approval for $($payload.Count) protected shortcut operation(s)." 'WARN' $true
        try {
            $process = Start-Process -FilePath $engine -ArgumentList $arguments -Verb RunAs -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop
        } catch {
            $nativeCode = 0
            try { $nativeCode = ([int]$_.Exception.HResult -band 0xFFFF) } catch { }
            if ($nativeCode -eq 1223 -or $_.Exception.Message -match '(?i)cancelled by the user|operation was canceled') {
                throw [System.UnauthorizedAccessException]::new('ACCESS_DENIED: Administrator approval was cancelled (Windows error 1223).')
            }
            throw "Could not start the elevated shortcut worker: $($_.Exception.GetType().FullName): $($_.Exception.Message)"
        }

        if (-not (Test-Path -LiteralPath $resultPath -PathType Leaf)) {
            throw "The elevated worker exited without a result file (exit code $($process.ExitCode)). Worker='$workerPath'."
        }
        $resultText = [System.IO.File]::ReadAllText($resultPath,[System.Text.Encoding]::UTF8)
        try {
            $results = @(ConvertFrom-GisElevatedShortcutResultJson -Json $resultText)
        } catch {
            throw "The elevated worker returned an invalid result set (exit code $($process.ExitCode)): $($_.Exception.Message)"
        }
        return $results
    } finally {
        try { Remove-Item -LiteralPath $tempFolder -Recurse -Force -ErrorAction SilentlyContinue } catch { }
    }
}
