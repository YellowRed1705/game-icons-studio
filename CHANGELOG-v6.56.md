# Game Icons Studio v6.56 — native launcher formats, diagnostics and self-update

## Shortcut compatibility
- Keeps standard Windows Shell Links (.lnk) for GOG Galaxy, Steam, Epic Games, Ubisoft Connect, EA, Battle.net, standalone games and other applications. It changes only the icon location and preserves launch targets, arguments, working directories and shortcut metadata.
- Updates native Internet Shortcuts (.url and .website) in place through their IconFile and IconIndex fields, preserving the original URI and registered launcher protocol.
- Supports executable, script, batch, ClickOnce and common ROM/file associations through companion .lnk files where the file's native format does not expose a standalone custom icon field.
- Batches protected existing Shell Links, Internet Shortcut files and generated companion links into one administrator-approved retry. The main application remains unelevated.
- Verifies the saved icon reference and launcher metadata after changes.

## Failure diagnostics
- Makes the Failed summary tile clickable and displays per-item launcher type, path, operation stage, exact exception message, Windows HRESULT, launch target/arguments, stack trace and actionable advice.
- Saves structured JSON diagnostic reports under Logs and adds Copy report / Open log actions.
- Captures artwork preparation failures as well as shortcut write failures so a failed item is not reported without a reason.

## GitHub self-update
- Adds a Home-screen Check for updates action backed by the latest stable GitHub Release.
- Downloads the matching upgrade ZIP, checks the published asset size and SHA-256 digest, validates the archive paths and stages the verified files.
- Uses a separate installer after the app closes, backs up every replaced runtime file under UpdateBackups, and attempts rollback if a copy fails.
- Requests administrator approval only when the application installation folder is not writable by the current user.
- Keeps user settings, cache, artwork, icons, history and restore points outside the runtime replacement list.

## Undo / Restore
- Adds native Internet Shortcut file backups so Undo restores the original URL, encoding, icon fields and other shortcut settings.

## Validation
- Windows CI parses all runtime and test PowerShell scripts, validates the generated browser JavaScript and runs regression tests for GOG/Steam/Epic/standalone Shell Links, native Steam .url icon updates, URL Undo, launcher metadata and updater safety guards.