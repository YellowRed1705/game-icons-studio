# ============================================================
# SelfUpdate.ps1 - GitHub release check and verified self-update
# ============================================================

$script:GisUpdateRepository = 'YellowRed1705/game-icons-studio'

function Get-GisCurrentVersion {
    if (-not [string]::IsNullOrWhiteSpace([string]$script:GisVersion)) {
        return [string]$script:GisVersion
    }
    return '6.57'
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
        }
        if ($allowedCount -lt 5) { throw 'The upgrade ZIP is missing required runtime files.' }
    } finally {
        $archive.Dispose()
    }
}

function Start-GisSelfUpdate {
    param(
        [Parameter(Mandatory)][string]$Root,
        [Parameter(Mandatory)][string]$RequestedVersion
    )
    $currentVersion = Get-GisCurrentVersion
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

        $installerSource = Join-Path $PSScriptRoot 'GisUpdateInstaller.ps1'
        if (-not (Test-Path -LiteralPath $installerSource -PathType Leaf)) { throw 'The bundled self-update installer is missing from this version.' }
        $installerCopy = Join-Path $tempFolder 'GisUpdateInstaller.ps1'
        Copy-Item -LiteralPath $installerSource -Destination $installerCopy -Force

        $parentProcessId = $PID
        $installDirs = @(
            $Root,
            (Join-Path $Root 'data'),
            (Join-Path $Root 'data/src'),
            (Join-Path $Root 'data/Assets')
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
            ('"' + [System.IO.Path]::GetFullPath($Root) + '"'),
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
        }
    } catch {
        try { Remove-Item -LiteralPath $tempFolder -Recurse -Force -ErrorAction SilentlyContinue } catch { }
        throw
    }
}
