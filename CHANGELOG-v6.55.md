# Game Icons Studio v6.55 — protected shortcut permissions and universal launcher icon updates

## Protected shortcut permissions
- Keeps Game Icons Studio running with ordinary user permissions by default.
- Tries to update each existing .lnk shortcut normally first.
- Recognizes explicit Windows access-denied errors and queues only those existing shortcuts for an elevated retry.
- Requests one administrator approval for the queued batch rather than reopening UAC for every shortcut.
- The elevated helper changes only IconLocation, then reads the shortcut back and verifies its launch target, arguments, working directory, description, hotkey, window style and icon location.
- Read-only file attributes are temporarily cleared when required and restored afterwards.
- Cancelling UAC or failing the elevated write is reported per shortcut; it does not silently mark the item as updated.
- Undo / Restore uses the same one-time elevated batch when protected shortcuts need their previous icon locations restored.
- If UAC is cancelled or any protected restore fails, the restore point remains available for another attempt.
- Keeps older v6.54 Restore Point manifests compatible when recording restore results.
- Regression tests confirm that an existing launcher shortcut can be undone and that restore-result metadata is written.
- Does not change file ownership, ACLs, installed game files or launcher configuration.

## Launcher compatibility
- Uses the same Windows Shell Link (.lnk) editing path for GOG Galaxy, Steam, Epic Games, Ubisoft Connect, EA, Xbox, Battle.net, standalone game launchers and other standard shortcuts.
- Keeps launcher-specific command lines opaque. GOG Galaxy `/command=runGame`, game IDs, install paths, Steam `-applaunch` arguments and Epic URI arguments are preserved as supplied by each shortcut.
- Adds regression scenarios for GOG, Steam, Epic and standalone shortcuts.

## Existing user data
- Keeps the current artwork matching, cached ICOs, manual choices, History and Restore Point / Undo workflow.
- The upgrade package contains the complete current runtime modules and the v6.55 changelog/instructions; it does not include or overwrite user data.

## Validation
- Extends the Windows shortcut compatibility suite with access-denied classification and launcher metadata-preservation checks.
- The release workflow parses all PowerShell runtime/test scripts, validates generated browser JavaScript, then runs the shortcut compatibility tests on Windows.
