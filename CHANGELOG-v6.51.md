# Game Icons Studio v6.51 — critical browser UI hotfix

## Critical fix

- Fixes a missing-comma JavaScript syntax error in the Flag Badges translation entries for English, Turkish and Arabic.
- The syntax error prevented the complete browser script from loading. Since the app uses inline `onclick` handlers, browser UI actions were left without their JavaScript functions and appeared unresponsive.
- Corrects the release CI syntax test. It now dot-sources `WebApp.ps1`, calls `Get-WebAppHtml`, extracts the script from the generated HTML and validates that actual script with `node --check`. It also fails if the generated HTML still contains `PLACEHOLDER_JS`.

## Preserved functionality

- Retains the v6.50 Flag Badges feature, including all 20 bundled country flags and per-shortcut country selection.
- Retains badge size, opacity, shape, corner position, edge inset, outline and shadow controls.
- Retains source-icon preservation, real multi-size ICO generation and Restore Point / Undo support.
- No game executable, installed game data, launch target or launch arguments are changed by this hotfix.

## Upgrade

- Existing v6.50 users: download `Game-Icons-Studio-v6.51-Upgrade.zip` and extract it over the current program folder.
- New users: download `Game-Icons-Studio-v6.51.zip`.
- Existing local settings, browser profile data, artwork cache, icons, history and restore points are not included in the upgrade overlay.

- The v6.51 upgrade overlay includes the complete runtime module set and preserves the existing installation's user-data folders.
