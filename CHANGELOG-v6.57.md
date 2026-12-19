# Game Icons Studio v6.57 — Unicode-safe shortcuts and reliable retries

## Root cause addressed
- Replaces WScript.Shell CreateShortcut reads and writes in the application runtime with the native Unicode IShellLinkW / IPersistFile COM interfaces.
- Handles non-ASCII names and paths (including Turkish, Greek and other Unicode characters) when reading, creating, changing or restoring .lnk shortcuts.
- GOG Galaxy, Steam, Epic Games and other launchers retain their original target, arguments, working directory, description, hotkey and window style while only the icon location changes.

## Administrator retry
- Uses one dedicated Unicode-safe elevated worker for protected existing links, generated links, Internet Shortcuts and Restore operations.
- Returns one structured result per shortcut, including the actual exception type and message. The parent app no longer replaces a missing worker result with a generic per-item error.
- Keeps the main application unelevated. UAC is requested only after an explicit access-denied result.

## Consistent native shortcut handling
- Uses IShellLinkW for Game Library scanning, selected-file scanning, folder health, icon repair, shortcut creation and Undo/Restore.
- Native .url/.website files continue to keep their original launcher URI and have IconFile/IconIndex changed directly.
- Undo can restore an empty icon reference or an icon resource in an EXE/DLL, not just an external .ico.

## Regression tests
- Adds real Windows tests for a Greek Delta filename inside a Turkish-character folder, GOG Galaxy runGame arguments, Unicode Shell Link icon updates and metadata preservation.
- Runs the elevated worker without UAC against Unicode paths and checks success/failure results per item.
- Validates .url/.website handling, Undo/Restore, browser JavaScript and all PowerShell runtime/test scripts before packaging.