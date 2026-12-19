[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'

# Compile native Windows picker/foreground helpers without opening a modal dialog.
. (Join-Path $PSScriptRoot '..\data\src\ModernDialogs.ps1')
if (-not (Test-ModernFileDialogAvailable)) {
    throw 'Modern Windows file/folder picker type did not compile.'
}
$nativeWindowTools = 'GIS.NativeWindowTools' -as [type]
if (-not $nativeWindowTools) { throw 'Native window helper did not compile.' }
foreach ($methodName in @('GetForegroundWindowHandle','ShowMaximizedAndForeground','WatchAndMaximizeDialog')) {
    if (-not $nativeWindowTools.GetMethod($methodName)) { throw "Native window helper is missing method $methodName." }
}
[void][GIS.NativeWindowTools]::GetForegroundWindowHandle()

# Browser UI: languages, fresh-install English default and mixed scan/apply wiring.
$webAppPath = Join-Path $PSScriptRoot '..\data\src\WebApp.ps1'
$webAppText = Get-Content -LiteralPath $webAppPath -Raw
foreach ($languageCode in @('en','tr','ar')) {
    if ($webAppText -notmatch ('data-lang="' + $languageCode + '"')) {
        throw "Language selector is missing its $languageCode flag button."
    }
}
if ($webAppText -notmatch "var currentLang = 'en';" -or
    $webAppText -notmatch "localStorage\.getItem\('gis-lang-v3'\)" -or
    $webAppText -match "localStorage\.getItem\('gis-lang'\)") {
    throw 'Fresh installs must default to English and use the current language preference key.'
}
foreach ($token in @('function setLang(lang)','function applyScreenLanguage(screen)','lang-flag','scanIconSearchOnly','res.item.iconSearchOnly','it.iconSearchOnly')) {
    if ($webAppText -notmatch [regex]::Escape($token)) { throw "Browser UI is missing required wiring: $token" }
}

$webServerPath = Join-Path $PSScriptRoot '..\data\src\WebServer.ps1'
$webServerText = Get-Content -LiteralPath $webServerPath -Raw

# Ten workflow regression categories: saved picks, manual editing, path-based
# new-file discovery and reliable shortcut icon persistence.
foreach ($token in @(
    'state.useMemory = true;',
    'if (it.remembered && it.savedUrl) applyRememberedCover(it);',
    'if (state.autoAll && !state.editReturnToReview)',
    'state.autoAll = false;',
    'function scanGameFilesFolder(folder, onlyNew)',
    'onlyNew: state.onlyNew',
    'function Get-GameLibraryInventoryPaths',
    'function Get-NewInventoryPaths',
    'Save-KnownShortcutFiles',
    'Get-ScanInventoryKey'
)) {
    if (-not $webAppText.Contains($token) -and -not $webServerText.Contains($token)) {
        throw "Scan workflow regression guard is missing: $token"
    }
}
if ($webServerText -notmatch 'Get-GameLibraryInventoryPaths -Folder \$Session.ScanInventoryFolder -Mode \$Session.ScanInventoryMode' -or
    $webServerText -notmatch 'Save-KnownShortcutFiles -Root \$Session.Root') {
    throw 'Completed scan inventory must be persisted after apply, not at scan start.'
}
if ($webServerText -notmatch 'OnlyNewPaths\.ContainsKey' -or
    $webServerText -notmatch 'shortcutsToInclude' -or
    $webServerText -notmatch '\$candidateFiles = @\(\$candidateFiles') {
    throw 'Only-new filtering must cover .lnk, .url, EXE, script and ROM targets.'
}
$shortcutToolsText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\ShortcutTools.ps1') -Raw
$nativeShellLinksText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\NativeShellLinks.ps1') -Raw
$elevatedWorkerText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\ShortcutElevatedWorker.ps1') -Raw
$mainRuntimeText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\Main.ps1') -Raw
$iconBackupText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\IconBackup.ps1') -Raw
$shortcutFormatsText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\ShortcutFormats.ps1') -Raw
$selfUpdateText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\SelfUpdate.ps1') -Raw
$selfUpdateInstallerText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\GisUpdateInstaller.ps1') -Raw
foreach ($token in @('function Get-InternetShortcutInfo','function Set-InternetShortcutIconFile','function Get-ShortcutLauncherType','function Get-GisFailureDiagnostic','function Save-GisFailureDiagnostics','function Invoke-ElevatedShortcutFileOperations','IconFile','IconIndex=0','-Verb RunAs')) {
    if (-not $shortcutFormatsText.Contains($token)) { throw "Native Internet Shortcut/diagnostic support is missing: $token" }
}
foreach ($token in @('function Get-GisLatestReleaseInfo','releases/latest','assetDigest','Get-FileHash','Test-GisUpgradeArchive','Start-GisSelfUpdate','function Resolve-GisInstallationRoot','function Merge-GisLegacyUserData','function Get-GisVersionFromMainFile','-LegacyDataRoot')) {
    if (-not $selfUpdateText.Contains($token)) { throw "GitHub self-update verification is missing: $token" }
}
foreach ($token in @('LegacyDataRoot','Merge-GisLegacyUserData','$canonicalDataRoot ''Logs''','SelfUpdate.log','UpdateBackups','function Get-GisProcessForMain','SHA256','function Get-GisFileVersionFromMain','function Start-GisUpdatedApplication','function Restore-GisOperations','Launch verification')) {
    if (-not $selfUpdateInstallerText.Contains($token)) { throw "Legacy data migration/install-root support is missing: $token" }
}
if ($shortcutFormatsText -match 'return\s*,\s*\$results' -or
    $shortcutToolsText -match 'return\s*,\s*@\(\$mapped\.ToArray\(\)\)') {
    throw 'Elevated shortcut results must be returned as flat per-file objects, not nested arrays.'
}
foreach ($token in @('UpdateBackups','rollback',"Start-Process -FilePath $commandProcessor")) {
    if (-not $selfUpdateInstallerText.Contains($token)) { throw "Transactional self-update installer is missing: $token" }
}
foreach ($token in @('function showFailureDiagnostics','function checkForUpdates','function installLatestUpdate','id="failureModal"','id="updateModal"','id="updateHomeBtn"')) {
    if (-not $webAppText.Contains($token)) { throw "Failure diagnostics/self-update UI is missing: $token" }
}
foreach ($token in @("'/api/open-logs'","'/api/update-check'","'/api/update-install'",'Save-GisFailureDiagnostics','failureLogPath','Get-InternetShortcuts')) {
    if (-not $webServerText.Contains($token)) { throw "Failure log/self-update server endpoint is missing: $token" }
}
foreach ($token in @('$elevatedRestoreQueue = New-Object System.Collections.Generic.List[object]','Invoke-ElevatedShortcutIconUpdates -Updates $restoreUpdates','Test-ShortcutAccessDeniedException -Exception $_.Exception')) {
    if (-not $iconBackupText.Contains($token)) { throw "Protected shortcut Undo/Restore elevation is missing: $token" }
}
foreach ($token in @('for ($attempt = 1; $attempt -le $MaxAttempts; $attempt++)','Set-NativeShellLinkIcon','Get-NativeShellLinkInfo','New-NativeShellLink','function Test-ShortcutAccessDeniedException','function Invoke-ElevatedShortcutIconUpdates','ACCESS_DENIED:')) {
    if (-not $shortcutToolsText.Contains($token)) { throw "Unicode-safe shortcut icon writing is missing: $token" }
}
foreach ($token in @('IShellLinkW','IPersistFileW','000214F9-0000-0000-C000-000000000046','SetIconLocation','persist.Load','persist.Save','StringBuilder','LPWStr')) {
    if (-not $nativeShellLinksText.Contains($token)) { throw "Native Unicode Shell Link support is missing: $token" }
}
foreach ($token in @('UpdateLink','CreateLink','RestoreLink','UrlIcon','Get-NativeShellLinkInfo','Set-NativeShellLinkIcon','Error=$errorText')) {
    if (-not $elevatedWorkerText.Contains($token)) { throw "Unicode elevated shortcut worker is missing: $token" }
}
foreach ($token in @('function ConvertFrom-GisElevatedShortcutResultJson','return $results')) {
    if (-not $shortcutFormatsText.Contains($token)) { throw "Flat elevated result parsing is missing: $token" }
}
foreach ($token in @('Merge-GisLegacyUserData','Nested-v6.57-Data-Migration.json','legacyNestedDataRoot')) {
    if (-not $mainRuntimeText.Contains($token)) { throw "Startup recovery for the nested v6.57 data folder is missing: $token" }
}
if ($mainRuntimeText.IndexOf("NativeShellLinks.ps1") -lt 0 -or
    $mainRuntimeText.IndexOf("NativeShellLinks.ps1") -gt $mainRuntimeText.IndexOf("ShortcutTools.ps1")) {
    throw 'NativeShellLinks.ps1 must load before ShortcutTools.ps1.'
}

# Regression: PowerShell 7.7 may throw "Argument types do not match" when
# a Generic.List[object] is wrapped directly with @() inside a hashtable.
# Production code must materialize the list with ToArray() before JSON encoding.
if ($webServerText -notmatch '\$fallbackCoverArray\s*=\s*\$fallbackCovers\.ToArray\(\)' -or
    $webServerText -match 'covers\s*=\s*@\(\$fallbackCovers\)') {
    throw 'Embedded application-icon fallback must convert Generic.List with ToArray() before building JSON.'
}
$fallbackCoverProbe = New-Object 'System.Collections.Generic.List[object]'
$fallbackCoverProbe.Add([PSCustomObject]@{ url = '/cache/regression.png'; thumb = '/cache/regression.png'; score = 100 })
$fallbackCoverArray = $fallbackCoverProbe.ToArray()
$fallbackSection = @(@{ gameId = 0; gameName = 'Embedded icon regression'; year = 0; covers = $fallbackCoverArray })
$fallbackJson = ConvertTo-Json -InputObject $fallbackSection -Depth 8 -Compress
$fallbackRoundTrip = ConvertFrom-Json -InputObject $fallbackJson
if ($fallbackRoundTrip.Count -ne 1 -or
    $fallbackRoundTrip[0].covers.Count -ne 1 -or
    $fallbackRoundTrip[0].covers[0].url -ne '/cache/regression.png') {
    throw 'Embedded application-icon fallback array did not survive JSON serialization.'
}
if ($webServerText -notmatch 'ShowMaximizedAndForeground\(\$hwnd\)' -or
    $webServerText -notmatch '\$attempt -lt 30') {
    throw 'Post-apply Explorer must be maximized and focused.'
}
foreach ($token in @('ProgramIconNames','IsProgramIcon','Get-EmulatorLauncherFamily','ryujinx|ryubing')) {
    if ($webServerText -notmatch [regex]::Escape($token)) { throw "Game Library emulator-app routing is missing: $token" }
}
if (-not $webServerText.Contains("$path -eq '/api/search-games'") -or
    -not $webServerText.Contains('Get-SgdbGameCandidates -ApiKey')) {
    throw 'Manual SteamGridDB game search endpoint is missing.'
}
foreach ($token in @('function searchGameCandidates()','function useCustomGameTitle()','customGameReturnToMatches','customGameName','review-change-game','manualGameI18n')) {
    if (-not $webAppText.Contains($token)) { throw "Manual game selection UI is missing: $token" }
}
if (-not $webAppText.Contains('onclick="toggleLang()"') -or
    -not $webAppText.Contains('.lang-option:not(.active) { display:none !important; }')) {
    throw 'Language selection must use one visible flag button that cycles languages.'
}
$homeSectionMatch = [regex]::Match($webAppText,'(?s)<!-- HOME -->(.*?)<!-- HISTORY -->')
if (-not $homeSectionMatch.Success) { throw 'The Home screen markup could not be isolated for regression checks.' }
$homeSection = $homeSectionMatch.Groups[1].Value
$showHomeMatch = [regex]::Match($webAppText,'(?s)function showHome\(\)\s*\{(.*?)\n\}')
if (-not $showHomeMatch.Success) { throw 'The Home startup function could not be isolated for regression checks.' }
$showHomeBody = $showHomeMatch.Groups[1].Value
if (-not $showHomeBody.Contains('$(''moreToolsMenu'')') -or $showHomeBody -match '\bel\s*\(') {
    throw 'showHome must use the global DOM helper ($), not applyLang()''s local el() helper.'
}
$checkKeyMatch = [regex]::Match($webAppText,'(?s)function checkKey\(\)\s*\{(.*?)\n\}\s*\nfunction openUrl')
if (-not $checkKeyMatch.Success -or
    -not $checkKeyMatch.Groups[1].Value.Contains('Home initialization failed after the API key was validated:') -or
    -not $checkKeyMatch.Groups[1].Value.Contains('}, function(){')) {
    throw 'API-key startup must distinguish local-server request failures from Home initialization errors.'
}
$primaryGridMatch = [regex]::Match($homeSection,'(?s)<div class="home-grid" id="homePrimaryGrid">(.*?)</div>\s*<details id="moreToolsMenu"')
if (-not $primaryGridMatch.Success) { throw 'The two-card primary Home grid is missing.' }
$primaryHomeIds = @([regex]::Matches($primaryGridMatch.Groups[1].Value,'data-home="(\d+)"') | ForEach-Object { $_.Groups[1].Value })
if ($primaryHomeIds.Count -ne 2 -or ($primaryHomeIds -join ',') -ne '0,3') {
    throw "Home must show only Game Library Folder and Specific Shortcuts as primary actions. Found: $($primaryHomeIds -join ',')."
}
$moreToolsMatch = [regex]::Match($homeSection,'(?s)<details id="moreToolsMenu" class="more-tools-menu">(.*?)</details>')
if (-not $moreToolsMatch.Success) { throw 'The expandable More tools menu is missing or not closed by default.' }
$headerMatch = [regex]::Match($webAppText,'(?s)<header>(.*?)</header>')
if (-not $headerMatch.Success) { throw 'The application top panel is missing.' }
$headerSection = $headerMatch.Groups[1].Value
if ($headerSection -notmatch 'class="iconbtn update-check-btn"[^>]*id="updateHomeBtn"[^>]*onclick="checkForUpdates\(\)"' -or
    -not $headerSection.Contains('class="update-check-icon"') -or
    -not $headerSection.Contains('id="updateAvailableBadge"')) {
    throw 'Check for updates must be visible in the application header with a refresh icon and update indicator.'
}
if ($moreToolsMatch.Groups[1].Value.Contains('id="updateHomeBtn"')) {
    throw 'Check for updates must not be hidden inside the More tools menu.'
}
foreach ($token in @('var gisUpdateCheckInProgress = false;','if(gisUpdateCheckInProgress)','function setUpdateAvailableIndicator','aria-busy','update-check-btn:disabled')) {
    if (-not $webAppText.Contains($token)) { throw "Update-check reliability guard is missing: $token" }
}
$moreToolIds = @([regex]::Matches($moreToolsMatch.Groups[1].Value,'data-home="(\d+)"') | ForEach-Object { $_.Groups[1].Value })
if ($moreToolIds.Count -ne 6 -or ($moreToolIds -join ',') -ne '1,2,4,5,6,7') {
    throw "All six secondary workflows must remain inside More tools. Found: $($moreToolIds -join ',')."
}
foreach ($token in @('id="moreToolsLabel"','id="moreToolsDescription"','id="homeUtilitiesTitle"',"querySelectorAll('#homePrimaryGrid .home-btn')",'moreToolsMenu.contains(e.target)','grid-template-columns:repeat(2,minmax(0,1fr))','grid-template-columns:repeat(3,minmax(0,1fr))')) {
    if (-not $webAppText.Contains($token)) { throw "Focused Home screen is missing required UI behavior: $token" }
}
foreach ($token in @('moreToolsLabel:','moreToolsDescription:','homeUtilitiesTitle:')) {
    if ([regex]::Matches($webAppText,[regex]::Escape($token)).Count -lt 3) {
        throw "More tools must be translated into EN / TR / AR: $token"
    }
}
if (-not $webAppText.Contains('@media (max-width:780px)') -or
    -not $webAppText.Contains('@media (max-width:520px)') -or
    -not $webAppText.Contains('grid-template-columns:1fr')) {
    throw 'Focused Home screen must remain responsive on tablet and mobile widths.'
}
if (-not $webAppText.Contains("api('/api/custom-cover', { name: it.name, dataUrl: pngDataUrl })") -or
    -not $webAppText.Contains('gameName: chosenArtworkName + customSuffix')) {
    throw 'Custom game titles must not replace the original Shortcut name.'
}

if ($webServerText.Contains('Get-OnlineProgramIconCandidates') -or
    $webServerText.Contains("'/api/search-images'")) {
    throw 'Automatic Google/Yandex image fetching must stay removed.'
}
if ($webAppText.Contains('/api/search-images') -or $webAppText.Contains('onlineAutoTop5Btn')) {
    throw 'The retired online Top 5 fetch workflow is still referenced by the browser UI.'
}
if ($webServerText.Contains("'/api/search-images'")) {
    throw 'The retired manual Top 5 image-fetch endpoint must not be exposed.'
}
foreach ($token in @('id="googleImagesBtn"','id="yandexImagesBtn"','function openGoogleSearch()','function openYandexSearch()','function prepareCustomDropTarget','drop-ready','id="customDropZone"','#customCropEditor.visible { display:block; }','img.onload=function(){','#customCropEditor { display:none;','function onCustomCropPointerDown','function zoomCustomCrop','customSourceCanvas','customCropState.crop')) {
    if (-not $webAppText.Contains($token)) { throw "Google/Yandex search and drag-drop workflow is missing: $token" }
}
foreach ($token in @('onlineAutoTop5Btn','googleImageResultsGrid','yandexImageResultsGrid','function searchOnlineImageCandidates','Fetch Top 5 from each','function fetchAndApplyOnlineCandidate')) {
    if ($webAppText.Contains($token)) { throw "Retired manual Top 5 UI is still present: $token" }
}
$iconToolsText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\IconTools.ps1') -Raw
foreach ($token in @('function New-StyledBitmap','function ConvertTo-Ico','New-RoundedRectPath','CornerRadiusPercent','BorderWidthPercent','ShadowEnabled')) {
    if (-not $iconToolsText.Contains($token)) { throw "Shared ICO shape/style pipeline is missing: $token" }
}
$modernDialogText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\ModernDialogs.ps1') -Raw
if ($modernDialogText -notmatch 'WatchAndMaximizeDialog\(dialogTitle, activeOwner\)' -or
    $modernDialogText -notmatch 'dialog\.Show\(activeOwner\)') {
    throw 'Native pickers must use the active owner and foreground/maximize watcher.'
}

# Retired-feature and Review-grid regression guards.
$mainText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\Main.ps1') -Raw
$iconToolsText = Get-Content -LiteralPath (Join-Path $PSScriptRoot '..\data\src\IconTools.ps1') -Raw
foreach ($retiredPath in @(
    (Join-Path $PSScriptRoot '..\data\src\FlagBadges.ps1'),
    (Join-Path $PSScriptRoot '..\data\src\FlagManager.ps1')
)) {
    if (Test-Path -LiteralPath $retiredPath) { throw "Retired feature module remains in runtime: $retiredPath" }
}
foreach ($source in @($mainText,$iconToolsText,$webServerText,$webAppText)) {
    foreach ($retiredToken in @('FlagBadge','FlagManager','flagBadge','flagManager','/api/flag-scan','/api/flag-apply','flag-badges.json')) {
        if ($source.Contains($retiredToken)) { throw "Retired flag integration remains in active code: $retiredToken" }
    }
}
foreach ($token in @('#reviewGrid .review-cover-frame','#reviewGrid .review-tile-meta','#reviewGrid .review-change-game','function goReview()')) {
    if (-not $webAppText.Contains($token)) { throw "Aligned Review grid regression guard is missing: $token" }
}
$applyLangMatch = [regex]::Match($webAppText,'(?s)function applyLang\(\)\s*\{(.*?)\n\}\s*\nfunction applyScreenLanguage')
if (-not $applyLangMatch.Success -or
    $applyLangMatch.Groups[1].Value.IndexOf('var many = function(selector, values)',[StringComparison]::Ordinal) -lt 0 -or
    $applyLangMatch.Groups[1].Value.IndexOf("many('#backupRetention option'",[StringComparison]::Ordinal) -lt 0) {
    throw 'applyLang must define many() in its own scope before using it.'
}
if ($webAppText -notmatch 'data-lang="en"' -or $webAppText -notmatch 'data-lang="tr"' -or
    $webAppText -notmatch 'data-lang="ar"' -or -not $webAppText.Contains('lang-flag')) {
    throw 'The EN/TR/AR language selector SVG flags must remain available.'
}
. $webAppPath
$generatedHtml = Get-WebAppHtml
$generatedScripts = [regex]::Matches($generatedHtml,'(?is)<script\b[^>]*>(.*?)</script>')
if ($generatedScripts.Count -ne 1 -or $generatedScripts[0].Groups[1].Value -match 'PLACEHOLDER_JS') {
    throw 'Get-WebAppHtml did not return one complete browser script.'
}

function Write-Log {
    param([string]$Message,[string]$Level='INFO',[bool]$Show=$false)
}
function Get-SafeFileName {
    param([Parameter(Mandatory)][string]$Name)
    $safe = [System.IO.Path]::GetFileNameWithoutExtension($Name)
    $safe = $safe -replace '[<>:"/\\|?*\x00-\x1F]', '_'
    return $safe.Trim().TrimEnd('.')
}

. (Join-Path $PSScriptRoot '..\data\src\Settings.ps1')
. (Join-Path $PSScriptRoot '..\data\src\NativeShellLinks.ps1')
. (Join-Path $PSScriptRoot '..\data\src\WebServer.ps1')
. (Join-Path $PSScriptRoot '..\data\src\ShortcutTools.ps1')
. (Join-Path $PSScriptRoot '..\data\src\ShortcutFormats.ps1')
. (Join-Path $PSScriptRoot '..\data\src\IconTools.ps1')
. (Join-Path $PSScriptRoot '..\data\src\IconBackup.ps1')
. (Join-Path $PSScriptRoot '..\data\src\SelfUpdate.ps1')

$testRoot = Join-Path ([System.IO.Path]::GetTempPath()) ('GIS-Shortcut-Compatibility-' + [guid]::NewGuid().ToString('N'))
New-Item -ItemType Directory -Path $testRoot -Force | Out-Null
$shell = $null

try {
    # Path inventory detects same-name items from their distinct full paths.
    $inventoryFolder = Join-Path $testRoot 'inventory'
    New-Item -ItemType Directory -Path $inventoryFolder -Force | Out-Null
    $inventoryUrl = Join-Path $inventoryFolder 'Steam Game.url'
    $inventoryWebsite = Join-Path $inventoryFolder 'Epic Game.website'
    $inventoryClickOnce = Join-Path $inventoryFolder 'ClickOnce Game.appref-ms'
    [System.IO.File]::WriteAllText($inventoryUrl,("[InternetShortcut]" + [Environment]::NewLine + "URL=steam://rungameid/98765"))
    [System.IO.File]::WriteAllText($inventoryWebsite,("[InternetShortcut]" + [Environment]::NewLine + "URL=com.epicgames.launcher://apps/test?action=launch"))
    [System.IO.File]::WriteAllText($inventoryClickOnce,'ClickOnce test placeholder')
    $gameInventoryPaths = @(Get-GameLibraryInventoryPaths -Folder $inventoryFolder -Mode game_files)
    foreach ($expectedPath in @($inventoryUrl,$inventoryWebsite,$inventoryClickOnce)) {
        if (-not ($gameInventoryPaths | Where-Object { [string]::Equals([string]$_,[string]$expectedPath,[System.StringComparison]::OrdinalIgnoreCase) })) {
            throw "Game Library inventory did not include the shortcut format: $expectedPath"
        }
    }
    $inventoryLnk = Join-Path $inventoryFolder 'Existing Game.lnk'
    $inventoryExe = Join-Path $inventoryFolder 'New Game.exe'
    $inventoryRom = Join-Path $inventoryFolder 'New Game.nsp'
    $inventoryTxt = Join-Path $inventoryFolder 'readme.txt'
    foreach ($filePath in @($inventoryLnk,$inventoryExe,$inventoryRom,$inventoryTxt)) {
        [System.IO.File]::WriteAllText($filePath, 'inventory test')
    }
    $allInventory = @(Get-GameLibraryInventoryPaths -Folder $inventoryFolder -Mode 'game_files')
    $shortcutInventory = @(Get-GameLibraryInventoryPaths -Folder $inventoryFolder -Mode 'shortcuts')
    if ($allInventory.Count -ne 6 -or $shortcutInventory.Count -ne 3) {
        throw "Game Library inventory mismatch. game_files=$($allInventory.Count), shortcuts=$($shortcutInventory.Count)."
    }
    $knownLaunchPaths = @($inventoryLnk,$inventoryUrl,$inventoryWebsite,$inventoryClickOnce)
    $newInventory = @(Get-NewInventoryPaths -CurrentPaths $allInventory -KnownPaths $knownLaunchPaths)
    if ($newInventory.Count -ne 2 -or $newInventory -notcontains $inventoryExe -or $newInventory -notcontains $inventoryRom) {
        throw 'Only-new path comparison did not return the newly added EXE and ROM.'
    }

    # Persist and reload path inventory while preserving old knownGames.json.
    $inventoryKey = Get-ScanInventoryKey -Folder $inventoryFolder -Mode 'game_files'
    $knownFileMap = @{}
    $knownFileMap[$inventoryKey] = $allInventory
    Save-KnownShortcutFiles -Root $testRoot -Map $knownFileMap
    $knownFileReload = Get-KnownShortcutFiles -Root $testRoot
    if (-not $knownFileReload.ContainsKey($inventoryKey) -or @($knownFileReload[$inventoryKey]).Count -ne 6) {
        throw 'knownShortcutFiles.json did not persist the Game Library inventory.'
    }
    $legacyKnown = @{}
    $legacyKnown[$inventoryFolder.ToLowerInvariant()] = @('Existing Game')
    Save-KnownGames -Root $testRoot -Map $legacyKnown
    $legacyReload = Get-KnownGames -Root $testRoot
    if (-not $legacyReload.ContainsKey($inventoryFolder.ToLowerInvariant()) -or
        @($legacyReload[$inventoryFolder.ToLowerInvariant()]).Count -ne 1) {
        throw 'Legacy knownGames.json compatibility was lost.'
    }

    $shell = Get-WshShell

    # Real Windows .lnk regression: plain launcher shortcuts are app icons.
    # Cemu/Eden/Ryubing ROM shortcuts with arguments remain game links.
    $emulatorCases = @(
        @{ Name = 'Cemu'; Family = 'cemu' },
        @{ Name = 'Eden'; Family = 'eden' },
        @{ Name = 'Ryubing'; Family = 'ryujinx' }
    )
    foreach ($case in $emulatorCases) {
        $fakeExe = Join-Path $testRoot ($case.Name + '.exe')
        $fakeLink = Join-Path $testRoot ($case.Name + '.lnk')
        [System.IO.File]::WriteAllText($fakeExe,'test emulator executable placeholder')
        $launcher = $shell.CreateShortcut($fakeLink)
        $launcher.TargetPath = $fakeExe
        $launcher.Arguments = ''
        $launcher.Save()
        $readBack = $shell.CreateShortcut($fakeLink)
        $family = Get-EmulatorLauncherFamily -TargetPath ([string]$readBack.TargetPath) -Arguments ([string]$readBack.Arguments)
        if ($family -ne $case.Family) {
            throw "$($case.Name) launcher was classified as '$family' instead of '$($case.Family)'."
        }
        $romFamily = Get-EmulatorLauncherFamily -TargetPath ([string]$readBack.TargetPath) -Arguments '"test-game.nsp"'
        if (-not [string]::IsNullOrWhiteSpace($romFamily)) {
            throw "$($case.Name) ROM launch shortcut was incorrectly classified as an application icon."
        }
    }

    # Verify the same icon write path used by the app preserves the shortcut's
    # original launch target and command-line arguments.
    $emulatorPath = Join-Path $testRoot 'Test Emulator.exe'
    $urlPath = Join-Path $testRoot 'Test Steam Game.url'
    $icoPath = Join-Path $testRoot 'Test Game.ico'
    [System.IO.File]::WriteAllText($emulatorPath,'test executable placeholder')
    [System.IO.File]::WriteAllText($urlPath,("[InternetShortcut]" + [Environment]::NewLine + "URL=steam://rungameid/123456"))

    [byte[]]$icoBytes = @(0,0,1,0,1,0,1,1,0,0,1,0,1,0,22,0,0,0,2,0,0,0)
    [System.IO.File]::WriteAllBytes($icoPath,$icoBytes)
    $icoPath2 = Join-Path $testRoot 'Test Game Second.ico'
    [System.IO.File]::WriteAllBytes($icoPath2,$icoBytes)
    if (-not (Test-ValidIcoFile -Path $icoPath) -or -not (Test-ValidIcoFile -Path $icoPath2)) {
        throw 'ICO validator rejected one of the structurally valid test icons.'
    }

    # Result JSON must remain a flat list after conversion. This catches the
    # unary-comma return bug that hid every elevated GOG .lnk result.
    $resultFixture = @(
        [PSCustomObject]@{ Path='C:\Games\Control Ultimate Edition.lnk'; Action='UpdateLink'; Success=$true; Error='' },
        [PSCustomObject]@{ Path='C:\Games\Thronebreaker The Witcher Tales.lnk'; Action='UpdateLink'; Success=$false; Error='ACCESS_DENIED: test failure' }
    )
    $resultFixtureJson = ConvertTo-Json -InputObject $resultFixture -Depth 4 -Compress
    $flatResults = @(ConvertFrom-GisElevatedShortcutResultJson -Json $resultFixtureJson)
    if ($flatResults.Count -ne 2 -or
        [string]$flatResults[0].Path -ne 'C:\Games\Control Ultimate Edition.lnk' -or
        -not [bool]$flatResults[0].Success -or
        [string]$flatResults[1].Error -ne 'ACCESS_DENIED: test failure') {
        throw "Elevated JSON results were nested or lost during parsing: $(ConvertTo-Json -InputObject $flatResults -Depth 4 -Compress)"
    }

    # Exercise the exact Undo/elevated-result mapping layer without invoking
    # UAC. The production wrapper must return one mapped object, not an array
    # hidden inside a second array.
    $mappingShortcut = Join-Path $testRoot 'Mapped GOG Shortcut.lnk'
    $null = New-NativeShellLink -ShortcutPath $mappingShortcut -Target $emulatorPath -Arguments '--gog-test' -WorkingDirectory $testRoot -IconPath $icoPath
    $script:GisMockElevatedResults = @(
        [PSCustomObject]@{ Path=$mappingShortcut; Action='UpdateLink'; Success=$true; Error='' }
    )
    $originalElevatedInvoker = (Get-Item Function:\Invoke-ElevatedShortcutFileOperations).ScriptBlock
    try {
        Set-Item -Path Function:\Invoke-ElevatedShortcutFileOperations -Value {
            param([object[]]$Operations)
            return $script:GisMockElevatedResults
        }
        $mappedResults = @(Invoke-ElevatedShortcutIconUpdates -Updates @(
            [PSCustomObject]@{ ShortcutPath=$mappingShortcut; IcoPath=$icoPath2 }
        ))
        if ($mappedResults.Count -ne 1 -or
            [string]$mappedResults[0].ShortcutPath -ine $mappingShortcut -or
            -not [bool]$mappedResults[0].Success) {
            throw "Elevated icon update mapping returned an unexpected shape: $(ConvertTo-Json -InputObject $mappedResults -Depth 4 -Compress)"
        }
    } finally {
        Set-Item -Path Function:\Invoke-ElevatedShortcutFileOperations -Value $originalElevatedInvoker
        Remove-Variable -Name GisMockElevatedResults -Scope Script -ErrorAction SilentlyContinue
    }

    # Root-layout regression: v6.57 wrote a second app/data folder. The next
    # updater must target the outer install and merge user data without
    # overwriting existing icons, backups or newer settings.
    $layoutBase = Join-Path $testRoot 'self-update-layout'
    $outerInstall = Join-Path $layoutBase 'Game-Icons-Studio'
    $outerData = Join-Path $outerInstall 'data'
    $nestedInstall = $outerData
    $legacyData = Join-Path $nestedInstall 'data'
    New-Item -ItemType Directory -Path (Join-Path $outerData 'src') -Force | Out-Null
    New-Item -ItemType Directory -Path (Join-Path $legacyData 'src') -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $outerInstall 'Game Icons Studio.bat'),'outer launcher')
    [System.IO.File]::WriteAllText((Join-Path $nestedInstall 'Game Icons Studio.bat'),'nested launcher')
    [System.IO.File]::WriteAllText((Join-Path $outerData 'src\Main.ps1'),'outer runtime')
    [System.IO.File]::WriteAllText((Join-Path $legacyData 'src\Main.ps1'),'nested runtime')
    $resolvedInstall = Resolve-GisInstallationRoot -DataRoot $legacyData
    if ([string]$resolvedInstall -ine [System.IO.Path]::GetFullPath($outerInstall)) {
        throw "The updater did not select the outer application root: $resolvedInstall"
    }
    $normalInstall = Resolve-GisInstallationRoot -DataRoot $outerData
    if ([string]$normalInstall -ine [System.IO.Path]::GetFullPath($outerInstall)) {
        throw "The updater changed the root of a normal installation: $normalInstall"
    }

    $outerIcons = Join-Path $outerData 'Icons'
    $legacyIcons = Join-Path $legacyData 'Icons'
    $outerCache = Join-Path $outerData 'Cache'
    $legacyCache = Join-Path $legacyData 'Cache'
    $outerBackups = Join-Path $outerData 'Backups'
    $legacyBackups = Join-Path $legacyData 'Backups'
    foreach ($directory in @($outerIcons,$legacyIcons,$outerCache,$legacyCache,$outerBackups,$legacyBackups)) {
        New-Item -ItemType Directory -Path $directory -Force | Out-Null
    }
    [System.IO.File]::WriteAllBytes((Join-Path $outerIcons 'existing.ico'),$icoBytes)
    [System.IO.File]::WriteAllBytes((Join-Path $legacyIcons 'legacy.ico'),$icoBytes)
    [System.IO.File]::WriteAllText((Join-Path $outerCache 'existing-cover.txt'),'keep existing cache')
    [System.IO.File]::WriteAllText((Join-Path $legacyCache 'legacy-cover.txt'),'copy legacy cache')
    New-Item -ItemType Directory -Path (Join-Path $legacyBackups 'restore-point-legacy') -Force | Out-Null
    [System.IO.File]::WriteAllText((Join-Path $legacyBackups 'restore-point-legacy\manifest.json'),'legacy backup')
    $outerSettings = Join-Path $outerData 'settings.json'
    $legacySettings = Join-Path $legacyData 'settings.json'
    [System.IO.File]::WriteAllText($outerSettings,'{"Theme":"Old"}')
    [System.IO.File]::WriteAllText($legacySettings,'{"Theme":"Latest nested"}')
    [System.IO.File]::SetLastWriteTimeUtc($outerSettings,[datetime]::new(2025,1,1,0,0,0,[DateTimeKind]::Utc))
    [System.IO.File]::SetLastWriteTimeUtc($legacySettings,[datetime]::new(2026,1,1,0,0,0,[DateTimeKind]::Utc))
    $merge = Merge-GisLegacyUserData -LegacyDataRoot $legacyData -DestinationDataRoot $outerData
    if ($merge.Skipped -or $merge.CopiedFiles -lt 3 -or $merge.UpdatedSettings -ne 1 -or
        -not (Test-Path -LiteralPath (Join-Path $outerIcons 'legacy.ico')) -or
        -not (Test-Path -LiteralPath (Join-Path $outerIcons 'existing.ico')) -or
        -not (Test-Path -LiteralPath (Join-Path $outerCache 'legacy-cover.txt')) -or
        -not (Test-Path -LiteralPath (Join-Path $outerBackups 'restore-point-legacy\manifest.json')) -or
        (Get-Content -LiteralPath $outerSettings -Raw) -ne '{"Theme":"Latest nested"}') {
        throw "Nested data migration did not preserve/merge user files correctly: $(ConvertTo-Json -InputObject $merge -Depth 4 -Compress)"
    }
    $migrationBackup = @(Get-ChildItem -LiteralPath (Join-Path $outerData 'UpdateBackups') -Filter 'settings.json' -Recurse -File -ErrorAction SilentlyContinue)
    if ($migrationBackup.Count -ne 1 -or (Get-Content -LiteralPath $migrationBackup[0].FullName -Raw) -ne '{"Theme":"Old"}') {
        throw 'The previous canonical settings.json was not backed up before migration.'
    }
    if (-not (Test-Path -LiteralPath $legacySettings -PathType Leaf)) {
        throw 'The migration deleted the source settings instead of preserving the legacy data.'
    }

    # Regression for Windows Script Host ANSI path corruption: both the
    # shortcut directory and filename contain non-ASCII Turkish/Greek text.
    $unicodeFolder = Join-Path $testRoot 'Şehir Δ'
    New-Item -ItemType Directory -Path $unicodeFolder -Force | Out-Null
    $unicodeTarget = Join-Path $unicodeFolder 'METAL GEAR SOLID Δ SNAKE EATER.exe'
    $unicodeShortcut = Join-Path $unicodeFolder 'METAL GEAR SOLID Δ SNAKE EATER.lnk'
    [System.IO.File]::WriteAllText($unicodeTarget,'unicode test target')
    $unicodeArguments = '--profile "Kuzey Δ" --save "Şehir"'
    $unicodeInfo = New-NativeShellLink -ShortcutPath $unicodeShortcut -Target $unicodeTarget -Arguments $unicodeArguments -WorkingDirectory $unicodeFolder -IconPath $icoPath -Description 'Unicode Δ shortcut'
    $unicodeRead = Get-NativeShellLinkInfo -Path $unicodeShortcut
    if ([string]$unicodeRead.Target -cne $unicodeTarget -or
        [string]$unicodeRead.Arguments -cne $unicodeArguments -or
        [string]$unicodeRead.WorkingDirectory -cne $unicodeFolder -or
        [string]$unicodeRead.Description -cne 'Unicode Δ shortcut') {
        throw 'IShellLinkW did not round-trip a shortcut with Unicode path, target and arguments.'
    }
    $null = Set-ShortcutIcon -ShortcutPath $unicodeShortcut -IcoPath $icoPath2
    $unicodeAfter = Get-NativeShellLinkInfo -Path $unicodeShortcut
    if ([string]$unicodeAfter.Target -cne $unicodeTarget -or
        [string]$unicodeAfter.Arguments -cne $unicodeArguments -or
        [string]$unicodeAfter.WorkingDirectory -cne $unicodeFolder -or
        [string]$unicodeAfter.IconPath -ine $icoPath2) {
        throw 'Updating a Unicode Shell Link changed its launch command or failed to save the icon.'
    }

    # GOG-style launcher command with a Unicode shortcut filename/path.
    $gogUnicodeShortcut = Join-Path $unicodeFolder 'Control Ultimate Edition.lnk'
    $gogArguments = '/command=runGame /gameId=2049187585 /path="G:\GAMES\Control"'
    $null = New-NativeShellLink -ShortcutPath $gogUnicodeShortcut -Target 'C:\Program Files\GOG Galaxy\GalaxyClient.exe' -Arguments $gogArguments -WorkingDirectory 'C:\Program Files\GOG Galaxy' -IconPath $icoPath
    $null = Set-ShortcutIcon -ShortcutPath $gogUnicodeShortcut -IcoPath $icoPath2
    $gogRead = Get-NativeShellLinkInfo -Path $gogUnicodeShortcut
    if ([string]$gogRead.Arguments -cne $gogArguments -or [string]$gogRead.IconPath -ine $icoPath2) {
        throw 'GOG launcher command-line arguments were not preserved by the Unicode Shell Link writer.'
    }

    # The elevated worker's protocol and per-item reporting are tested without
    # UAC here; actual elevation is reserved for protected destinations.
    $workerPayload = Join-Path $unicodeFolder 'elevated-operations.json'
    $workerResult = Join-Path $unicodeFolder 'elevated-results.json'
    $workerCreatedLink = Join-Path $unicodeFolder 'Elevated Created Δ.lnk'
    $workerOperations = @(
        [PSCustomObject]@{ Action='UpdateLink'; Path=$gogUnicodeShortcut; IcoPath=$icoPath },
        [PSCustomObject]@{ Action='CreateLink'; Path=$workerCreatedLink; IcoPath=$icoPath2; TargetPath=$unicodeTarget; Arguments=$unicodeArguments; WorkingDirectory=$unicodeFolder },
        [PSCustomObject]@{ Action='UpdateLink'; Path=(Join-Path $unicodeFolder 'Missing Δ.lnk'); IcoPath=$icoPath }
    )
    [System.IO.File]::WriteAllText($workerPayload,(ConvertTo-Json -InputObject $workerOperations -Depth 6 -Compress),(New-Object System.Text.UTF8Encoding($false)))
    $workerPath = Join-Path $PSScriptRoot '..\data\src\ShortcutElevatedWorker.ps1'
    $windowsPowerShell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (-not (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf)) { $windowsPowerShell = (Get-Command powershell.exe -ErrorAction Stop).Source }
    $workerArguments = '-NoLogo -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "' + $workerPath + '" -PayloadPath "' + $workerPayload + '" -ResultPath "' + $workerResult + '"'
    $workerProcess = Start-Process -FilePath $windowsPowerShell -ArgumentList $workerArguments -WindowStyle Hidden -Wait -PassThru -ErrorAction Stop
    if (-not (Test-Path -LiteralPath $workerResult -PathType Leaf)) { throw "Unicode elevated worker returned no results (exit $($workerProcess.ExitCode))." }
    $workerResults = @(ConvertFrom-Json -InputObject ([System.IO.File]::ReadAllText($workerResult,[System.Text.Encoding]::UTF8)))
    if ($workerResults.Count -ne 3 -or
        -not [bool]$workerResults[0].Success -or
        -not [bool]$workerResults[1].Success -or
        [bool]$workerResults[2].Success -or
        [string]$workerResults[2].Path -notmatch 'Missing Δ\.lnk' -or
        [string]$workerResults[2].Error -notmatch 'not found|Load|Shell Link') {
        throw "Elevated worker did not return per-item Unicode results and real errors: $(ConvertTo-Json -InputObject $workerResults -Depth 6 -Compress)"
    }
    $workerCreatedInfo = Get-NativeShellLinkInfo -Path $workerCreatedLink
    if ([string]$workerCreatedInfo.Target -cne $unicodeTarget -or [string]$workerCreatedInfo.Arguments -cne $unicodeArguments) {
        throw 'Elevated worker did not create the Unicode Shell Link with the requested launch metadata.'
    }

    $urlFileExists = Test-Path -LiteralPath $urlPath -PathType Leaf
    $urlParsed = Get-InternetShortcutInfo -Path $urlPath
    $urlSchemeAccepted = Test-SupportedLauncherUri -Url ([string]$urlParsed.Url)
    $urlFilesSeen = @(Get-ChildItem -LiteralPath $testRoot -Recurse -File -Force -ErrorAction Stop | Where-Object { $_.Extension -in @('.url','.website') })
    $urlEntries = @(Get-InternetShortcuts -Folder $testRoot | Where-Object { [string]::Equals([string]$_.Path,[string]$urlPath,[System.StringComparison]::OrdinalIgnoreCase) })
    if (-not $urlFileExists -or -not $urlSchemeAccepted -or $urlEntries.Count -ne 1 -or [string]$urlEntries[0].Url -ne 'steam://rungameid/123456') {
        $foundFiles = ($urlFilesSeen | ForEach-Object { $_.FullName + ' [' + $_.Extension + ']' }) -join '; '
        throw "Internet Shortcut discovery failed. FileExists=$urlFileExists; ParsedUrl='$($urlParsed.Url)'; Scheme='$($urlParsed.Scheme)'; SchemeAccepted=$urlSchemeAccepted; FilesSeen=$($urlFilesSeen.Count) [$foundFiles]; Entries=$($urlEntries.Count); Root='$testRoot'."
    }
    $script:GisVersion = '6.62'
    if ((Compare-GisVersions -Left '6.62' -Right '6.61') -le 0 -or
        (Compare-GisVersions -Left '6.62' -Right '6.62') -ne 0) {
        throw 'The self-update version comparison returned an incorrect result.'
    }
    if ((Get-GisCurrentVersion) -ne '6.62') { throw 'The self-updater did not read the current runtime version.' }
    $versionFixture = Join-Path $testRoot 'Main-version-fixture.ps1'
    [System.IO.File]::WriteAllText($versionFixture, '$script:GisVersion = ''6.62''', (New-Object System.Text.UTF8Encoding($false)))
    if ((Get-GisVersionFromMainFile -Path $versionFixture) -ne '6.62') {
        throw 'The self-updater could not read the packaged Main.ps1 version.'
    }
    [System.IO.File]::WriteAllText($versionFixture, '$script:GisVersion = ''6.58''', (New-Object System.Text.UTF8Encoding($false)))
    if ((Get-GisVersionFromMainFile -Path $versionFixture) -ne '6.58') {
        throw 'The self-updater version parser returned an incorrect release version.'
    }

    $diagnosticItem = [PSCustomObject]@{
        Path = (Join-Path $testRoot 'GOG Game.lnk')
        Name = 'GOG Game'
        Target = 'C:\Program Files (x86)\GOG Galaxy\GalaxyClient.exe'
        Arguments = '/command=runGame /gameId=12345 /path="F:\Games\A Game"'
        WorkingDirectory = 'C:\Program Files (x86)\GOG Galaxy'
        InternetUrl = ''
    }
    $diagnosticException = [System.UnauthorizedAccessException]::new('Access is denied.')
    $diagnostic = Get-GisFailureDiagnostic -Item $diagnosticItem -Exception $diagnosticException -Stage 'Apply icon' -IcoPath $icoPath
    if ($diagnostic.LauncherType -notmatch 'GOG Galaxy' -or
        $diagnostic.Stage -ne 'Apply icon' -or
        [string]::IsNullOrWhiteSpace([string]$diagnostic.HResult) -or
        [string]$diagnostic.Message -ne 'Access is denied.') {
        throw 'The failed-item diagnostic omitted launcher type, stage, HRESULT or the exact exception.'
    }
    $diagnosticLog = Save-GisFailureDiagnostics -Root $testRoot -Failures @($diagnostic)
    if (-not (Test-Path -LiteralPath $diagnosticLog -PathType Leaf)) { throw 'The structured failure diagnostic JSON file was not created.' }
    $diagnosticRoundTrip = Get-Content -LiteralPath $diagnosticLog -Raw | ConvertFrom-Json
    if ($diagnosticRoundTrip.Failures.Count -ne 1 -or $diagnosticRoundTrip.Failures[0].LauncherType -notmatch 'GOG Galaxy') {
        throw 'The failure diagnostic JSON did not preserve the per-item information.'
    }

    $websiteFolder = Join-Path $testRoot 'website-shortcuts'
    New-Item -ItemType Directory -Path $websiteFolder -Force | Out-Null
    $websitePath = Join-Path $websiteFolder 'Epic Game.website'
    [System.IO.File]::WriteAllText($websitePath,("[InternetShortcut]" + [Environment]::NewLine + "URL=com.epicgames.launcher://apps/test?action=launch"))
    $websiteInfo = Get-InternetShortcutInfo -Path $websitePath
    if ($websiteInfo.Scheme -ne 'com.epicgames.launcher' -or
        (Get-ShortcutLauncherType -Path $websitePath -Target $websiteInfo.Url -Arguments '' -Url $websiteInfo.Url) -notmatch 'Epic Games') {
        throw 'The Epic Games .website launcher format was not recognized.'
    }

    $urlInfoBefore = Get-InternetShortcutInfo -Path $urlPath
    if ($urlInfoBefore.Scheme -ne 'steam') { throw 'Steam .url scheme was not parsed correctly.' }
    $urlSelected = @(Get-ShortcutsFromPaths -Paths @($urlPath))
    if ($urlSelected.Count -ne 1 -or -not [bool]$urlSelected[0].IsInternetShortcut -or [string]$urlSelected[0].InternetUrl -ne 'steam://rungameid/123456') {
        throw 'Selecting a native .url file did not produce an editable Internet Shortcut item.'
    }
    Set-InternetShortcutIcon -ShortcutPath $urlPath -IcoPath $icoPath
    $urlInfoAfter = Get-InternetShortcutInfo -Path $urlPath
    if ($urlInfoAfter.Url -ne 'steam://rungameid/123456' -or $urlInfoAfter.IconFile -ine $icoPath -or $urlInfoAfter.IconIndex -ne 0) {
        throw 'Native .url icon update changed its launcher URI or failed to persist IconFile/IconIndex.'
    }
    if ($urlEntries.Count -ne 1 -or $urlEntries[0].Url -ne 'steam://rungameid/123456') {
        throw 'Internet Shortcut discovery did not return the expected Steam launcher URI.'
    }
    $convertedPath = Convert-InternetShortcut -Shortcut $urlEntries[0] -RemoveOriginal:$false
    if ([string]::IsNullOrWhiteSpace($convertedPath) -or -not (Test-Path -LiteralPath $convertedPath -PathType Leaf)) {
        throw 'URL-to-LNK conversion did not produce a Windows shortcut.'
    }
    if (-not (Test-Path -LiteralPath $urlPath -PathType Leaf)) { throw 'URL conversion removed its source when RemoveOriginal was false.' }

    $converted = $shell.CreateShortcut($convertedPath)
    $originalTarget = [string]$converted.TargetPath
    $originalArguments = [string]$converted.Arguments
    Set-ShortcutIcon -ShortcutPath $convertedPath -IcoPath $icoPath
    # Change the same shortcut a second time with another ICO.
    Set-ShortcutIcon -ShortcutPath $convertedPath -IcoPath $icoPath2
    $verified = $shell.CreateShortcut($convertedPath)
    if ([string]$verified.TargetPath -ne $originalTarget -or [string]$verified.Arguments -ne $originalArguments) {
        throw 'Changing a shortcut icon modified its original launch command.'
    }
    if (([string]$verified.IconLocation -split ',')[0].Trim('"') -ine $icoPath2) {
        throw 'Repeated custom ICO update was not persisted on the shortcut.'
    }
    $singleSelected = @(Get-ShortcutsFromPaths -Paths @($convertedPath))
    if ($singleSelected.Count -ne 1 -or [string]$singleSelected[0].Path -ine $convertedPath) {
        throw 'Selecting one specific shortcut did not produce exactly one editable scan target.'
    }

    # Launcher-specific commands are opaque to the icon writer. Test common
    # storefront links, including the GOG Galaxy runGame command from the bug report.
    $launcherCases = @(
        @{ Name = 'GOG'; TargetName = 'GalaxyClient.exe'; Arguments = '/command=runGame /gameId=1297352383 /path="F:\Games\Thronebreaker The Witcher Tales"' },
        @{ Name = 'Steam'; TargetName = 'steam.exe'; Arguments = '-applaunch 123456' },
        @{ Name = 'Epic'; TargetName = 'EpicGamesLauncher.exe'; Arguments = 'com.epicgames.launcher://apps/example?action=launch&silent=true' },
        @{ Name = 'Standalone'; TargetName = 'StandaloneGame.exe'; Arguments = '-windowed -profile "My Save"' }
    )
    foreach ($case in $launcherCases) {
        $launcherTarget = Join-Path $testRoot $case.TargetName
        $launcherLinkPath = Join-Path $testRoot ($case.Name + ' Launcher.lnk')
        [System.IO.File]::WriteAllText($launcherTarget,'launcher test placeholder')
        $launcherLink = $shell.CreateShortcut($launcherLinkPath)
        $launcherLink.TargetPath = $launcherTarget
        $launcherLink.Arguments = $case.Arguments
        $launcherLink.WorkingDirectory = $testRoot
        $launcherLink.Description = 'Keep this launch description'
        $launcherLink.Hotkey = ''
        $launcherLink.WindowStyle = 1
        $launcherLink.Save()

        Set-ShortcutIcon -ShortcutPath $launcherLinkPath -IcoPath $icoPath
        $launcherVerify = $shell.CreateShortcut($launcherLinkPath)
        if ([string]$launcherVerify.TargetPath -ne $launcherTarget -or
            [string]$launcherVerify.Arguments -ne $case.Arguments -or
            [string]$launcherVerify.WorkingDirectory -ne $testRoot -or
            [string]$launcherVerify.Description -ne 'Keep this launch description') {
            throw "$($case.Name) launcher command or metadata changed during its icon update."
        }
        if ((Get-ShortcutIconPathFromLocation -IconLocation ([string]$launcherVerify.IconLocation)) -ine $icoPath) {
            throw "$($case.Name) launcher did not retain its custom icon."
        }
    }

    $accessDeniedProbe = [System.UnauthorizedAccessException]::new('Access is denied.')
    if (-not (Test-ShortcutAccessDeniedException -Exception $accessDeniedProbe)) {
        throw 'Access-denied errors must be recognized for the one-time elevated retry.'
    }
    $ordinaryProbe = [System.IO.FileNotFoundException]::new('File not found.')
    if (Test-ShortcutAccessDeniedException -Exception $ordinaryProbe) {
        throw 'A missing file must not be mistaken for an administrator-permission problem.'
    }

    # Native Internet Shortcut Undo must restore the whole original URL file.
    $urlRestoreItem = [PSCustomObject]@{
        Path = $urlPath
        Name = 'Steam URL restore test'
        NormalizedName = 'steam-url-restore-test'
        Target = 'steam://rungameid/123456'
        InternetUrl = 'steam://rungameid/123456'
        Arguments = ''
        WorkingDirectory = $testRoot
        IconLocation = '"' + $icoPath + '",0'
        IsInternetShortcut = $true
        Status = 'Pending'
        IsFolder = $false
    }
    $urlRestoreResolutions = @{}
    $urlRestoreResolutions['steam-url-restore-test'] = @{ Failed = $false; IcoPath = $icoPath }
    $urlRestoreTransaction = New-IconBackupTransaction -Root $testRoot -Shortcuts @($urlRestoreItem) -Resolutions $urlRestoreResolutions
    if ($null -eq $urlRestoreTransaction) { throw 'A restore point was not created for a native .url shortcut.' }
    Set-InternetShortcutIcon -ShortcutPath $urlPath -IcoPath $icoPath2
    $urlRestoreOutcome = Restore-IconBackupTransaction -Root $testRoot -Id $urlRestoreTransaction.Id
    if (-not $urlRestoreOutcome.ok -or $urlRestoreOutcome.restoredCount -ne 1) {
        throw "Undo did not restore the native Internet Shortcut: $($urlRestoreOutcome.message)"
    }
    $urlInfoRestored = Get-InternetShortcutInfo -Path $urlPath
    if ($urlInfoRestored.Url -ne 'steam://rungameid/123456' -or $urlInfoRestored.IconFile -ine $icoPath) {
        throw 'Undo did not restore the previous .url icon reference and launch URI.'
    }

    # Generated app/ClickOnce-style launch references receive a companion .lnk.
    $generatedLinkPath = Join-Path $testRoot 'Generated Application.lnk'
    Set-FileCustomIconShortcut -FilePath $emulatorPath -ShortcutPath $generatedLinkPath -IcoPath $icoPath
    $generatedLink = $shell.CreateShortcut($generatedLinkPath)
    if ([string]$generatedLink.TargetPath -ine $emulatorPath -or
        (Get-ShortcutIconPathFromLocation -IconLocation ([string]$generatedLink.IconLocation)) -ine $icoPath) {
        throw 'Generated file shortcut did not preserve its Windows file association and custom icon.'
    }

    # Verify a standard existing .lnk restores its exact previous icon location.
    $restoreLinkPath = Join-Path $testRoot 'Undo Existing Launcher.lnk'
    $restoreLink = $shell.CreateShortcut($restoreLinkPath)
    $restoreLink.TargetPath = $emulatorPath
    $restoreLink.Arguments = '-profile "Original Save"'
    $restoreLink.WorkingDirectory = $testRoot
    $restoreLink.IconLocation = '"' + $icoPath + '",0'
    $restoreLink.Save()
    $restoreName = 'Undo Existing Launcher'
    $restoreItem = [PSCustomObject]@{
        Path = $restoreLinkPath
        Name = $restoreName
        NormalizedName = $restoreName
        Status = 'Pending'
        IsFolder = $false
    }
    $restoreResolutions = @{}
    $restoreResolutions[$restoreName] = @{ Failed = $false; IcoPath = $icoPath }
    $restoreTransaction = New-IconBackupTransaction -Root $testRoot -Shortcuts @($restoreItem) -Resolutions $restoreResolutions
    if ($null -eq $restoreTransaction) { throw 'A restore point was not created for the existing shortcut.' }
    Set-ShortcutIcon -ShortcutPath $restoreLinkPath -IcoPath $icoPath2
    $restoreOutcome = Restore-IconBackupTransaction -Root $testRoot -Id $restoreTransaction.Id
    if (-not $restoreOutcome.ok -or $restoreOutcome.restoredCount -ne 1) {
        throw "Undo did not restore the existing shortcut icon: $($restoreOutcome.message)"
    }
    $restoredManifestPath = Join-Path $restoreTransaction.Folder 'manifest.json'
    $restoredManifest = Get-Content -LiteralPath $restoredManifestPath -Raw | ConvertFrom-Json
    if ($null -eq $restoredManifest.RestoreResult -or $restoredManifest.RestoreResult.RestoredCount -ne 1) {
        throw 'Undo did not persist the backward-compatible RestoreResult summary.'
    }
    $restoredLink = $shell.CreateShortcut($restoreLinkPath)
    if ((Get-ShortcutIconPathFromLocation -IconLocation ([string]$restoredLink.IconLocation)) -ine $icoPath) {
        throw 'Undo did not restore the original IconLocation on the existing shortcut.'
    }
    if ([string]$restoredLink.Arguments -ne '-profile "Original Save"' -or
        [string]$restoredLink.WorkingDirectory -ne $testRoot) {
        throw 'Undo changed the original launcher command or working directory.'
    }

    # Verify Undo restores an existing source file and removes a newly created link.
    $backupFolder = Join-Path $testRoot 'backup-transaction'
    New-Item -ItemType Directory -Path $backupFolder -Force | Out-Null
    $restoreSource = Join-Path $testRoot 'Undo Source.url'
    [System.IO.File]::WriteAllText($restoreSource,'[InternetShortcut]')
    $sourceRecord = Add-IconBackupFile -OriginalPath $restoreSource -TransactionFolder $backupFolder -ItemNumber 1 -FileNumber 1
    Remove-Item -LiteralPath $restoreSource -Force
    Restore-IconBackupFile -FileRecord $sourceRecord -TransactionFolder $backupFolder
    if (-not (Test-Path -LiteralPath $restoreSource) -or [System.IO.File]::ReadAllText($restoreSource) -ne '[InternetShortcut]') {
        throw 'Undo file backup did not restore the original URL shortcut.'
    }
    $newShortcut = Join-Path $testRoot 'New Generated Shortcut.lnk'
    [System.IO.File]::WriteAllText($newShortcut,'new shortcut placeholder')
    $newRecord = Add-IconBackupFile -OriginalPath $newShortcut -TransactionFolder $backupFolder -ItemNumber 2 -FileNumber 1 -AssumeMissing
    if ([bool]$newRecord.Existed) { throw 'A newly generated shortcut was incorrectly marked as existing.' }
    Restore-IconBackupFile -FileRecord $newRecord -TransactionFolder $backupFolder
    if (Test-Path -LiteralPath $newShortcut) { throw 'Undo did not remove a newly generated shortcut.' }

    Write-Host 'Compatibility tests passed: native picker, EN/TR/AR UI, Shell Link metadata preservation, native Steam .url icon update and Undo, Epic .website parsing, GOG failure diagnostics, GitHub version checks, generated shortcuts, emulator detection and Undo.'
}
finally {
    try { if ($shell) { [System.Runtime.InteropServices.Marshal]::ReleaseComObject($shell) | Out-Null } } catch { }
    try { Remove-Item -LiteralPath $testRoot -Recurse -Force -ErrorAction SilentlyContinue } catch { }
}