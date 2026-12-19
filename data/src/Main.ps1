# ============================================================
#  Main.ps1 - Game Icons Studio (v6.56)
#  Menu: Full Auto | Smart Auto | Manual | Selected Files Only
#        Revision | Manual Search | Rebuild | Cache
# ============================================================

#Requires -Version 5.1

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# $ScriptDir is where the .ps1 modules live (the 'src' folder).
# $Root is the application root (its parent) where user-facing data
# lives: settings.json, overrides.json, Cache, Logs, Icons.
$ScriptDir = $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($ScriptDir)) { $ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
$Root = Split-Path -Parent $ScriptDir
if ([string]::IsNullOrWhiteSpace($Root)) { $Root = $ScriptDir }
$script:GisVersion = '6.56'

# ---- Load modules (from the src folder) ----
. (Join-Path $ScriptDir 'Logger.ps1')
. (Join-Path $ScriptDir 'UiTools.ps1')
. (Join-Path $ScriptDir 'Settings.ps1')
. (Join-Path $ScriptDir 'SelfUpdate.ps1')
. (Join-Path $ScriptDir 'ShortcutTools.ps1')
. (Join-Path $ScriptDir 'SteamGridDB.ps1')
. (Join-Path $ScriptDir 'IconTools.ps1')
. (Join-Path $ScriptDir 'ExplorerRefresh.ps1')
. (Join-Path $ScriptDir 'IconBackup.ps1')
. (Join-Path $ScriptDir 'Maintenance.ps1')
. (Join-Path $ScriptDir 'SelectionPage.ps1')
. (Join-Path $ScriptDir 'ModernDialogs.ps1')
. (Join-Path $ScriptDir 'Workflows.ps1')
. (Join-Path $ScriptDir 'WebServer.ps1')
. (Join-Path $ScriptDir 'WebApp.ps1')

function Show-Banner {
    Write-Host ''
    Write-Host '  ============================================================' -ForegroundColor DarkCyan
    Write-Host '   GAME ICONS STUDIO  v6.56' -ForegroundColor Cyan
    Write-Host '   Game and app icons, with safe restore history.' -ForegroundColor Gray
    Write-Host '   Find game covers and app icons. Modernize your shortcuts.' -ForegroundColor DarkGray
    Write-Host '  ============================================================' -ForegroundColor DarkCyan
}

# ============================================================
#  RUN CONTEXT
# ============================================================

function Get-RunContext {
    <#
        Builds the shared context for a run: settings, API key,
        connection check, target folder, working dirs, overrides,
        saved choices, style, and the artwork category (plan rule 7).
        Returns $null when setup fails or is cancelled.
    #>
    param(
        [Parameter(Mandatory)][string]$Root,
        [bool]$AskCategory = $true,
        [bool]$SkipFolderPrompt = $false,
        [bool]$SkipKeyPrompt = $false
    )

    $settings = Get-Settings -Root $Root

    # Browser mode starts with an empty server-side key context. The browser
    # validates its own localStorage key and supplies it per request.
    # Classic CMD mode prompts for a session-only key on every run.
    if ($SkipKeyPrompt) {
        $apiKey = ''
    } else {
        $apiKey = Get-ApiKey -Root $Root -Settings $settings
        try {
            if (-not (Test-SgdbConnection -ApiKey $apiKey)) {
                Write-Log 'Could not reach SteamGridDB. Check your internet connection or try again later.' 'ERROR'
                return $null
            }
        } catch [System.UnauthorizedAccessException] {
            Write-Log 'Your SteamGridDB API key was rejected (HTTP 401). No API key is stored on disk.' 'ERROR'
            Write-Log 'Run the tool again and enter a valid key.' 'WARN'
            return $null
        }
        Write-Log 'SteamGridDB connection OK.' 'OK'
    }

    if ($SkipFolderPrompt) {
        # The file-picker mode chooses files directly; folder set later.
        $folder = if (-not [string]::IsNullOrWhiteSpace($settings.LastFolder)) { $settings.LastFolder } else { [Environment]::GetFolderPath('Desktop') }
    } else {
        $folder = Select-ShortcutFolder -Root $Root -Settings $settings
        if ([string]::IsNullOrWhiteSpace($folder)) {
            Write-Log 'No folder selected. Returning to menu.' 'WARN'
            return $null
        }
        Write-Log "Target folder: $folder" 'INFO'
    }

    $iconsDir = Join-Path $Root 'Icons'
    $cacheDir = Join-Path $Root 'Cache'
    foreach ($d in @($iconsDir, $cacheDir)) {
        if (-not (Test-Path $d)) { New-Item -ItemType Directory -Path $d -Force | Out-Null }
    }

    $overrides = Get-Overrides -Root $Root
    if ($overrides.Count -gt 0) {
        Write-Log "Loaded $($overrides.Count) manual override(s) from overrides.json" 'INFO'
    }
    $savedChoices = Get-SavedChoices -Root $Root
    if ($savedChoices.Count -gt 0) {
        Write-Log "Loaded $($savedChoices.Count) saved cover choice(s) from choices.json" 'INFO'
    }

    # ---- Artwork category: GRID only ----
    # Game Icons Studio uses square 1:1 grid covers exclusively.
    # Icon and Logo modes were removed to keep the flow simple; the
    # user is never asked to choose a category.
    $category = 'square'
    if ($settings.PreferredArtwork -ne 'square') {
        $settings.PreferredArtwork = 'square'
        Save-Settings -Root $Root -Settings $settings
    }

    return [PSCustomObject]@{
        Root         = $Root
        Settings     = $settings
        ApiKey       = $apiKey
        Folder       = $folder
        IconsDir     = $iconsDir
        CacheDir     = $cacheDir
        Overrides    = $overrides
        SavedChoices = $savedChoices
        ChoicesDirty = $false
        Category     = $category
        TopN         = [Math]::Max(10, [int]$settings.InteractiveTopN)
        Meta         = @{}
        Style        = @{
            CornerRadiusPercent = [int]$settings.RoundedCornerPercent
            BorderWidthPercent  = [int]$settings.BorderWidthPercent
            BorderColor         = [string]$settings.BorderColor
            ShadowEnabled       = [bool]$settings.ShadowEnabled
        }
    }
}

function Get-ScannedShortcuts {
    <#
        Scans the context folder, normalizes names and collects
        per-game metadata (release year from "(2018)" patterns,
        Steam AppID from targets) for the matching engine.
        Returns @{ Shortcuts; Meta } or $null.
    #>
    param([Parameter(Mandatory)]$Ctx)

    Write-Log 'Scanning for .lnk files...' 'INFO'
    $shortcuts = @(Get-Shortcuts -Folder $Ctx.Folder)
    if ($shortcuts.Count -eq 0) {
        Write-Log 'No shortcuts found in the selected folder.' 'WARN'
        return $null
    }
    Write-Log "Found $($shortcuts.Count) shortcut(s)." 'OK'

    $meta = @{}
    foreach ($s in $shortcuts) {
        if ($s.Status -eq 'Failed') { continue }
        $s.NormalizedName = Get-NormalizedGameName -Name $s.Name
        if (-not $meta.ContainsKey($s.NormalizedName)) {
            $meta[$s.NormalizedName] = @{
                Year  = Get-GameYearFromName -Name $s.Name
                AppId = Get-ShortcutSteamAppId -Target $s.Target -Arguments $s.Arguments
            }
        }
    }
    return @{ Shortcuts = $shortcuts; Meta = $meta }
}

# ============================================================
#  RESOLVE ENGINE
# ============================================================

function New-ArtworkResolution {
    <#
        Builds a standard resolution entry for one game.
        DeleteRaw removes stale cached artwork so a newly chosen
        URL is always downloaded fresh.
    #>
    param(
        [Parameter(Mandatory)]$Ctx,
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$Safe,
        [Parameter(Mandatory)][string]$IcoPath,
        [Parameter(Mandatory)][string]$Url,
        [string]$Kind = 'square',
        [string]$GameName = '',
        [double]$Score = 1.0,
        [bool]$Saved = $false,
        [bool]$DeleteRaw = $true
    )

    $urlPath = ($Url -split '\?')[0]
    $ext = [System.IO.Path]::GetExtension($urlPath)
    if ([string]::IsNullOrWhiteSpace($ext)) { $ext = '.png' }
    $rawPath = Join-Path $Ctx.CacheDir "$Safe$ext"

    # Custom images are first stored in the local /cache endpoint. Point the
    # ICO converter at the exact on-disk source instead of a non-existent
    # game-name path, otherwise drag/drop imports can fail at build time.
    if ($Url -match '^/cache/') {
        $cacheLeaf = [uri]::UnescapeDataString(($urlPath -replace '^/cache/', ''))
        $cacheLeaf = [System.IO.Path]::GetFileName($cacheLeaf)
        $localSource = Join-Path $Ctx.CacheDir $cacheLeaf
        if (Test-Path -LiteralPath $localSource -PathType Leaf) { $rawPath = $localSource }
    } elseif ($DeleteRaw -and (Test-Path $rawPath)) {
        Remove-Item -Path $rawPath -Force -ErrorAction SilentlyContinue
    }
    if ([string]::IsNullOrWhiteSpace($GameName)) { $GameName = $Name }

    return @{
        IcoPath    = $IcoPath
        ArtworkUrl = $Url
        RawPath    = $rawPath
        Kind       = $Kind
        GameName   = $GameName
        Score      = $Score
        Cached     = $false
        Failed     = $false
        Saved      = $Saved
    }
}

function Resolve-Shortcuts {
    <#
        The matching engine. Per unique game: cached icon ->
        saved manual choice -> override pin -> Steam AppID ->
        year-aware fuzzy match (with confirmation screen when
        ambiguous in Smart/Manual modes) -> covers (interactive
        top-N or automatic best). Returns @{ Resolutions; Pending }.
    #>
    param(
        [Parameter(Mandatory)]$Ctx,
        [Parameter(Mandatory)]$Shortcuts,
        [bool]$Force = $false,
        [bool]$ConfirmMatches = $false,
        [bool]$InteractiveCovers = $false,
        [bool]$RepickSaved = $false
    )

    $resolutions = @{}
    $pending = New-Object System.Collections.Generic.List[object]
    $pendingIndex = 0
    $usePlaceholders = [bool]$Ctx.Settings.PlaceholderCovers
    $minScore = [double]$Ctx.Settings.MinimumMatchScore

    $uniqueNames = @($Shortcuts | Where-Object { $_.Status -ne 'Failed' } |
        ForEach-Object { $_.NormalizedName } | Sort-Object -Unique)
    Write-Log "Unique game names to resolve: $($uniqueNames.Count)" 'INFO'

    $safeNameCounts = @{}
    foreach ($candidateName in $uniqueNames) {
        $candidateSafe = Get-SafeFileName -Name ([string]$candidateName)
        if (-not $safeNameCounts.ContainsKey($candidateSafe)) { $safeNameCounts[$candidateSafe] = 0 }
        $safeNameCounts[$candidateSafe]++
    }

    $idx = 0
    foreach ($nameRaw in $uniqueNames) {
        $name = [string]$nameRaw
        $idx++
        $safe = Get-SafeFileName -Name $name
        # Only immutable, content-addressed ICOs are trusted as a cache hit.
        # Legacy <safe>.ico files are left untouched and rebuilt once after
        # upgrading so Explorer no longer depends on an overwritten path.
        $cachedIcoPath = Get-ContentAddressedIconCachePath -IconsDir $Ctx.IconsDir -SafeName $safe
        $icoPath = Join-Path $Ctx.IconsDir "$safe.ico" # legacy backup/compatibility path
        $tag = "[$idx/$($uniqueNames.Count)]"

        if (-not $Force -and -not [string]::IsNullOrWhiteSpace([string]$cachedIcoPath)) {
            $resolutions[$name] = @{ IcoPath = $cachedIcoPath; Cached = $true; Failed = $false; GameName = $name; Score = 1.0 }
            Write-Log "$tag '$name' -> immutable cached icon reused: $cachedIcoPath" 'DEBUG'
            continue
        }
        # Preserve the legacy cache when the sanitized name is unambiguous.
        # If two different items collapse to the same safe name, rebuild both
        # into identity-specific paths rather than sharing a legacy ICO.
        if (-not $Force -and $safeNameCounts[$safe] -le 1 -and (Test-ValidIcoFile -Path $icoPath)) {
            $resolutions[$name] = @{ IcoPath = $icoPath; Cached = $true; Failed = $false; GameName = $name; Score = 1.0 }
            Write-Log "$tag '$name' -> legacy cached icon preserved until an explicit Rebuild." 'DEBUG'
            continue
        }

        # ---- Saved manual choice: the user's pick always wins ----
        if ($Ctx.SavedChoices.ContainsKey($name) -and -not ($InteractiveCovers -and $RepickSaved)) {
            $saved = $Ctx.SavedChoices[$name]
            $savedKind = if ($saved.PSObject.Properties.Name -contains 'Kind' -and $saved.Kind) { [string]$saved.Kind } else { 'square' }
            $savedGame = if ($saved.PSObject.Properties.Name -contains 'GameName' -and $saved.GameName) { [string]$saved.GameName } else { $name }
            $resolutions[$name] = New-ArtworkResolution -Ctx $Ctx -Name $name -Safe $safe -IcoPath $icoPath `
                -Url ([string]$saved.Url) -Kind $savedKind -GameName $savedGame -Score 1.0 -Saved $true -DeleteRaw:$Force
            Write-Log "$tag '$name' -> saved manual choice reused." 'OK'
            continue
        }

        try {
            # ---- Game matching ----
            $gameId = 0
            $matchedName = $null
            $matchScore = 1.0

            if ($Ctx.Overrides.ContainsKey($name)) {
                $gameId = [int]$Ctx.Overrides[$name]
                $matchedName = Get-SgdbGameNameById -ApiKey $Ctx.ApiKey -GameId $gameId
                Write-Log "$tag '$name' -> OVERRIDE pinned to '$matchedName' (ID $gameId)" 'INFO'
            } else {
                $year = 0; $appId = 0
                if ($Ctx.Meta.ContainsKey($name)) {
                    $year = [int]$Ctx.Meta[$name].Year
                    $appId = [int64]$Ctx.Meta[$name].AppId
                }

                $match = Resolve-GameMatch -ApiKey $Ctx.ApiKey -Name $name -Year $year -SteamAppId $appId -MinScore $minScore

                # Auto mode is always silent: take the best match.
                # Hand-fixing happens in the visual Change Icons mode.
                if ($match.GameId -gt 0) {
                    $gameId = $match.GameId
                    $matchedName = $match.GameName
                    $matchScore = $match.Score
                }
            }

            if ($gameId -le 0) {
                if ($usePlaceholders) {
                    $resolutions[$name] = @{ Placeholder = $true; IcoPath = $icoPath; GameName = $name; Failed = $false; Cached = $false }
                    Write-Log "$tag '$name' -> no confident match, placeholder cover will be generated." 'WARN'
                } else {
                    $resolutions[$name] = @{ Failed = $true; Reason = 'No confident match on SteamGridDB' }
                    Write-Log "$tag '$name' -> no confident match, skipping." 'WARN'
                }
                continue
            }

            # ---- Covers: always the best automatic pick ----
            $artworkUrl = $null
            $artworkKind = $null

            if ([string]::IsNullOrWhiteSpace($artworkUrl)) {
                $best = Get-BestArtwork -ApiKey $Ctx.ApiKey -GameId $gameId -Category $Ctx.Category
                if ($null -ne $best) {
                    $artworkUrl = $best.Url
                    $artworkKind = $best.Kind
                }
            }

            if ([string]::IsNullOrWhiteSpace($artworkUrl)) {
                if ($usePlaceholders) {
                    $resolutions[$name] = @{ Placeholder = $true; IcoPath = $icoPath; GameName = $matchedName; Failed = $false; Cached = $false }
                    Write-Log "$tag '$name' -> matched '$matchedName' but no artwork; placeholder cover will be generated." 'WARN'
                } else {
                    $resolutions[$name] = @{ Failed = $true; Reason = 'Match found but no artwork available' }
                    Write-Log "$tag '$name' -> matched '$matchedName' but no artwork found." 'WARN'
                }
                continue
            }

            $resolutions[$name] = New-ArtworkResolution -Ctx $Ctx -Name $name -Safe $safe -IcoPath $icoPath `
                -Url $artworkUrl -Kind $artworkKind -GameName $matchedName -Score $matchScore -DeleteRaw:$Force
            Write-Log "$tag '$name' -> '$matchedName' (score $matchScore, artwork: $artworkKind)" 'OK'
        } catch [System.UnauthorizedAccessException] {
            Write-Log 'API key became invalid mid-run. Aborting search phase.' 'ERROR'
            break
        } catch {
            $resolutions[$name] = @{ Failed = $true; Reason = $_.Exception.Message }
            Write-Log "$tag '$name' -> resolve failed: $($_.Exception.Message)" 'ERROR'
        }
    }

    # Convert the generic List to a plain array so downstream
    # @() and property access never hit the List type-binding bug.
    $pendingArr = @()
    foreach ($entry in $pending) { $pendingArr += $entry }
    return [PSCustomObject]@{ Resolutions = $resolutions; Pending = $pendingArr }
}

# ============================================================
#  COVER SELECTION (browser page)
# ============================================================

function Invoke-CoverSelection {
    param(
        $Ctx,
        $Pending,
        $Resolutions
    )

    # Normalize $Pending to a plain array WITHOUT @() wrapping a
    # generic List (that wrapping threw 'Argument types do not
    # match' on some PowerShell builds). Build the array by hand.
    $items = @()
    if ($null -ne $Pending) {
        foreach ($entry in $Pending) { $items += $entry }
    }
    if ($items.Count -eq 0) { return }

    Write-Host ''
    Write-Log "Opening cover selection page for $($items.Count) game(s)..." 'INFO'
    $htmlPath = New-SelectionPage -Root $Ctx.Root -Pending $items
    try {
        Start-Process -FilePath $htmlPath
    } catch {
        Write-Log "Could not open the browser automatically. Open this file manually: $htmlPath" 'WARN'
    }
    Write-Host ''
    Write-Host '  1. Pick a cover for each game in the browser (top scored is preselected).' -ForegroundColor Cyan
    Write-Host '  2. Press COPY CODE on the page.' -ForegroundColor Cyan
    Write-Host '  3. Paste the code below and press Enter.' -ForegroundColor Cyan
    Write-Host ''
    $choices = Read-SelectionChoices

    foreach ($p in $items) {
        $choice = 1
        # String key + explicit int parsing: avoids the hashtable
        # type-binding mismatch that crashed v5/v5.1 here.
        $idxKey = [string]([int]$p.Index)
        if ($choices.ContainsKey($idxKey)) {
            $parsedChoice = 0
            if ([int]::TryParse([string]$choices[$idxKey], [ref]$parsedChoice)) { $choice = $parsedChoice }
        }
        $candList = @($p.Candidates)
        if ($choice -lt 1 -or $choice -gt $candList.Count) { $choice = 1 }
        $cand = $candList[$choice - 1]

        $pName = [string]$p.Name
        $Resolutions[$pName] = New-ArtworkResolution -Ctx $Ctx -Name $pName -Safe ([string]$p.Safe) -IcoPath ([string]$p.IcoPath) `
            -Url ([string]$cand.Url) -Kind ([string]$p.Kind) -GameName ([string]$p.GameName) -Score ([double]$p.Score) -DeleteRaw $true

        $Ctx.SavedChoices[$pName] = [PSCustomObject]@{
            Url      = [string]$cand.Url
            GameName = [string]$p.GameName
            Kind     = [string]$p.Kind
            PickedAt = (Get-Date -Format 'yyyy-MM-dd HH:mm')
        }
        $Ctx.ChoicesDirty = $true
        Write-Log "Selection: '$($p.Name)' -> cover #$choice" 'OK'
    }

    # Persist picks IMMEDIATELY: an interrupted run never loses them
    if ($Ctx.ChoicesDirty) {
        Save-SavedChoices -Root $Ctx.Root -Choices $Ctx.SavedChoices
        $Ctx.ChoicesDirty = $false
        Write-Log "choices.json written ($($Ctx.SavedChoices.Count) saved choice(s))." 'OK'
    }
}

# ============================================================
#  FOLDER ICON CUSTOMIZATION
# ============================================================

# ============================================================
#  APPLY PIPELINE (download -> build -> backup -> apply -> report)
# ============================================================

function Send-ApplyProgress {
    param(
        [scriptblock]$Callback,
        [Parameter(Mandatory)][string]$Phase,
        [int]$Current = 0,
        [int]$Total = 0,
        [Parameter(Mandatory)][string]$Label,
        [string]$Item = '',
        [string]$Status = 'running'
    )
    if (-not $Callback) { return }
    $percent = if ($Total -gt 0) {
        [Math]::Min(100, [Math]::Max(0, [int][Math]::Round(($Current * 100.0) / $Total)))
    } elseif ($Status -eq 'complete') { 100 } else { 0 }
    $payload = @{
        type = 'progress'; phase = $Phase; current = $Current; total = $Total
        percent = $percent; label = $Label; item = $Item; status = $Status
    }
    try { $null = & $Callback $payload } catch {
        # UI disconnects must never cancel or break an icon operation.
    }
}

function Invoke-ApplyPipeline {
    param(
        [Parameter(Mandatory)]$Ctx,
        [Parameter(Mandatory)]$Shortcuts,
        [Parameter(Mandatory)]$Resolutions,
        [bool]$Force = $false,
        [TimeSpan]$ResolveDuration = [TimeSpan]::Zero,
        [scriptblock]$ProgressCallback = $null
    )

    $swTotal = [System.Diagnostics.Stopwatch]::StartNew()
    $phaseTimes = New-Object System.Collections.Generic.List[object]
    if ($ResolveDuration.TotalMilliseconds -gt 0) {
        $phaseTimes.Add([PSCustomObject]@{ Name = 'Scan + match'; Span = $ResolveDuration })
    }
    $usePlaceholders = [bool]$Ctx.Settings.PlaceholderCovers
    $style = $Ctx.Style

    # ---------- Build the download queue ----------
    $downloadQueue = New-Object System.Collections.Generic.List[object]
    foreach ($key in @($Resolutions.Keys)) {
        $r = $Resolutions[$key]
        if ($r.Failed -or $r.Cached -or $r.Placeholder) { continue }
        if ([string]::IsNullOrWhiteSpace($r.ArtworkUrl) -or [string]::IsNullOrWhiteSpace($r.RawPath)) { continue }
        if (($r.ArtworkUrl -notlike "/cache/*") -and -not (Test-Path $r.RawPath)) {
            $downloadQueue.Add([PSCustomObject]@{ Url = $r.ArtworkUrl; Dest = $r.RawPath })
        }
    }

    # ---------- PHASE 2/5: Download (hard-timeout HttpClient) ----------
    $swPhase = [System.Diagnostics.Stopwatch]::StartNew()
    if ($downloadQueue.Count -gt 0) {
        Show-PhaseBanner "PHASE 2/5: DOWNLOAD ($($downloadQueue.Count) covers)"

        $throttle = [Math]::Max(1, [int]$Ctx.Settings.ParallelDownloads)
        $dlDone = 0
        $dlTotal = $downloadQueue.Count
        Send-ApplyProgress -Callback $ProgressCallback -Phase 'download' -Current 0 -Total $dlTotal -Label 'Downloading cover art' -Status 'running'

        if ($PSVersionTable.PSVersion.Major -ge 7) {
            $downloadResults = @($downloadQueue | ForEach-Object -ThrottleLimit $throttle -Parallel {
                # HttpClient with a HARD timeout covering the WHOLE
                # transfer (Invoke-WebRequest -TimeoutSec does not,
                # which froze v4 runs on stalled CDN connections).
                $item = $_
                $ok = $false; $err = $null; $attempts = 0
                while (-not $ok -and $attempts -lt 3) {
                    $attempts++
                    $client = $null
                    try {
                        if (Test-Path $item.Dest) { $ok = $true; break }
                        $client = [System.Net.Http.HttpClient]::new()
                        $client.Timeout = [TimeSpan]::FromSeconds(45)
                        $null = $client.DefaultRequestHeaders.UserAgent.TryParseAdd('Mozilla/5.0 (Windows NT 10.0; Win64; x64) SGDB-Icon-Updater/5.0')
                        $bytes = $client.GetByteArrayAsync($item.Url).GetAwaiter().GetResult()
                        if ($null -eq $bytes -or $bytes.Length -lt 100) { throw 'Empty or invalid response' }
                        [System.IO.File]::WriteAllBytes($item.Dest, $bytes)
                        $ok = $true
                    } catch {
                        $err = $_.Exception.Message
                        Start-Sleep -Milliseconds (350 * $attempts)
                    } finally {
                        if ($client) { $client.Dispose() }
                    }
                }
                [PSCustomObject]@{ Dest = $item.Dest; Ok = $ok; Error = $err }
            } | ForEach-Object {
                $dlDone++
                $downloadName = [System.IO.Path]::GetFileNameWithoutExtension($_.Dest)
                Show-InlineProgress -Current $dlDone -Total $dlTotal -Label 'Downloading' -Item $downloadName
                Send-ApplyProgress -Callback $ProgressCallback -Phase 'download' -Current $dlDone -Total $dlTotal -Label 'Downloading cover art' -Item $downloadName -Status $(if ($_.Ok) { 'ok' } else { 'failed' })
                $_
            })
        } else {
            try { Add-Type -AssemblyName System.Net.Http -ErrorAction Stop } catch { }
            $downloadResults = @(foreach ($item in $downloadQueue) {
                $ok = $false; $err = $null; $attempts = 0
                while (-not $ok -and $attempts -lt 3) {
                    $attempts++
                    $client = $null
                    try {
                        if (Test-Path $item.Dest) { $ok = $true; break }
                        $client = [System.Net.Http.HttpClient]::new()
                        $client.Timeout = [TimeSpan]::FromSeconds(45)
                        $null = $client.DefaultRequestHeaders.UserAgent.TryParseAdd('Mozilla/5.0 (Windows NT 10.0; Win64; x64) SGDB-Icon-Updater/5.0')
                        $bytes = $client.GetByteArrayAsync($item.Url).GetAwaiter().GetResult()
                        if ($null -eq $bytes -or $bytes.Length -lt 100) { throw 'Empty or invalid response' }
                        [System.IO.File]::WriteAllBytes($item.Dest, $bytes)
                        $ok = $true
                    } catch {
                        $err = $_.Exception.Message
                        Start-Sleep -Milliseconds (350 * $attempts)
                    } finally {
                        if ($client) { $client.Dispose() }
                    }
                }
                $dlDone++
                $downloadName = [System.IO.Path]::GetFileNameWithoutExtension($item.Dest)
                Show-InlineProgress -Current $dlDone -Total $dlTotal -Label 'Downloading' -Item $downloadName
                Send-ApplyProgress -Callback $ProgressCallback -Phase 'download' -Current $dlDone -Total $dlTotal -Label 'Downloading cover art' -Item $downloadName -Status $(if ($ok) { 'ok' } else { 'failed' })
                [PSCustomObject]@{ Dest = $item.Dest; Ok = $ok; Error = $err }
            })
        }
        Complete-InlineProgress

        # ---- Failures: log, drop dead saved choices, placeholder rescue ----
        $failedDownloads = @($downloadResults | Where-Object { -not $_.Ok })
        foreach ($f in $failedDownloads) {
            Write-Log "Download failed: $($f.Dest) ($($f.Error))" 'ERROR'
            foreach ($key in @($Resolutions.Keys)) {
                $r = $Resolutions[$key]
                if (-not $r.Failed -and -not $r.Cached -and -not $r.Placeholder -and $r.RawPath -eq $f.Dest) {
                    if ($r.Saved -and $Ctx.SavedChoices.ContainsKey($key)) {
                        $Ctx.SavedChoices.Remove($key)
                        $Ctx.ChoicesDirty = $true
                        Write-Log "Saved choice for '$key' is no longer downloadable; removed from choices.json. Re-pick it later." 'WARN'
                    }
                    if ($usePlaceholders) {
                        $Resolutions[$key] = @{ Placeholder = $true; IcoPath = $r.IcoPath; GameName = $key; Failed = $false; Cached = $false }
                    } else {
                        $r.Failed = $true
                        $r.Reason = "Download failed: $($f.Error)"
                    }
                }
            }
        }
        Write-Log "Downloads complete. OK: $(@($downloadResults).Count - $failedDownloads.Count), Failed: $($failedDownloads.Count)" 'INFO'
        Send-ApplyProgress -Callback $ProgressCallback -Phase 'download' -Current $dlTotal -Total $dlTotal -Label 'Cover downloads complete' -Item "$(@($downloadResults).Count - $failedDownloads.Count) successful, $($failedDownloads.Count) failed" -Status 'complete'
    } else {
        Send-ApplyProgress -Callback $ProgressCallback -Phase 'download' -Current 0 -Total 0 -Label 'Selected cover art is already cached' -Status 'complete'
    }
    $phaseTimes.Add([PSCustomObject]@{ Name = 'Download'; Span = $swPhase.Elapsed })

    if ($Ctx.ChoicesDirty) {
        Save-SavedChoices -Root $Ctx.Root -Choices $Ctx.SavedChoices
        $Ctx.ChoicesDirty = $false
        Write-Log 'choices.json updated.' 'INFO'
    }

    # ---------- SAFETY BACKUP (before managed ICO files can be overwritten) ----------
    $backupTransaction = $null
    Send-ApplyProgress -Callback $ProgressCallback -Phase 'backup' -Current 0 -Total 1 -Label 'Creating a restore point' -Status 'running'
    try {
        $retentionLimit = 50
        if ($Ctx.Settings.PSObject.Properties.Name -contains 'BackupRetentionLimit') { $retentionLimit = [int]$Ctx.Settings.BackupRetentionLimit }
        $backupTransaction = New-IconBackupTransaction -Root $Ctx.Root -Shortcuts $Shortcuts -Resolutions $Resolutions -RetentionLimit $retentionLimit
        Send-ApplyProgress -Callback $ProgressCallback -Phase 'backup' -Current 1 -Total 1 -Label 'Restore point created' -Status 'complete'
    } catch {
        Send-ApplyProgress -Callback $ProgressCallback -Phase 'backup' -Current 0 -Total 1 -Label 'Restore point creation failed — no icons changed' -Status 'failed'
        Write-Log "SAFETY STOP: $($_.Exception.Message)" 'ERROR' $true
        Write-Log 'The ICO build/apply phase was cancelled because a complete restore point could not be created.' 'ERROR' $true
        foreach ($item in @($Shortcuts)) {
            if ($null -ne $item -and $item.Status -ne 'Failed') {
                $item.Status = 'Failed'
                $item.Detail = 'Safety backup failed; no icons were changed.'
            }
        }
        return
    }

    # ---------- PHASE 3/5: Build ICO files ----------
    $swPhase = [System.Diagnostics.Stopwatch]::StartNew()
    $buildKeys = @($Resolutions.Keys | Where-Object { -not $Resolutions[$_].Failed -and -not $Resolutions[$_].Cached })
    Show-PhaseBanner "PHASE 3/5: BUILD ICONS ($($buildKeys.Count) icons)"
    Write-Log "Building .ico files (16-256 px, rounded: $($style.CornerRadiusPercent)%, border: $($style.BorderWidthPercent)%, shadow: $($style.ShadowEnabled))" 'INFO' $true

    $buildDone = 0
    Send-ApplyProgress -Callback $ProgressCallback -Phase 'build' -Current 0 -Total $buildKeys.Count -Label 'Building Windows icons' -Status 'running'
    foreach ($name in $buildKeys) {
        $r = $Resolutions[$name]
        $buildDone++
        Show-InlineProgress -Current $buildDone -Total $buildKeys.Count -Label 'Building' -Item $name
        Send-ApplyProgress -Callback $ProgressCallback -Phase 'build' -Current $buildDone -Total $buildKeys.Count -Label 'Building Windows icons' -Item $name -Status 'running'

        $stagingIcoPath = Join-Path $Ctx.CacheDir ('.ico-stage-' + [guid]::NewGuid().ToString('N') + '.tmp')
        try {
            $contain = ($r.Kind -eq 'logo')
            if ($r.Placeholder) {
                $safe = Get-SafeFileName -Name $name
                $pngPath = Join-Path $Ctx.CacheDir ($safe + '_placeholder.png')
                $null = New-PlaceholderCover -GameName $r.GameName -OutputPath $pngPath
                $convertParams = @{
                    SourcePath = $pngPath
                    OutputPath = $stagingIcoPath
                    CornerRadiusPercent = $style.CornerRadiusPercent
                    BorderWidthPercent = $style.BorderWidthPercent
                    BorderColor = $style.BorderColor
                    ShadowEnabled = $style.ShadowEnabled
                }
                $null = ConvertTo-Ico @convertParams
            } else {
                $convertParams = @{
                    SourcePath = $r.RawPath
                    OutputPath = $stagingIcoPath
                    CornerRadiusPercent = $style.CornerRadiusPercent
                    BorderWidthPercent = $style.BorderWidthPercent
                    BorderColor = $style.BorderColor
                    ShadowEnabled = $style.ShadowEnabled
                    Contain = $contain
                }
                $null = ConvertTo-Ico @convertParams
            }

            # Publish only after the complete ICO has been written and validated.
            # The destination is immutable and derived from the actual output
            # bytes, not merely the shortcut name or source URL.
            $safeForIcon = Get-SafeFileName -Name $name
            $publishedIcoPath = Publish-ContentAddressedIco -StagingPath $stagingIcoPath -IconsDir $Ctx.IconsDir -SafeName $safeForIcon -IdentityKey $name
            $r.IcoPath = $publishedIcoPath
            Write-Log "Content-addressed ICO ready: $([System.IO.Path]::GetFileName($publishedIcoPath))" 'DEBUG' $true
        } catch {
            try { if (Test-Path -LiteralPath $stagingIcoPath -PathType Leaf) { Remove-Item -LiteralPath $stagingIcoPath -Force -ErrorAction SilentlyContinue } } catch { }
            $r.Failed = $true
            $r.Reason = "ICO conversion or publish failed: $($_.Exception.Message)"
            Write-Log "ICO conversion/publish failed for '$name': $($_.Exception.Message)" 'ERROR' $true
        }
    }
    Complete-InlineProgress
    Send-ApplyProgress -Callback $ProgressCallback -Phase 'build' -Current $buildKeys.Count -Total $buildKeys.Count -Label 'Icon building complete' -Status 'complete'
    $phaseTimes.Add([PSCustomObject]@{ Name = 'Build icons'; Span = $swPhase.Elapsed })

    # ---------- PHASE 4/5: Apply ----------
    $swPhase = [System.Diagnostics.Stopwatch]::StartNew()
    Show-PhaseBanner "PHASE 4/5: APPLY ($(@($Shortcuts).Count) items)"

    $applyDone = 0
    $applyTotal = @($Shortcuts).Count
    $elevationQueue = New-Object System.Collections.Generic.List[object]
    $fileElevationQueue = New-Object System.Collections.Generic.List[object]
    Send-ApplyProgress -Callback $ProgressCallback -Phase 'apply' -Current 0 -Total $applyTotal -Label 'Applying icons to shortcuts' -Status 'running'
    foreach ($s in $Shortcuts) {
        $applyDone++
        Show-InlineProgress -Current $applyDone -Total $applyTotal -Label 'Applying' -Item $s.Name
        Send-ApplyProgress -Callback $ProgressCallback -Phase 'apply' -Current $applyDone -Total $applyTotal -Label 'Applying icons to shortcuts' -Item $s.Name -Status 'running'
        if ($s.Status -eq 'Failed') { continue }

        $r = $Resolutions[[string]$s.NormalizedName]
        if ($null -eq $r) {
            $s.Status = 'Skipped'
            $s.Detail = 'No artwork resolution was selected.'
            continue
        }
        if ($r.Failed) {
            $s.Status = 'Failed'
            $s.Detail = if (-not [string]::IsNullOrWhiteSpace([string]$r.Reason)) { [string]$r.Reason } else { 'Artwork download or ICO generation failed.' }
            $failureException = [System.InvalidOperationException]::new([string]$s.Detail)
            $s | Add-Member -NotePropertyName FailureDetails -NotePropertyValue (Get-GisFailureDiagnostic -Item $s -Exception $failureException -Stage 'Artwork download / ICO generation' -IcoPath ([string]$r.IcoPath)) -Force
            Write-Log "Could not prepare an icon for '$($s.Name)': $($s.Detail)" 'ERROR' $true
            continue
        }

        try {
            $isFolder = $false
            if ($s.PSObject.Properties.Name -contains 'IsFolder') {
                $isFolder = [bool]$s.IsFolder
            } else {
                $isFolder = Test-Path -Path $s.Path -PathType Container -ErrorAction SilentlyContinue
            }

            if ($isFolder) {
                Set-FolderCustomIcon -FolderPath $s.Path -IcoPath $r.IcoPath
            } elseif ($s.PSObject.Properties.Name -contains 'IsInternetShortcut' -and [bool]$s.IsInternetShortcut) {
                Set-InternetShortcutIcon -ShortcutPath ([string]$s.Path) -IcoPath ([string]$r.IcoPath)
            } elseif ($s.PSObject.Properties.Name -contains 'IsGeneratedFileShortcut' -and [bool]$s.IsGeneratedFileShortcut) {
                $shortcutParams = @{
                    FilePath = [string]$s.SourcePath
                    ShortcutPath = [string]$s.Path
                    IcoPath = [string]$r.IcoPath
                }
                if ($s.PSObject.Properties.Name -contains 'LaunchTargetPath' -and -not [string]::IsNullOrWhiteSpace([string]$s.LaunchTargetPath)) {
                    $shortcutParams.LaunchTargetPath = [string]$s.LaunchTargetPath
                    $shortcutParams.LaunchArguments = [string]$s.LaunchArguments
                    $shortcutParams.LaunchWorkingDirectory = [string]$s.LaunchWorkingDirectory
                }
                Set-FileCustomIconShortcut @shortcutParams
            } else {
                Set-ShortcutIcon -ShortcutPath $s.Path -IcoPath $r.IcoPath
            }

            # A converted .url source is deleted only after the new .lnk has
            # been safely backed up and its custom icon has been persisted.
            if ($s.PSObject.Properties.Name -contains 'IsNewlyConvertedUrlShortcut' -and
                [bool]$s.IsNewlyConvertedUrlShortcut -and
                $s.PSObject.Properties.Name -contains 'SourceUrlPath' -and
                (Test-Path -LiteralPath ([string]$s.SourceUrlPath) -PathType Leaf)) {
                try {
                    Remove-Item -LiteralPath ([string]$s.SourceUrlPath) -Force -ErrorAction Stop
                    Write-Log "Converted launcher source removed after verified .lnk update: $($s.SourceUrlPath)" 'INFO'
                } catch {
                    Write-Log "The new .lnk is ready, but the original .url could not be removed: $($s.SourceUrlPath)" 'WARN'
                }
            }

            $s.Status = 'Updated'
            $s.Detail = if ($r.Placeholder) { '-> placeholder cover' } else { "-> $([System.IO.Path]::GetFileName($r.IcoPath))" }
            Write-Log "Updated: $($s.Name)" 'OK' $true
        } catch {
            $isExistingShortcut = ([System.IO.Path]::GetExtension([string]$s.Path) -ieq '.lnk') -and
                (-not $isFolder) -and
                (-not ($s.PSObject.Properties.Name -contains 'IsGeneratedFileShortcut' -and [bool]$s.IsGeneratedFileShortcut))
            $isInternetShortcut = ($s.PSObject.Properties.Name -contains 'IsInternetShortcut') -and [bool]$s.IsInternetShortcut
            $isGeneratedFileShortcut = ($s.PSObject.Properties.Name -contains 'IsGeneratedFileShortcut') -and [bool]$s.IsGeneratedFileShortcut
            if ((Test-ShortcutAccessDeniedException -Exception $_.Exception) -and
                -not (Test-CurrentProcessIsAdministrator) -and
                ($isExistingShortcut -or $isInternetShortcut -or $isGeneratedFileShortcut)) {
                if ($isExistingShortcut) {
                    $elevationQueue.Add([PSCustomObject]@{
                        ShortcutPath = [string]$s.Path
                        IcoPath = [string]$r.IcoPath
                        Item = $s
                    })
                    $s.Status = 'Pending'
                    $s.Detail = 'Waiting for one administrator approval to update this protected Shell Link.'
                    Write-Log "Protected Shell Link queued for the administrator retry: $($s.Path)" 'WARN' $true
                } else {
                    if ($isInternetShortcut) {
                        $operation = [PSCustomObject]@{
                            Action = 'UrlIcon'
                            Path = [string]$s.Path
                            IcoPath = [string]$r.IcoPath
                            Item = $s
                        }
                    } else {
                        $sourcePath = [string]$s.SourcePath
                        $targetPath = ''
                        $arguments = ''
                        $workingDirectory = [string]$s.LaunchWorkingDirectory
                        if ($s.PSObject.Properties.Name -contains 'LaunchTargetPath' -and -not [string]::IsNullOrWhiteSpace([string]$s.LaunchTargetPath)) {
                            $targetPath = [System.IO.Path]::GetFullPath([string]$s.LaunchTargetPath)
                            $arguments = [string]$s.LaunchArguments
                        } else {
                            $extension = [System.IO.Path]::GetExtension($sourcePath).ToLowerInvariant()
                            if ($extension -in @('.ps1','.psm1','.psd1')) {
                                $engine = ''
                                try { $engine = (Get-Command pwsh.exe -ErrorAction Stop).Source } catch { }
                                if ([string]::IsNullOrWhiteSpace($engine)) {
                                    try { $engine = (Get-Command powershell.exe -ErrorAction Stop).Source } catch { }
                                }
                                if ([string]::IsNullOrWhiteSpace($engine)) { throw 'PowerShell executable was not found for the generated shortcut.' }
                                $targetPath = $engine
                                $arguments = '-NoLogo -NoProfile -ExecutionPolicy Bypass -File "' + $sourcePath + '"'
                            } elseif ($extension -in @('.bat','.cmd')) {
                                $targetPath = [string]$env:ComSpec
                                if ([string]::IsNullOrWhiteSpace($targetPath)) { $targetPath = Join-Path $env:SystemRoot 'System32\cmd.exe' }
                                $arguments = '/d /c ""' + $sourcePath + '""'
                            } else {
                                $targetPath = [System.IO.Path]::GetFullPath($sourcePath)
                            }
                        }
                        if ([string]::IsNullOrWhiteSpace($workingDirectory)) { $workingDirectory = [System.IO.Path]::GetDirectoryName($sourcePath) }
                        $operation = [PSCustomObject]@{
                            Action = 'CreateLink'
                            Path = [string]$s.Path
                            IcoPath = [string]$r.IcoPath
                            TargetPath = $targetPath
                            Arguments = $arguments
                            WorkingDirectory = $workingDirectory
                            Item = $s
                        }
                    }
                    $fileElevationQueue.Add($operation)
                    $s.Status = 'Pending'
                    $s.Detail = 'Waiting for one administrator approval for this protected shortcut file.'
                    Write-Log "Protected shortcut file operation queued for the administrator retry: $($s.Path)" 'WARN' $true
                }
            } else {
                $elevationQueue.Add([PSCustomObject]@{
                    ShortcutPath = [string]$s.Path
                    IcoPath = [string]$r.IcoPath
                    Item = $s
                })
                $s.Status = 'Pending'
                $s.Detail = 'Waiting for one administrator approval to update this protected shortcut.'
                Write-Log "Shortcut needs elevated write access; queued for the single batch permission prompt: $($s.Path)" 'WARN' $true
                $s.Status = 'Failed'
                $s.Detail = $_.Exception.Message
                $s | Add-Member -NotePropertyName FailureDetails -NotePropertyValue (Get-GisFailureDiagnostic -Item $s -Exception $_.Exception -Stage 'Apply icon' -IcoPath ([string]$r.IcoPath)) -Force
                Write-Log "Failed to update '$($s.Name)': $($_.Exception.Message)" 'ERROR' $true
            }
        }
    }

    if ($elevationQueue.Count -gt 0) {
        try {
            $elevatedUpdates = @(
                foreach ($queued in $elevationQueue) {
                    [PSCustomObject]@{ ShortcutPath = $queued.ShortcutPath; IcoPath = $queued.IcoPath }
                }
            )
            $elevatedResults = @(Invoke-ElevatedShortcutIconUpdates -Updates $elevatedUpdates)
            foreach ($queued in $elevationQueue) {
                $result = $elevatedResults | Where-Object {
                    [string]::Equals([string]$_.ShortcutPath,[string]$queued.ShortcutPath,[System.StringComparison]::OrdinalIgnoreCase)
                } | Select-Object -First 1
                if ($null -ne $result -and [bool]$result.Success) {
                    $queued.Item.Status = 'Updated'
                    $queued.Item.Detail = '-> ' + [System.IO.Path]::GetFileName($queued.IcoPath) + ' (administrator approval)'
                    Write-Log "Updated with administrator approval: $($queued.Item.Name)" 'OK' $true
                } else {
                    $queued.Item.Status = 'Failed'
                    $queued.Item.Detail = if ($null -ne $result -and -not [string]::IsNullOrWhiteSpace([string]$result.Error)) {
                        [string]$result.Error
                    } else {
                        'The elevated helper did not return a verified result for this shortcut.'
                    }
                    $failureException = [System.InvalidOperationException]::new([string]$queued.Item.Detail)
                    $queued.Item | Add-Member -NotePropertyName FailureDetails -NotePropertyValue (Get-GisFailureDiagnostic -Item $queued.Item -Exception $failureException -Stage 'Administrator retry' -IcoPath ([string]$queued.IcoPath)) -Force
                    Write-Log "Elevated update failed for '$($queued.Item.Name)': $($queued.Item.Detail)" 'ERROR' $true
                }
            }
        } catch {
            foreach ($queued in $elevationQueue) {
                $queued.Item.Status = 'Failed'
                $queued.Item.Detail = $_.Exception.Message
            }
            Write-Log "The elevated shortcut batch did not complete: $($_.Exception.Message)" 'ERROR' $true
        }
    }

    if ($fileElevationQueue.Count -gt 0) {
        try {
            $fileOperations = @(
                foreach ($queued in $fileElevationQueue) {
                    [PSCustomObject]@{
                        Action = [string]$queued.Action
                        Path = [string]$queued.Path
                        IcoPath = [string]$queued.IcoPath
                        TargetPath = [string]$queued.TargetPath
                        Arguments = [string]$queued.Arguments
                        WorkingDirectory = [string]$queued.WorkingDirectory
                    }
                }
            )
            $fileResults = @(Invoke-ElevatedShortcutFileOperations -Operations $fileOperations)
            foreach ($queued in $fileElevationQueue) {
                $result = $fileResults | Where-Object {
                    [string]::Equals([string]$_.Path,[string]$queued.Path,[System.StringComparison]::OrdinalIgnoreCase)
                } | Select-Object -First 1
                if ($null -ne $result -and [bool]$result.Success) {
                    $queued.Item.Status = 'Updated'
                    $queued.Item.Detail = '-> ' + [System.IO.Path]::GetFileName($queued.IcoPath) + ' (administrator approval)'
                    Write-Log "Updated protected shortcut with administrator approval: $($queued.Item.Name)" 'OK' $true
                } else {
                    $queued.Item.Status = 'Failed'
                    $queued.Item.Detail = if ($null -ne $result -and -not [string]::IsNullOrWhiteSpace([string]$result.Error)) {
                        [string]$result.Error
                    } else {
                        'The elevated helper did not return a verified result for this shortcut file.'
                    }
                    $failureException = [System.InvalidOperationException]::new([string]$queued.Item.Detail)
                    $queued.Item | Add-Member -NotePropertyName FailureDetails -NotePropertyValue (Get-GisFailureDiagnostic -Item $queued.Item -Exception $failureException -Stage 'Administrator retry' -IcoPath ([string]$queued.IcoPath)) -Force
                    Write-Log "Elevated shortcut file operation failed for '$($queued.Item.Name)': $($queued.Item.Detail)" 'ERROR' $true
                }
            }
        } catch {
            foreach ($queued in $fileElevationQueue) {
                $queued.Item.Status = 'Failed'
                $queued.Item.Detail = $_.Exception.Message
                $queued.Item | Add-Member -NotePropertyName FailureDetails -NotePropertyValue (Get-GisFailureDiagnostic -Item $queued.Item -Exception $_.Exception -Stage 'Administrator retry' -IcoPath ([string]$queued.IcoPath)) -Force
            }
            Write-Log "The elevated shortcut file batch failed: $($_.Exception.Message)" 'ERROR' $true
        }
    }

    Complete-InlineProgress
    Send-ApplyProgress -Callback $ProgressCallback -Phase 'apply' -Current $applyTotal -Total $applyTotal -Label 'Shortcut updates complete' -Status 'complete'
    $phaseTimes.Add([PSCustomObject]@{ Name = 'Apply'; Span = $swPhase.Elapsed })

    # ---------- PHASE 5/5: Refresh + report ----------
    Show-PhaseBanner 'PHASE 5/5: REFRESH + REPORT'
    Send-ApplyProgress -Callback $ProgressCallback -Phase 'refresh' -Current 0 -Total 1 -Label 'Refreshing Windows Explorer' -Status 'running'
    Update-ExplorerIcons
    Send-ApplyProgress -Callback $ProgressCallback -Phase 'refresh' -Current 1 -Total 1 -Label 'Windows Explorer refresh complete' -Status 'complete'

    $total       = @($Shortcuts).Count
    $updated     = @($Shortcuts | Where-Object { $_.Status -eq 'Updated' }).Count
    $placeholder = @($Shortcuts | Where-Object { $_.Status -eq 'Updated' -and $_.Detail -eq '-> placeholder cover' }).Count
    $skipped     = @($Shortcuts | Where-Object { $_.Status -eq 'Skipped' }).Count
    $failed      = @($Shortcuts | Where-Object { $_.Status -eq 'Failed' }).Count
    $matched     = $updated - $placeholder

    $swTotal.Stop()
    $maxCount = [Math]::Max(1, $total)

    Write-Host ''
    Write-Host '  ============================================================' -ForegroundColor DarkCyan
    Write-Host '   REPORT' -ForegroundColor Cyan
    Write-Host '  ============================================================' -ForegroundColor DarkCyan
    Write-Host "   Total scanned : $total   |   Total time: $(Format-Duration $swTotal.Elapsed)"
    Write-Host ''
    Show-CountBar -Label 'Matched'     -Value $matched     -Max $maxCount -Color Cyan
    Show-CountBar -Label 'Updated'     -Value $updated     -Max $maxCount -Color Green
    Show-CountBar -Label 'Placeholder' -Value $placeholder -Max $maxCount -Color Magenta
    Show-CountBar -Label 'Skipped'     -Value $skipped     -Max $maxCount -Color Yellow
    Show-CountBar -Label 'Failed'      -Value $failed      -Max $maxCount -Color Red
    Write-Host ''
    foreach ($phase in $phaseTimes) {
        Write-Host ("   {0,-16} {1}" -f $phase.Name, (Format-Duration $phase.Span)) -ForegroundColor DarkGray
    }
    Write-Host '  ============================================================' -ForegroundColor DarkCyan

    if ($skipped -gt 0 -or $failed -gt 0) {
        Write-Host ''
        Write-Host '   Details for skipped / failed items:' -ForegroundColor DarkGray
        foreach ($s in $Shortcuts | Where-Object { $_.Status -in @('Skipped','Failed') }) {
            Write-Host "    - [$($s.Status)] $($s.Name): $($s.Detail)" -ForegroundColor DarkGray
        }
    }

    Write-Log "Report - Total: $total, Matched: $matched, Updated: $updated, Placeholder: $placeholder, Skipped: $skipped, Failed: $failed" 'INFO' $true
}

# ============================================================
#  UPDATE RUN (Full Auto / Smart Auto / Manual / Rebuild)
# ============================================================

function Invoke-UpdateRun {
    param(
        [Parameter(Mandatory)][string]$Root,
        [ValidateSet('auto')][string]$Mode = 'auto'
    )

    $ctx = Get-RunContext -Root $Root -AskCategory $true
    if ($null -eq $ctx) { return }

    $scan = Get-ScannedShortcuts -Ctx $ctx
    if ($null -eq $scan) { return }
    $ctx.Meta = $scan.Meta
    $shortcuts = $scan.Shortcuts

    # Optional rebuild of cached icons with current settings
    $force = $false
    $existingIcons = @(Get-ChildItem -Path $ctx.IconsDir -Filter '*.ico' -File -ErrorAction SilentlyContinue)
    if ($existingIcons.Count -gt 0) {
        Write-Host ''
        Write-Host "  $($existingIcons.Count) cached icon(s) found from previous runs." -ForegroundColor Cyan
        if (Read-YesNoKey -Prompt '  Rebuild ALL icons with the current settings?') {
            $force = $true
            Write-Log 'Force rebuild enabled.' 'INFO'
        }
    }

    Write-Log 'Mode: AUTO (whole folder, best match + best cover, no questions)' 'INFO'

    Show-PhaseBanner 'PHASE 1/5: SCAN + MATCH'
    $swResolve = [System.Diagnostics.Stopwatch]::StartNew()
    # Silent: never confirm matches, never interactive covers. To
    # hand-fix specific icons, use menu option [2] Change Icons.
    $result = Resolve-Shortcuts -Ctx $ctx -Shortcuts $shortcuts -Force $force `
        -ConfirmMatches $false -InteractiveCovers $false -RepickSaved $false
    $swResolve.Stop()

    Invoke-ApplyPipeline -Ctx $ctx -Shortcuts $shortcuts -Resolutions $result.Resolutions -Force $force -ResolveDuration $swResolve.Elapsed

    # To fix specific icons afterwards, use menu option [2] Change Icons.
}

function Write-ErrorDetails {
    <#
        Pinpoint crash reporter: exception type, exact file, line
        number, offending line text, and the full stack trace -
        printed to BOTH console and log.
    #>
    param(
        [Parameter(Mandatory)]$ErrorRecord,
        [string]$Context = 'Unhandled'
    )
    try {
        Write-Log "$Context error: $($ErrorRecord.Exception.GetType().FullName): $($ErrorRecord.Exception.Message)" 'ERROR'
        $inv = $ErrorRecord.InvocationInfo
        if ($null -ne $inv -and $inv.ScriptLineNumber -gt 0) {
            $file = [System.IO.Path]::GetFileName([string]$inv.ScriptName)
            Write-Log ("Location: {0}:{1}  ->  {2}" -f $file, $inv.ScriptLineNumber, ([string]$inv.Line).Trim()) 'ERROR'
        }
        if ($ErrorRecord.ScriptStackTrace) {
            Write-Log "Stack trace:" 'ERROR'
            foreach ($line in ($ErrorRecord.ScriptStackTrace -split "`r?`n")) {
                Write-Log "  $line" 'ERROR'
            }
        }
    } catch {
        Write-Host "FATAL (reporter failed): $($ErrorRecord.Exception.Message)" -ForegroundColor Red
    }
}

# ============================================================
#  MAIN MENU
# ============================================================

function Invoke-MainMenu {
    Show-Banner
    Initialize-Logger -Root $Root

    while ($true) {
        Write-Host ''
        Write-Host '   [1] Studio (Browser)  - do everything in a guided browser app  [recommended]' -ForegroundColor White
        Write-Host '   [2] Auto (CMD)        - scan the whole folder, best match + best cover' -ForegroundColor Gray
        Write-Host '   [3] Change Icons (CMD)- pick specific shortcuts, match game + cover visually' -ForegroundColor Gray
        Write-Host '   [5] Cache management' -ForegroundColor DarkGray
        Write-Host '   [0] Exit' -ForegroundColor DarkGray
        $choice = Read-KeyChoice -Prompt '  Choose [Enter = 1]:' -Allowed @('1','2','3','5','0') -Default '1'

        try {
            switch ($choice) {
                '1' { Invoke-BrowserMode -Root $Root }
                '2' { Invoke-UpdateRun -Root $Root -Mode 'auto' }
                '3' { Invoke-ChangeIconsMode -Root $Root }
                '5' { Invoke-CacheMenu -Root $Root }
                '0' {
                    Write-Log 'Session finished.' 'INFO' $true
                    return
                }
                default { }
            }
        } catch [System.UnauthorizedAccessException] {
            Write-Log 'SteamGridDB API key was rejected during the operation. Check it and try again.' 'ERROR'
        } catch {
            # Pinpoint reporter: names the file + line so any future
            # crash is diagnosable at a glance. The menu keeps running.
            Write-ErrorDetails -ErrorRecord $_ -Context 'Operation'
            Write-Host ''
            Write-Host '  Something went wrong, but your pins and choices are saved.' -ForegroundColor Yellow
            Write-Host '  The details above (file + line) pinpoint the cause. Back to menu.' -ForegroundColor Yellow
        }
    }
}

# ---- Entry point: browser-first, never crash ----
try {
    Show-Banner
    Initialize-Logger -Root $Root
    Invoke-BrowserMode -Root $Root
} catch {
    Write-ErrorDetails -ErrorRecord $_ -Context 'Unhandled'
    Write-Host ''
    Write-Host '  Something went wrong starting the studio. The details above' -ForegroundColor Yellow
    Write-Host '  (file + line) pinpoint the cause.' -ForegroundColor Yellow
    Write-Host ''
    Write-Host '  Press Enter to close.' -ForegroundColor Gray
    [void](Read-Host)
}
