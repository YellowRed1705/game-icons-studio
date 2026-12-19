<div align="center">

<img src="docs/logo.png" alt="Game Icons Studio" width="120">

# Game Icons Studio v6.62

### From generic icons to a game shelf.

Automatically replace plain Windows game and application shortcut icons with high-quality artwork.

[![Download](https://img.shields.io/badge/Download-Latest%20Release-2ea44f?style=for-the-badge)](https://github.com/YellowRed1705/game-icons-studio/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg?style=for-the-badge)](LICENSE)
![Platform](https://img.shields.io/badge/Platform-Windows-0078D6?style=for-the-badge&logo=windows)

</div>

---

## What is this?

If you keep a folder of game and application shortcuts on Windows, they can end up with plain, mismatched icons. **Game Icons Studio** scans your shortcuts, helps find suitable artwork, builds clean Windows icons, and applies them — turning a messy folder into a tidy icon shelf.

It runs locally on your PC. The interface opens in your web browser, but it is **not** a hosted website — it is a local tool served from your own computer.

## 🎬 See it in action

<div align="center">

[![Watch the demo](https://img.youtube.com/vi/_8Q3NkDApdk/maxresdefault.jpg)](https://www.youtube.com/watch?v=_8Q3NkDApdk)

▶️ *Click to watch a quick walkthrough on YouTube*

</div>

## Before & After

<div align="center">

<img src="docs/before-after.png" alt="Before and after" width="700">

</div>

## Features

- 🎮 **Game artwork matching** — finds candidate game artwork through SteamGridDB and lets you review results before applying.
- 🗂️ **Game Library scan** — recursively inspect `.lnk`, registered `.url` launcher links, `.exe`, `.bat`, `.cmd`, and common emulator ROM formats. Create normal Windows `.lnk` shortcuts, reuse existing launchers, and keep original game files untouched.
- 🪟 **Maximized, focused Windows dialogs** — native folder/file pickers and post-apply Explorer windows are restored, maximized, and brought to the foreground; Explorer opens in Large Icons view.
- 🌐 **Three-language interface** — switch between English, Türkçe and العربية with a compact selector using bundled SVG flags. Fresh installs default to English; the selected language is remembered.
- 🗺️ **Localized workflow** — setup, scans, restore, repair, image search, progress, help and picker captions are translated throughout the interface.
- 🧩 **Program & app icons** — keep the embedded application icon as a safe fallback, or open Google Images / Yandex Images and drop your chosen image into the custom editor.
- 🔎 **Image search shortcuts** — open Google Images or Yandex Images for additional options.
- 🖼️ **Use your own artwork** — select an image from disk, drag and drop it, paste it with Ctrl+V, or load it from an image URL.
- ✨ **High-quality Windows icons** — convert artwork into multi-size `.ico` files.
- 📁 **Folder icons** — customize folder icons through Windows `desktop.ini`.
- ↩️ **One-click Undo** — restore the latest saved icon transaction, including restoring converted `.url` sources and removing newly generated shortcut links.
- 🛠️ **Broken-icon repair** — inspect shortcut ICO references, relink valid saved ICOs, rebuild from cached artwork when possible, and refresh the Windows icon cache.
- 🗂️ **Quick re-apply and history** — revisit previous work and quickly re-apply supported changes.
- 🧰 **Icon-cache repair** — help refresh blank or stale icons displayed by Windows.
- 🎨 **Multiple themes** — Aurora Glass is the default theme, with other themes available.

## What's new in v6.30–v6.62

<details open>
<summary><strong>v6.62 — updates in the top bar</strong></summary>

- Moves **Check for updates** from Home → More tools into the application header, where it stays accessible from every screen.
- Adds a refresh icon and a **NEW** indicator after a newer stable GitHub release is detected.
- Shows the available version and release notes in the update window, with the verified install-and-restart action.
- Prevents duplicate simultaneous update checks and restores the button after both successful and failed requests.
- Keeps the existing SHA-256 verification, archive validation, backup, rollback and restart safeguards.

</details>

<details open>
<summary><strong>v6.61 — fix API-key startup handoff</strong></summary>

- Fixes the Home-screen DOM lookup that could throw after the local server had already validated a saved SteamGridDB API key.
- Separates local-server request failures from client-side Home initialization errors, so the UI no longer misreports a JavaScript error as a server connection problem.
- Preserves the saved API key and all existing user data during startup recovery.
- Keeps the focused v6.60 Home layout and all six secondary workflows unchanged.

</details>

<details open>
<summary><strong>v6.60 — a cleaner, focused home screen</strong></summary>

- Rebuilds the Home screen around the two most-used workflows: **Game Library Folder** and **Specific Shortcuts**.
- Moves the other six workflows into a single expandable **More tools** panel, closed by default.
- Groups Quick re-apply, Undo Last Change, History, Undo / Restore and Check for updates inside the same panel.
- Keeps every existing workflow available, with EN / TR / AR labels, responsive layouts and keyboard access.
- Makes the primary cards larger and clearer while reducing the visual weight of secondary actions.

</details>

<details open>
<summary><strong>v6.59 — verified, self-replacing updates</strong></summary>

- Checks that the running Main.ps1 and the updater module belong to the same active installation before starting an update.
- Rejects incomplete upgrade archives and confirms that the packaged Main.ps1 version matches the GitHub release.
- Installs the launcher, application modules and the updater itself from the same verified release package.
- Verifies the SHA-256 hash of every copied runtime file and confirms the installed Main.ps1 version before restart.
- Treats file copying, post-install verification and launch verification as one transaction. If a step fails, restores the previous files and attempts to relaunch the previous installation.
- Starts the launcher from the canonical application directory and confirms that the resulting PowerShell process is running the expected Main.ps1 path.
- Adds regression coverage for package version extraction, required updater payloads, transactional installation checks and the self-update contract.

**Updating from v6.58:** open the app and use Home → Check for updates → Install update. No manual ZIP extraction or file replacement is required. The update package replaces SelfUpdate.ps1 and GisUpdateInstaller.ps1 along with the rest of the runtime, so subsequent updates use the strengthened updater.

</details>

<details open>
<summary><strong>v6.58 — reliable administrator results and self-update recovery</strong></summary>

- Fixes the elevated-result contract: every protected shortcut now receives its own flat, path-matched result instead of being hidden inside a nested PowerShell array. Real worker errors remain visible in the report.
- Applies the same flat result handling to Undo / Restore, so protected shortcuts can be restored and verified correctly.
- Fixes the self-updater's root calculation. Main.ps1's data directory is no longer mistaken for the application installation directory; updates are applied beside the top-level launcher, not inside a second data folder.
- Detects the duplicate data\data layout created by the v6.57 updater. On first launch from the correct top-level installation, it safely merges missing icons, cache files, logs, backups and known settings into data.
- When a settings JSON file in the nested copy is newer, the previous canonical file is backed up under data/UpdateBackups before the newer settings are copied. The old nested source is never deleted.
- Fixes updater logs and runtime backups so they are stored under the application's data/Logs and data/UpdateBackups folders.
- Adds Windows regressions for flat elevation results, protected-icon mapping, nested install-root detection, user-data merge and settings backup/retention.

**One-time v6.57 recovery:** because the v6.57 in-app updater itself placed files under data\data, do not use that old in-app updater to install v6.58. Close the app, extract the v6.58 Upgrade ZIP into the top-level application folder containing Game Icons Studio.bat, overwrite runtime files, and start that top-level launcher. v6.58 will merge the old nested user data automatically.

</details>

<details open>
<summary><strong>v6.57 — Unicode-safe shortcuts and reliable administrator retries</strong></summary>

- Uses the native Unicode IShellLinkW API to read, create and update Windows `.lnk` files. Non-ASCII shortcut paths and filenames (Turkish, Greek, Cyrillic, CJK, etc.) are handled without changing the launch target, arguments, working directory or other metadata.
- Handles native Internet Shortcuts (.url and .website) in place by changing IconFile and IconIndex. The launcher URL and registered protocol handler are retained.
- Supports standard EXE, BAT, CMD, PowerShell script, ClickOnce (.appref-ms) and common game/ROM file associations by creating a companion Windows shortcut where required.
- Retries only protected shortcut operations that Windows explicitly denies. Existing links, Internet Shortcuts and generated companion links use one shared administrator worker that returns the exact result and error for every file.
- Makes the Failed summary tile clickable. Each failed item includes its launcher/link type, path, failed stage, exact exception message, HRESULT, target/arguments, technical stack trace and a suggested next step.
- Saves structured JSON failure reports under Logs and provides Copy diagnostic report / Open detailed log actions.
- Adds Check for updates on the Home screen. It checks the latest stable GitHub Release, verifies the ZIP size and SHA-256 digest, validates archive paths, stages the update and uses a separate installer with backups/rollback. Administrator approval is requested only if the installation folder is protected.
- Uses the same Unicode-safe API for Undo / Restore and Explorer icon repair, including shortcuts whose previous icon reference was empty or pointed inside a DLL/EXE.
- Adds Windows regression coverage for a `Δ` filename, a Turkish-character folder, GOG `runGame` arguments, per-item elevated-worker results and failure details.

</details>

<details open>
<summary><strong>v6.55 — protected shortcut permissions and universal launcher icon updates</strong></summary>

- Applies custom artwork to standard Windows `.lnk` shortcuts regardless of whether they launch GOG Galaxy, Steam, Epic Games, Ubisoft Connect, EA, Xbox, Battle.net, a standalone game or another launcher.
- Keeps the shortcut's original target, command-line arguments, working directory, description, hotkey and window style. Only its icon location is changed.
- Tries normal user permissions first. If Windows explicitly denies access to an existing shortcut, the item is queued and the app requests one administrator approval for the protected shortcuts as a batch.
- Does not elevate the whole application, request administrator rights for ordinary folders, or change permissions/ownership of shortcut files.
- Verifies the icon location and launch settings after writing. If UAC is cancelled or an elevated write fails, the item is reported as failed and the original shortcut remains eligible for retry.
- Undo / Restore uses the same one-time elevated batch when a protected shortcut needs its previous icon location restored.
- Adds regression coverage for GOG Galaxy `runGame` arguments, Steam, Epic and standalone launch commands, plus access-denied classification.

</details>


<details open>
<summary><strong>v6.54 — retire Flag Badges and restore the original icon pipeline</strong></summary>

- Removes the Flag Badges experiment from the running application: no badge manager, rendering modules, browser controls, server endpoints or special ICO pipeline.
- Restores the original shortcut/icon conversion flow and keeps the independent Review grid alignment improvements.
- Fixes the `many is not defined` runtime error by defining the helper in the scope that calls it.
- Adds regression checks for the retired feature, the EN/TR/AR language selector and Review card alignment.

</details>


<details open>
<summary><strong>v6.53 — archived runtime hotfix for the subsequently retired Flag Badges experiment</strong></summary>

- Fixes a JavaScript scope error in `applyLang()`: its call to `many()` now has a helper in the correct scope.
- Flag Badges scanning can now finish and return to the flag manager without the `many is not defined` alert.
- Adds a release regression check for the helper declaration inside `applyLang()`, in addition to syntax validation and Windows shortcut tests.

</details>


<details open>
<summary><strong>v6.52 — aligned Review cards</strong></summary>

- Rebuilds the Review screen as a balanced responsive grid. Every tile uses the same square artwork slot and fixed-height title area, and each **Change Game** button sits at the bottom of its card.

</details>


These release notes are an addition to the original introduction above. The logo, demo, before-and-after image, and original page structure are retained.

<details>
<summary><strong>v6.51 — critical browser UI hotfix</strong></summary>

- Fixes a missing-comma JavaScript syntax error in the new English, Turkish and Arabic Flag Badges translations. The error prevented the browser script from loading, which made all inline UI buttons appear unresponsive.
- Updates the release CI to generate the same complete HTML returned by `Get-WebAppHtml` and run `node --check` against its embedded browser script. This replaces the previous placeholder-only validation.
- Keeps all v6.50 Flag Badges functionality, local flag artwork, icon backups and Restore Point/Undo integration.

</details>

<details>
<summary><strong>v6.50 — customizable country flag badges for existing game shortcuts</strong></summary>

- Adds a dedicated **Flag Badges** workflow to the home screen. Scan an existing game-shortcuts folder and choose which icons to update; this does not require a SteamGridDB API key or a new artwork search.
- Adds 20 bundled country flags: Türkiye, United States, United Kingdom, Germany, France, Italy, Spain, Portugal, Japan, China, Ukraine, Poland, Netherlands, Brazil, Canada, India, Australia, South Korea, Ireland and Switzerland.
- Each shortcut has its own country selector, so different games can use different flags in one batch.
- Adds four badge shapes (circle, rounded square, square and pill), four corner positions, size (8–30%), opacity (20–100%), edge inset (1–12%), outline width/colour and optional soft shadow.
- Uses Claude's supplied BAT design as the default: circular Turkish flag, bottom-right, 15.5% size, 66% opacity, 5% inset, a fine white ring and soft shadow.
- Renders flags locally with a bundled vector-style drawing routine. No emoji font, image download, external flag asset or network access is required for badge rendering.
- Saves a clean source copy of each shortcut icon before the first badge is applied. Re-editing a badge starts from that source rather than stacking multiple flag layers. **Remove badges** restores the saved unbadged artwork.
- Builds a real multi-size Windows ICO through the shared ICO pipeline. Every apply operation uses the existing Restore Point / Undo transaction system; original game executables and launch commands are not modified.

</details>

<details>
<summary><strong>v6.49 — remembered artwork defaults, new-file scans and reliable single-icon updates</strong></summary>

- Automatically preselects the exact cover or icon chosen in a previous run. The saved artwork appears in the review grid and can still be changed item by item.
- Removes the extra "Use my previous choices" decision from the normal scan path. Saved choices are the default; ignoring them for one scan no longer deletes the saved choices.
- Detects newly added files and shortcuts by full path, including same-named shortcuts and Game Library EXE, URL, script and emulator ROM items.
- Offers **Only new files / shortcuts** or **Scan everything** for both Shortcuts Only and Game Library Folder scans. Inventory is saved after the apply attempt, and failed paths remain eligible for retry.
- Fixes manual single-item edits from the review grid so the previous Auto mode cannot auto-accept or skip the item being edited.
- Makes shortcut icon writes more resilient with fresh Shell COM instances, bounded retries, read-after-write verification and preservation of original launch settings and file attributes.
- Keeps the v6.48 PowerShell 7.7 embedded-icon fallback fix and existing restore-point workflow.

</details>

<details>
<summary><strong>v6.48 — PowerShell 7.7 embedded-icon scan crash fix</strong></summary>

- Fixes the Game Library scan crash when an application uses its embedded EXE/ICO icon as the fallback artwork.
- Converts the fallback artwork collection from Generic.List[object] to a plain object array before building the JSON response. This avoids the PowerShell 7.7 "Argument types do not match" exception.
- Adds a regression check for the fallback collection and its JSON round-trip.
- Preserves existing shortcut data, saved artwork choices, restore points and the normal Review/Apply workflow.

</details>

<details>
<summary><strong>v6.47 — simpler Google/Yandex image search and instant drag-and-drop</strong></summary>

- Removes the unreliable automatic Top 5 fetch flow and its background Google/Yandex scraping.
- Keeps Google Images and Yandex Images as two separate, clearly visible search buttons in the first icon-editing screen.
- Clicking either button opens its image search in a new tab and highlights the app's drop zone, ready for a direct drag-and-drop.
- Hides the empty crop editor until an image is loaded, keeping the drop zone and preview visible without unnecessary scrolling.
- Retains local image browsing, Ctrl+V clipboard paste, square crop controls, and the existing ICO styling pipeline.
- Program scans no longer attempt background web-image collection; the embedded application icon remains the safe fallback until the user chooses a replacement.

</details>

<details>
<details>
<details>
<details>
<details>
<summary><strong>v6.46 — automatic Top 5 image selection and interactive crop editor</strong></summary>

- Fetches the top five candidate images from Google Images and the top five from Yandex Images in separate result groups.
- Balances the merged search queue so one provider cannot crowd the other out.
- Adds one-click Fetch & Apply: download the original image through the local app endpoint, prepare a square preview and add it to the current item.
- Adds Crop first for manual review before applying an image.
- Adds an interactive square crop selector with mouse/touch drag selection, move, zoom in/out and reset.
- Sends the selected square crop through the existing ICO conversion and shared CornerRadius/Border/Shadow styling pipeline.

</details>

<summary><strong>v6.45 — compact, no-scroll home dashboard</strong></summary>

- Reworks the eight primary home actions into a consistent four-column, two-row desktop dashboard.
- Reduces card height, padding, icon size and vertical spacing so the main choices fit on a typical desktop screen without scrolling.
- Keeps descriptions to three visible lines, with responsive layout retained.
- Uses a two-column, touch-friendly layout on smaller screens and a shorter-height layout on compact displays.

</details>

<summary><strong>v6.44 — one-flag language switcher and manual game selection</strong></summary>

- Replaces the three visible language buttons with one compact flag button. Click to cycle English → Turkish → Arabic → English; the current language remains saved in this browser.
- Adds a direct Change Game action on each game tile in the review grid.
- Expands the wrong-match screen with manual SteamGridDB game-title search, using the API key already stored in the current browser.
- Keeps the automatic candidate list available as built-in alternatives.
- Adds a custom game-title path for titles missing from SteamGridDB. Choose a cover via Google Images, Yandex Images, URL, drag-and-drop, clipboard or a local image.
- Stores the chosen artwork title separately from the original Shortcut name and launch command.

</details>

<summary><strong>v6.43 — emulator app icons are included in Game Library scans</strong></summary>

- Fixes the Game Library filter that treated plain emulator launcher shortcuts as helper utilities and excluded them from artwork matching.
- Cemu, Eden, Ryujinx and Ryubing shortcuts without ROM launch arguments now enter the scan as Program & App Icons items. ROM/game shortcuts with arguments remain game entries.
- Keeps emulator profiles available for generated ROM shortcuts, so the detection change does not rewrite ROM launch targets or arguments.
- Adds item-level search and apply modes: emulator launchers use software/brand artwork and embedded-icon fallback, while game shortcuts continue using SteamGridDB game artwork.
- Adds Windows regression tests for Cemu, Eden and Ryubing.

</details>

<summary><strong>v6.42 — per-browser API keys and matching-flow repair</strong></summary>

- Stores each user's SteamGridDB API key only in that user's browser profile `localStorage` under `gis-sgdb-api-key`. The key is validated when the app starts and is sent to the local server in a request header only when needed.
- Removes the legacy `ApiKey` property from `settings.json` on load, automatically cleaning old disk-based copies. The API key is never written to `settings.json`, application logs, release archives, or GitHub source files.
- Classic CMD mode prompts for a key for the current run only; it no longer persists the key to disk.
- Corrects the keyless entry flow: Continue without a key is limited to Program & App Icons and other non-SteamGridDB image workflows. Game, folder and game-file matching require a valid key and cannot silently create Placeholder-only runs because a key is missing.
- Validates a stored browser key against SteamGridDB on every launch. Invalid or revoked keys are removed from localStorage and the setup screen is shown again.
- Adds an explicit storage notice to the API setup screen and masks the API key input.
- Adds backend checks to prevent game-artwork scan requests from proceeding without a validated key.

</details>
<details>
<summary><strong>v6.41 — JavaScript recovery, persistent SVG flags and foreground picker ownership</strong></summary>

- Fixes the malformed English, Turkish and Arabic operational-message dictionaries that prevented the browser JavaScript from parsing. This was the root cause of the unresponsive UI buttons.
- Adds missing locale-object separators and removes malformed/duplicate message properties. The complete embedded browser script now passes the JavaScript syntax check.
- Replaces emoji-dependent language flags with inline SVG flags for the United Kingdom, Türkiye and Saudi Arabia. The icons are bundled in the UI, stay crisp at small sizes and do not depend on system emoji fonts or external image hosts.
- Keeps the language selector LTR and accessible even when Arabic RTL mode is active. The selector remains visible and uses explicit flag dimensions.
- Moves the language preference to `gis-lang-v3` so an old saved Arabic preference cannot override the requested English-first default on the first v6.41 launch. New selections are remembered normally.
- Captures the foreground browser window handle when a folder or multi-file picker is requested, then passes it to the native Common Item Dialog running on its STA thread. The picker can now restore/maximize itself relative to its real owner instead of guessing the foreground window from the worker thread.
- Keeps the post-apply Explorer window in Large Icons view and explicitly restores, maximizes and foregrounds the matching folder window.

</details>
<details>
<summary><strong>v6.40 — Foreground Windows dialogs and EN / TR / AR interface</strong></summary>

- Maximizes and focuses the native Windows Common Item Dialog when folder or multi-file selection starts. The owning browser window is restored only when minimized; the picker is brought to the foreground rather than left minimized or behind other windows.
- Opens the post-apply Explorer folder maximized and focused, then sets its view to Large Icons so the changed artwork is visible immediately.
- Replaces the single English/Arabic text-toggle with a compact flag-based EN / TR / AR language selector. English is the default for fresh installs; language choice is saved independently from the legacy `gis-lang` key.
- Adds complete Turkish translations while preserving established technical terms such as `Shortcut`, `Icon`, `ROM`, `Launcher`, `Preview`, `Grid`, `Apply`, `Restore Point`, and `Cache` in English.
- Expands Arabic and English screen coverage and localizes operational messages, scan counters, estimated duration, game-library summaries, repair results, image candidate metadata, themes, picker titles and accessibility labels.
- Re-renders data-driven screens such as History, Restore Points, Report, matching and artwork Preview when the language changes.
- Adds Windows CI source-contract checks for the foreground/maximize window helpers, Explorer behavior, language switcher, default-English preference and localized picker wiring.

</details>
<details>
<summary><strong>v6.39 — Game Library, launcher conversion, modern dialogs and repair</strong></summary>

- Makes **Game Library Folder** the primary home-screen workflow so a selected library folder is scanned for existing .lnk shortcuts, .url Internet Shortcuts, .exe, .bat, .cmd, and common emulator ROM file types.
- Converts recognized Steam, Epic Games, Ubisoft Connect, Battle.net, EA and other registered protocol .url launchers into verified, standard Windows .lnk files. The original .url is retained until the replacement has an icon and the restore transaction is safely recorded.
- Detects emulator executable shortcuts already present inside the selected folder and uses known profiles for Cemu, Ryujinx/Eden/Yuzu, Dolphin, mGBA, melonDS, Azahar/Citra and PCSX2 when building ROM launch links. If a matching emulator is not found, the ROM shortcut uses its registered Windows file association.
- Reuses existing shortcuts and detects executable targets already represented by a shortcut to avoid duplicates. Filters common installers, uninstallers, crash reporters and launcher utility applications from game matching. Each scan is capped at 1,000 launchable entries.
- Replaces legacy folder/file dialogs with the native Windows Explorer-style Common Item Dialog.
- Adds **Undo Last Change** and makes converted launcher links reversible: the backup restores the original .url and removes newly created .lnk files.
- Adds **Repair Broken Icons**, which checks .lnk ICO references, relinks valid icons from the persistent Icons folder, rebuilds missing icons from cached artwork when available, and refreshes Windows Explorer.
- Keeps the legacy **Shortcuts Only** mode available as a separate option.

</details>
<details>
<summary><strong>v6.38 — Restore Game Files Folder workflow</strong></summary>

- Adds a dedicated **Game Files Folder** action to the home screen.
- Recursively finds existing `.lnk` shortcuts, `.url` launcher links, `.exe` files, and `.bat`/`.cmd` launchers in a selected game folder.
- Reuses an existing shortcut when it already targets the executable, avoiding duplicate links.
- Converts `.url` launcher entries to standard `.lnk` shortcuts only after a new link has been created successfully; failed conversions keep the original `.url`.
- Creates companion custom-icon `.lnk` shortcuts beside eligible executable and script files. Original `.exe`, `.bat`, and `.cmd` files are never modified.
- Skips common installers, uninstallers, crash reporters, and redistributable helpers, and limits one scan to 1,000 launchable entries as a safety cap.
- Automatically matches games through the existing SteamGridDB review/apply flow and keeps the full results reviewable before applying icons.

</details>

<details>
<summary><strong>v6.37 — Real-time operation progress</strong></summary>

- Replaces the fake timer-driven apply progress bar with a live stream of progress events from the actual Windows icon pipeline.
- Shows the true completed/total artwork downloads (for example, **57 / 59 · 96%**) and the last item being processed.
- Shows real per-phase progress for downloads, icon building, restore-point creation, shortcut updates, and Windows Explorer refresh.
- Uses a streamed, flushed response so the browser can update while the operation is still running.
- Reports safety-backup failures accurately and keeps the interface from claiming success when the update was stopped.

</details>

<details>
<summary><strong>v6.36 — Faster cover previews</strong></summary>

- Replaces eager-loading every cover with a prioritized, progressive thumbnail queue.
- Loads the selected cover and nearby visible previews first, with at most four cover requests managed by the UI at once.
- Defers off-screen thumbnails until they approach the visible area.
- Cancels queued and active preview work when leaving the cover picker, so old thumbnails do not compete with the next screen.

</details>

<details>
<summary><strong>v6.35 — Release packaging and automation</strong></summary>

- Added a manually triggered GitHub Actions workflow to create release packages.
- Builds a full ZIP for new users and an overlay-upgrade ZIP for existing installations.
- Adds a SHA-256 checksum manifest and release validation checks.
- Added optional, duplicate-safe replies to feature requests #1 and #2. Automatic replies are disabled unless explicitly requested in the workflow.
- Release archives exclude API keys, user settings, caches, generated icons, downloaded artwork, logs, history, and restore-point backups.

</details>

<details>
<summary><strong>v6.34 — Program-icon search improvements</strong></summary>

- Adds executable metadata such as product name, company, and file description to help form search queries.
- Adds structured brand/software icon candidates through Iconify.
- Improves candidate relevance scoring and uses more conservative automatic-match confidence.
- Adds conversion of supported SVG candidates to PNG for the existing Windows icon pipeline.

</details>

<details>
<summary><strong>v6.33 — Broader image discovery</strong></summary>

- Adds complementary Google Images and Yandex Images searches for program icons.
- Combines multiple candidate queries and ranks available results using relevance hints, square ratio, and resolution.
- Keeps manual search, local-image selection, drag-and-drop, and clipboard paste available as alternatives.

*Search-engine results are best-effort and may change or be restricted. Review artwork before applying it.*

</details>

<details>
<summary><strong>v6.30–v6.32 — Restore, custom artwork, and interface fixes</strong></summary>

- Adds local image selection, drag-and-drop, clipboard paste, and image URL input.
- Adds restore points with configurable retention for supported icon changes.
- Expands folder icon customization and target selection.
- Fixes readability of the restore-point retention dropdown across themes.
- Sets Aurora Glass as the default theme for fresh browser profiles.

</details>

See the complete [CHANGELOG-v6.61.md](CHANGELOG-v6.61.md) and download the current version from [GitHub Releases](https://github.com/YellowRed1705/game-icons-studio/releases/latest).

## Requirements

- **Windows 10 or 11**
- **PowerShell 7+ recommended** — [get it here](https://aka.ms/powershell)
- A **free SteamGridDB API key** for SteamGridDB game matching

Local image selection and available embedded executable-icon fallbacks can work without the SteamGridDB key.

## How to use

1. **[Download the latest release](https://github.com/YellowRed1705/game-icons-studio/releases/latest)** (the ZIP file).
2. Right-click the ZIP → **Properties** → check **Unblock** if shown → OK, then extract it.
3. Open the folder and double-click **`Game Icons Studio.bat`**.
4. Enter your free SteamGridDB API key in the browser setup screen. It is saved only in your browser's localStorage, never in the app folder or GitHub.
5. Choose your shortcuts or folder mode, review the suggested icons, make any corrections, and apply the changes.

> 💡 New here? Look for the in-app **“What is GIS?”** tour if it is available in your build.

For an existing installation, download the **Upgrade ZIP** from the latest release and extract it directly over your current program folder. The upgrade package is designed to preserve your existing settings and runtime data.

## Is it safe?

Game Icons Studio is open source, so you can inspect the code.

- For normal shortcuts, it changes the shortcut icon rather than the installed application itself.
- For file types that cannot have their Explorer icon changed directly, it can create a companion `(Custom Icon).lnk` shortcut; the original file is not modified.
- Folder icon customization uses Windows folder icon configuration files. Check the target before applying changes.
- A restore point is created before changes are applied. Undo Last Change can reverse the latest saved transaction, including supported newly created file shortcuts and converted launcher links.
- The local interface uses internet access for the artwork/search providers when those features are used. Review results before applying them.

Only download release ZIPs from this repository.

## FAQ

**Does this work with Steam, Epic Games, GOG, and other launchers?**

The Game Library scan can convert recognized .url protocol links, reuse standard .lnk files, and create custom-icon shortcuts for supported EXE, BAT, CMD and ROM entries. ROM launch commands are auto-configured when a supported emulator shortcut is found in the selected folder; otherwise Windows uses the registered file association.

**Does it change my actual games or installed programs?**

For normal shortcuts, it changes the shortcut's icon. For file types that do not support custom icons directly, it can create a companion shortcut. Folder icon customization changes the folder's icon configuration.

**Do I have to pay for a SteamGridDB API key?**

No. SteamGridDB provides free API keys. Game Icons Studio validates your key and stores it only in the localStorage of your browser profile.

**Why does it open in my browser?**

The browser is the interface for a local application served from your own PC through `localhost`. It is not a hosted web app.

**Why did the automatic program-icon search pick a bad image?**

Automatic discovery depends on metadata and accessible search results; it can return incorrect candidates. Review the preview, try a manual Google/Yandex search, or select your own image when results are not suitable.

## Contributing

Issues and suggestions are welcome — open an [issue](https://github.com/YellowRed1705/game-icons-studio/issues). If you'd like to contribute code, feel free to open a pull request.

## License

Released under the [MIT License](LICENSE). Free to use, modify, and share.

## Acknowledgements

- Artwork and game data from the [SteamGridDB](https://www.steamgriddb.com/) community.
- Program and brand icon candidates may use [Iconify](https://iconify.design/).
- This independent project is not affiliated with or endorsed by SteamGridDB, Valve, Google, Yandex, Iconify, or any game publisher.

---

<div align="center">

If you find Game Icons Studio useful, consider starring ⭐ the repository. Thank you for supporting the project!

</div>