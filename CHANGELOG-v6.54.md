# Game Icons Studio v6.54 — retire Flag Badges and restore the original icon workflow

## Flag Badges removed
- Removes the feature from the Home screen, Review screen, header, browser UI, language dictionaries and JavaScript.
- Removes the Flag Badges scan/apply API routes and their session state from WebServer.
- Deletes the FlagBadges.ps1 renderer and FlagManager.ps1 workflow modules.
- Restores Main.ps1 and IconTools.ps1 to the pre-v6.50 shortcut/icon conversion pipeline, without badge-specific rendering or parameters.
- Removes the badge-specific renderer and manager regression tests. Adds tests that fail if the retired code, modules or endpoints are reintroduced.
- The EN / TR / AR language selector and its bundled SVG language flags remain. These are unrelated to shortcut badge editing.

## Independent UI work retained
- Keeps the balanced Review grid from v6.52: square artwork frames, consistent title areas and bottom-aligned Change Game buttons.
- Keeps existing artwork selection, manual correction, shortcut creation, multi-size ICO generation, backup, Undo / Restore and icon-cache workflows.

## Runtime bug fixed
- Fixes the `many is not defined` error by defining the helper inside `applyLang()`, where the backup-retention label update calls it. The similarly named helper inside `applyScreenLanguage()` remains local to that function.

## Code review and release checks
- Release validation builds the exact HTML served by the local WebServer and runs `node --check` on its generated browser JavaScript.
- Release validation parses every PowerShell runtime and test script.
- Windows regression tests cover native dialogs, language selection, scan inventory, shortcut persistence, ICO validation, emulator routing, URL conversion, Undo and the retired-feature guard.
- New checks verify Review-grid markup, the `applyLang()` helper scope, the preserved language selector, and the absence of Flag Badges code from all active runtime modules.

## Existing user data
- The upgrade does not edit installed games, game files, shortcut targets, launch arguments or existing shortcut icons.
- Local settings, browser profile data, Cache, Icons, artwork choices, History and Restore Points remain in place.
- Any flag artwork already applied to a shortcut remains until the user chooses to restore a prior icon through the existing Undo / Restore workflow.

## Upgrade
- Existing v6.53 users: download `Game-Icons-Studio-v6.54-Upgrade.zip` and extract it over the current program folder.
- New users: download `Game-Icons-Studio-v6.54.zip`.
