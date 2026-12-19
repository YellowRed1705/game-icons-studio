# ============================================================
# SelfUpdate.ps1 - GitHub release check and verified self-update
# ============================================================

$script:GisUpdateRepository = 'YellowRed1705/game-icons-studio'

function Get-GisCurrentVersion {
    if (-not [string]::IsNullOrWhiteSpace([string]$script:GisVersion)) {
        return [string]$script:GisVersion
    }
    return '6.59'
}

function Get-GisVersionFromMainFile {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Main.ps1 was not found: $Path"
    }
    $content = [System.IO.File]::ReadAllText($Path)
    $match = [regex]::Match($content, '(?m)^\s*\$script:GisVersion\s*=\s*[''"](?<version>\d+\.\d+)[''"]')
    if (-not $match.Success) {
        throw "Could not read the application version from Main.ps1: $Path"
    }
    return $match.Groups['version'].Value
}

function Get-GisGitHubJson {
    param([Parameter(Mandatory)][string]$Uri)
    $headers = @{
        Accept = 'application/vnd.github+json'
        'X-GitHub-Api-Version' = '2022-11-28'
        'User-Agent' = 'Game-Icons-Studio-Self-Updater'
    }
    return Invoke-RestMethod -Uri $Uri -Method Get -Headers $headers -TimeoutSec 30 -ErrorAction Stop
}

function Compare-GisVersions {
    param([Parameter(Mandatory)][string]$Left,[Parameter(Mandatory)][string]$Right)
    try {
        $leftVersion = [version]($Left.TrimStart('v'))
        $rightVersion = [version]($Right.TrimStart('v'))
        return $leftVersion.CompareTo($rightVersion)
    } catch {
        throw "Invalid release version. Expected a numeric major.minor tag, received '$Left' or '$Right'."
    }
}

function Get-GisLatestReleaseInfo {
    param([string]$CurrentVersion = (Get-GisCurrentVersion))
    $release = Get-GisGitHubJson -Uri "https://api.github.com/repos/$script:GisUpdateRepository/releases/latest"
    if ($release.draft -or $release.prerelease) { throw 'GitHub returned a draft or prerelease instead of the latest stable release.' }
    $tag = [string]$release.tag_name
    if ($tag -notmatch '^v\d+\.\d+$') { throw "The latest GitHub release has an unsupported version tag: $tag" }

    $assets = @($release.assets)
    $upgradeAsset = $assets | Where-Object { [string]$_.name -eq ("Game-Icons-Studio-" + $tag + "-Upgrade.zip") } | Select-Object -First 1
    if ($null -eq $upgradeAsset -or [string]::IsNullOrWhiteSpace([string]$upgradeAsset.browser_download_url)) {
        throw "The latest release $tag does not contain its expected upgrade ZIP."
    }

    $latestVersion = $tag.Substring(1)
    $comparison = Compare-GisVersions -Left $latestVersion -Right $CurrentVersion
    return [PSCustomObject]@{
        ok = $true
        currentVersion = $CurrentVersion
        latestVersion = $latestVersion
        updateAvailable = ($comparison -gt 0)
        releaseUrl = [string]$release.html_url
        releaseNotes = [string]$release.body
        publishedAt = [string]$release.published_at
        assetName = [string]$upgradeAsset.name
        assetUrl = [string]$upgradeAsset.browser_download_url
        assetDigest = [string]$upgradeAsset.digest
        assetSize = [long]$upgradeAsset.size
        tagName = $tag
    }
}

function Test-GisWritableDirectory {
    param([Parameter(Mandatory)][string]$Path)
    if (-not (Test-Path -LiteralPath $Path -PathType Container)) { return $false }
    $probe = Join-Path $Path ('.gis-write-test-' + [guid]::NewGuid().ToString('N') + '.tmp')
    try {
        [System.IO.File]::WriteAllText($probe,'test',(New-Object System.Text.UTF8Encoding($false)))
        Remove-Item -LiteralPath $probe -Force -ErrorAction Stop
        return $true
    } catch {
        try { Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue } catch { }
        return $false
    }
}

function Protect-GisUpdateTempFolder {
    param([Parameter(Mandatory)][string]$Path)
    $acl = Get-Acl -LiteralPath $Path -ErrorAction Stop
    $adminSid = [System.Security.Principal.SecurityIdentifier]::new('S-1-5-32-544')
    $rule = [System.Security.AccessControl.FileSystemAccessRule]::new(
        $adminSid,
        [System.Security.AccessControl.FileSystemRights]::Modify,
        ([System.Security.AccessControl.InheritanceFlags]::ContainerInherit -bor [System.Security.AccessControl.InheritanceFlags]::ObjectInherit),
        [System.Security.AccessControl.PropagationFlags]::None,
        [System.Security.AccessControl.AccessControlType]::Allow
    )
    [void]$acl.AddAccessRule($rule)
    Set-Acl -LiteralPath $Path -AclObject $acl -ErrorAction Stop
}

function Get-GisExpectedUpgradeHash {
    param(
        [Parameter(Mandatory)]$ReleaseInfo,
        [Parameter(Mandatory)][string]$TempFolder
    )
    $digest = [string]$ReleaseInfo.assetDigest
    if ($digest -match '^sha256:([a-fA-F0-9]{64})$') { return $matches[1].ToLowerInvariant() }

    $release = Get-GisGitHubJson -Uri "https://api.github.com/repos/$script:GisUpdateRepository/releases/tags/$($ReleaseInfo.tagName)"
    $sumAsset = @($release.assets) | Where-Object { [string]$_.name -eq 'SHA256SUMS.json' } | Select-Object -First 1
    if ($null -eq $sumAsset) { throw 'The GitHub release does not publish an asset digest or SHA256SUMS.json.' }
    $sumPath = Join-Path $TempFolder 'SHA256SUMS.json'
    Invoke-WebRequest -Uri ([string]$sumAsset.browser_download_url) -OutFile $sumPath -UseBasicParsing -TimeoutSec 60 -ErrorAction Stop
    $sumData = Get-Content -LiteralPath $sumPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $property = $sumData.PSObject.Properties | Where-Object { [string]$_.Name -eq [string]$ReleaseInfo.assetName } | Select-Object -First 1
    if ($null -eq $property) { throw "SHA256SUMS.json does not contain $($ReleaseInfo.assetName)." }
    return ([string]$property.Value).ToLowerInvariant()
}

function Test-GisUpgradeArchive {
    param([Parameter(Mandatory)][string]$ZipPath)
    Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
    $archive = [System.IO.Compression.ZipFile]::OpenRead($ZipPath)
    try {
        if ($archive.Entries.Count -eq 0) { throw 'The upgrade ZIP is empty.' }
        $allowedCount = 0
        $foundPaths = New-Object 'System.Collections.Generic.List[string]'
        foreach ($entry in $archive.Entries) {
            $name = ([string]$entry.FullName).Replace('\','/')
            if ($name.EndsWith('/')) { continue }
            if ($name.StartsWith('/') -or $name -match '^[a-zA-Z]:' -or $name -match '(^|/)\.\.(/|$)') {
                throw "The upgrade archive contains an unsafe path: $name"
            }
            $allowed = $name -match '^Game Icons Studio\.bat$' -or
                $name -match '^data/Create-Shortcut\.ps1$' -or
                $name -match '^data/Assets/(app\.ico|brand\.png)$' -or
                $name -match '^data/src/[A-Za-z0-9_.-]+\.ps1$' -or
                $name -match '^CHANGELOG-v\d+\.\d+\.md$' -or
                $name -match '^UPGRADE-INSTRUCTIONS-v\d+\.\d+\.txt$'
            if (-not $allowed) { throw "The upgrade archive contains an unexpected file: $name" }
            $allowedCount++
            $foundPaths.Add($name)
        }
        if ($allowedCount -lt 5) { throw 'The upgrade ZIP is missing required runtime files.' }
        foreach ($requiredPath in @(
            'Game Icons Studio.bat',
            'data/src/Main.ps1',
            'data/src/SelfUpdate.ps1',
            'data/src/GisUpdateInstaller.ps1',
            'data/src/Logger.ps1'
        )) {
            if (-not $foundPaths.Contains($requiredPath)) {
                throw "The upgrade ZIP is missing a required self-update file: $requiredPath"
            }
        }
    } finally {
        $archive.Dispose()
    }
}

function Resolve-GisInstallationRoot {
    <#
        Main.ps1 passes the data directory as Root (the folder containing
        Icons, Cache, Logs and src). The update installer, however, applies
        archive-relative paths such as data/src/Main.ps1 from the installation
        directory. Resolve that parent and detect the duplicate nested install
        created by the older v6.57 updater so the next update can heal it.
    #>
    param([Parameter(Mandatory)][string]$DataRoot)

    $dataRootFull = [System.IO.Path]::GetFullPath($DataRoot)
    $mainModule = Join-Path $dataRootFull 'src\Main.ps1'
    if (-not (Test-Path -LiteralPath $mainModule -PathType Leaf)) {
        throw "The active data root does not contain src\Main.ps1: $dataRootFull"
    }

    $installRoot = Split-Path -Parent $dataRootFull
    if ([string]::IsNullOrWhiteSpace($installRoot)) {
        throw "Could not resolve the installation directory from data root: $dataRootFull"
    }
    $launcherName = 'Game Icons Studio.bat'
    $launcher = Join-Path $installRoot $launcherName
    $installedMain = Join-Path $installRoot 'data\src\Main.ps1'
    if (-not (Test-Path -LiteralPath $launcher -PathType Leaf) -or
        -not (Test-Path -LiteralPath $installedMain -PathType Leaf)) {
        throw "The application launcher/runtime pair was not found beside the active data directory. Expected '$launcher' and '$installedMain'."
    }

    # v6.57's update installer was passed the data directory instead of the
    # installation directory. That produced app\data\Game Icons Studio.bat
    # plus app\data\data\src. If both levels form a complete install, choose
    # the outermost valid app root and migrate the nested user data into it.
    for ($depth = 0; $depth -lt 4; $depth++) {
        $outerRoot = Split-Path -Parent $installRoot
        if ([string]::IsNullOrWhiteSpace($outerRoot) -or
            [string]::Equals($outerRoot,$installRoot,[System.StringComparison]::OrdinalIgnoreCase)) {
            break
        }
        $outerLauncher = Join-Path $outerRoot $launcherName
        $outerMain = Join-Path $outerRoot 'data\src\Main.ps1'
        if ((Test-Path -LiteralPath $outerLauncher -PathType Leaf) -and
            (Test-Path -LiteralPath $outerMain -PathType Leaf)) {
            $installRoot = $outerRoot
        } else {
            break
        }
    }
    return [System.IO.Path]::GetFullPath($installRoot)
}

function Copy-GisMissingDataTree {
    <#
        Recursively copies only files that do not already exist at the target.
        It does not follow reparse points and never deletes or overwrites files.
    #>
    param(
        [Parameter(Mandatory)][string]$Source,
        [Parameter(Mandatory)][string]$Destination
    )
    $copied = 0
    if (-not (Test-Path -LiteralPath $Source -PathType Container)) { return 0 }
    if (-not (Test-Path -LiteralPath $Destination -PathType Container)) {
        New-Item -ItemType Directory -Path $Destination -Force -ErrorAction Stop | Out-Null
    }

    foreach ($file in @(Get-ChildItem -LiteralPath $Source -File -Force -ErrorAction Stop)) {
        if (($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        $target = Join-Path $Destination $file.Name
        if (-not (Test-Path -LiteralPath $target -PathType Leaf)) {
            Copy-Item -LiteralPath $file.FullName -Destination $target -Force -ErrorAction Stop
            $copied++
        }
    }
    foreach ($directory in @(Get-ChildItem -LiteralPath $Source -Directory -Force -ErrorAction Stop)) {
        if (($directory.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0) { continue }
        $targetDirectory = Join-Path $Destination $directory.Name
        if (-not (Test-Path -LiteralPath $targetDirectory -PathType Container)) {
            New-Item -ItemType Directory -Path $targetDirectory -Force -ErrorAction Stop | Out-Null
        }
        $copied += Copy-GisMissingDataTree -Source $directory.FullName -Destination $targetDirectory
    }
    return $copied
}

function Merge-GisLegacyUserData {
    <#
        v6.57 could create a nested data\data installation. Merge user state
        from that active data root into the canonical app\data folder before
        the runtime is upgraded. Existing files are retained; only mutable
        JSON settings are replaced when the legacy copy is newer, after
        preserving the previous canonical file in UpdateBackups.
    #>
    param(
        [Parameter(Mandatory)][string]$LegacyDataRoot,
        [Parameter(Mandatory)][string]$DestinationDataRoot
    )

    $source = [System.IO.Path]::GetFullPath($LegacyDataRoot)
    $destination = [System.IO.Path]::GetFullPath($DestinationDataRoot)
    if ([string]::Equals($source,$destination,[System.StringComparison]::OrdinalIgnoreCase)) {
        return [PSCustomObject]@{ Skipped=$true; CopiedFiles=0; UpdatedSettings=0; Source=$source; Destination=$destination }
    }
    if (-not (Test-Path -LiteralPath $source -PathType Container)) {
        throw "Legacy data directory does not exist: $source"
    }
    if (-not (Test-Path -LiteralPath $destination -PathType Container)) {
        New-Item -ItemType Directory -Path $destination -Force -ErrorAction Stop | Out-Null
    }

    $copiedFiles = 0
    foreach ($directoryName in @('Icons','Cache','Logs','Backups','UpdateBackups')) {
        $sourceDirectory = Join-Path $source $directoryName
        if (-not (Test-Path -LiteralPath $sourceDirectory -PathType Container)) { continue }
        $destinationDirectory = Join-Path $destination $directoryName
        if (-not (Test-Path -LiteralPath $destinationDirectory -PathType Container)) {
            New-Item -ItemType Directory -Path $destinationDirectory -Force -ErrorAction Stop | Out-Null
        }
        $copiedFiles += Copy-GisMissingDataTree -Source $sourceDirectory -Destination $destinationDirectory
    }

    $updatedSettings = 0
    $stateFiles = @('settings.json','overrides.json','choices.json','knownGames.json','knownShortcutFiles.json','history.json')
    $settingsBackupRoot = Join-Path $destination ('UpdateBackups\DataMigration-' + (Get-Date -Format 'yyyyMMdd-HHmmss'))
    foreach ($fileName in $stateFiles) {
        $sourceFile = Join-Path $source $fileName
        if (-not (Test-Path -LiteralPath $sourceFile -PathType Leaf)) { continue }
        $destinationFile = Join-Path $destination $fileName
        if (-not (Test-Path -LiteralPath $destinationFile -PathType Leaf)) {
            Copy-Item -LiteralPath $sourceFile -Destination $destinationFile -Force -ErrorAction Stop
            $copiedFiles++
            continue
        }

        $sourceItem = Get-Item -LiteralPath $sourceFile -Force -ErrorAction Stop
        $destinationItem = Get-Item -LiteralPath $destinationFile -Force -ErrorAction Stop
        if ($sourceItem.LastWriteTimeUtc -gt $destinationItem.LastWriteTimeUtc) {
            if (-not (Test-Path -LiteralPath $settingsBackupRoot -PathType Container)) {
                New-Item -ItemType Directory -Path $settingsBackupRoot -Force -ErrorAction Stop | Out-Null
            }
            Copy-Item -LiteralPath $destinationFile -Destination (Join-Path $settingsBackupRoot $fileName) -Force -ErrorAction Stop
            Copy-Item -LiteralPath $sourceFile -Destination $destinationFile -Force -ErrorAction Stop
            $updatedSettings++
        }
    }

    return [PSCustomObject]@{
        Skipped = $false
        CopiedFiles = $copiedFiles
        UpdatedSettings = $updatedSettings
        Source = $source
        Destination = $destination
    }
}

function Start-GisSelfUpdate {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$RequestedVersion
    )
    # Main.ps1's Root parameter is the app's data directory (app\data),
    # while archive entries are relative to the installation directory (app).
    $dataRoot = [System.IO.Path]::GetFullPath($Root)
    $activeMain = [System.IO.Path]::GetFullPath((Join-Path $dataRoot 'src\Main.ps1'))
    $moduleMain = [System.IO.Path]::GetFullPath((Join-Path $PSScriptRoot 'Main.ps1'))
    if (-not [string]::Equals($activeMain,$moduleMain,[System.StringComparison]::OrdinalIgnoreCase)) {
        throw "The updater module and active Main.ps1 do not belong to the same installation. Active='$activeMain'; module='$moduleMain'."
    }

    $installRoot = Resolve-GisInstallationRoot -DataRoot $dataRoot
    $launcher = Join-Path $installRoot 'Game Icons Studio.bat'
    $canonicalMain = Join-Path $installRoot 'data\src\Main.ps1'
    if (-not (Test-Path -LiteralPath $launcher -PathType Leaf) -or
        -not (Test-Path -LiteralPath $canonicalMain -PathType Leaf)) {
        throw "The canonical installation is incomplete: $installRoot"
    }

    $currentVersion = Get-GisCurrentVersion
    $activeFileVersion = Get-GisVersionFromMainFile -Path $activeMain
    if ($activeFileVersion -ne $currentVersion) {
        throw "The running version ($currentVersion) does not match the active Main.ps1 ($activeFileVersion). Refusing to update a mismatched installation."
    }
    $latest = Get-GisLatestReleaseInfo -CurrentVersion $currentVersion
    if (-not $latest.updateAvailable) { throw "This installation is already current (v$currentVersion)." }
    if ([string]$latest.latestVersion -ne [string]$RequestedVersion) {
        throw "The requested version does not match GitHub's latest release. Expected v$($latest.latestVersion). Run Check for updates again."
    }

    $tempFolder = Join-Path ([System.IO.Path]::GetTempPath()) ('GIS-SelfUpdate-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tempFolder -Force -ErrorAction Stop | Out-Null
    try {
        Protect-GisUpdateTempFolder -Path $tempFolder
        $zipPath = Join-Path $tempFolder ([string]$latest.assetName)
        Write-Log "Downloading Game Icons Studio v$($latest.latestVersion) from GitHub Releases." 'INFO' $true
        Invoke-WebRequest -Uri ([string]$latest.assetUrl) -OutFile $zipPath -UseBasicParsing -TimeoutSec 180 -ErrorAction Stop
        if (-not (Test-Path -LiteralPath $zipPath -PathType Leaf)) { throw 'GitHub did not return the upgrade ZIP.' }
        if ($latest.assetSize -gt 0 -and (Get-Item -LiteralPath $zipPath).Length -ne $latest.assetSize) {
            throw 'The downloaded ZIP size does not match the GitHub release metadata.'
        }
        $expectedHash = Get-GisExpectedUpgradeHash -ReleaseInfo $latest -TempFolder $tempFolder
        if ($expectedHash -notmatch '^[a-f0-9]{64}$') { throw 'GitHub returned an invalid SHA-256 digest.' }
        $actualHash = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualHash -ne $expectedHash) { throw 'SHA-256 verification failed. The update archive will not be installed.' }

        Test-GisUpgradeArchive -ZipPath $zipPath
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction Stop
        $stageFolder = Join-Path $tempFolder 'staged'
        New-Item -ItemType Directory -Path $stageFolder -Force | Out-Null
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath,$stageFolder)

        $stagedMain = Join-Path $stageFolder 'data\src\Main.ps1'
        $stagedUpdater = Join-Path $stageFolder 'data\src\SelfUpdate.ps1'
        $stagedInstaller = Join-Path $stageFolder 'data\src\GisUpdateInstaller.ps1'
        foreach ($requiredFile in @($stagedMain,$stagedUpdater,$stagedInstaller,(Join-Path $stageFolder 'Game Icons Studio.bat'))) {
            if (-not (Test-Path -LiteralPath $requiredFile -PathType Leaf)) {
                throw "The update package is incomplete. Missing: $requiredFile"
            }
        }
        $packageVersion = Get-GisVersionFromMainFile -Path $stagedMain
        if ($packageVersion -ne [string]$latest.latestVersion) {
            throw "The update package version ($packageVersion) does not match the GitHub release ($($latest.latestVersion))."
        }

        $installerSource = Join-Path $PSScriptRoot 'GisUpdateInstaller.ps1'
        if (-not (Test-Path -LiteralPath $installerSource -PathType Leaf)) { throw 'The bundled self-update installer is missing from this version.' }
        $installerCopy = Join-Path $tempFolder 'GisUpdateInstaller.ps1'
        Copy-Item -LiteralPath $installerSource -Destination $installerCopy -Force
        $migrationModuleSource = Join-Path $PSScriptRoot 'SelfUpdate.ps1'
        if (-not (Test-Path -LiteralPath $migrationModuleSource -PathType Leaf)) { throw 'The data migration helper is missing from this version.' }
        Copy-Item -LiteralPath $migrationModuleSource -Destination (Join-Path $tempFolder 'SelfUpdate.ps1') -Force

        $parentProcessId = $PID
        $installDirs = @(
            $installRoot,
            (Join-Path $installRoot 'data'),
            (Join-Path $installRoot 'data/src'),
            (Join-Path $installRoot 'data/Assets')
        ) | Where-Object { Test-Path -LiteralPath $_ -PathType Container }
        $needsElevation = $false
        foreach ($dir in $installDirs) {
            if (-not (Test-GisWritableDirectory -Path $dir)) { $needsElevation = $true; break }
        }
        $engine = Join-Path $PSHOME 'pwsh.exe'
        if (-not (Test-Path -LiteralPath $engine -PathType Leaf)) {
            $engine = Join-Path $env:SystemRoot 'System32/WindowsPowerShell/v1.0/powershell.exe'
        }
        if (-not (Test-Path -LiteralPath $engine -PathType Leaf)) { throw 'A PowerShell host was not found to run the updater.' }

        $arguments = @(
            '-NoLogo',
            '-NoProfile',
            '-NonInteractive',
            '-ExecutionPolicy Bypass',
            '-File',
            ('"' + $installerCopy + '"'),
            '-Root',
            ('"' + [System.IO.Path]::GetFullPath($installRoot) + '"'),
            '-LegacyDataRoot',
            ('"' + [System.IO.Path]::GetFullPath($dataRoot) + '"'),
            '-Stage',
            ('"' + [System.IO.Path]::GetFullPath($stageFolder) + '"'),
            '-Version',
            ('"' + [string]$latest.latestVersion + '"'),
            '-ParentProcessId',
            [string]$parentProcessId,
            '-TempRoot',
            ('"' + [System.IO.Path]::GetFullPath($tempFolder) + '"')
        ) -join ' '
        if ($needsElevation) {
            Write-Log 'The installation folder is protected. The update installer will request administrator approval after the app closes.' 'WARN' $true
            $process = Start-Process -FilePath $engine -ArgumentList $arguments -Verb RunAs -WindowStyle Hidden -PassThru -ErrorAction Stop
        } else {
            $process = Start-Process -FilePath $engine -ArgumentList $arguments -WindowStyle Hidden -PassThru -ErrorAction Stop
        }
        return [PSCustomObject]@{
            ok = $true
            latestVersion = [string]$latest.latestVersion
            installerProcessId = [int]$process.Id
            requiresAdministrator = [bool]$needsElevation
            installationRoot = [string]$installRoot
        }
    } catch {
        try { Remove-Item -LiteralPath $tempFolder -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        throw
    }
}
