# Game Icons Studio v6.53 — Flag Badges runtime hotfix

## Critical runtime fix
- Fixes the `many is not defined` error raised when the Flag Badges scan completed and the interface refreshed its translated labels.
- The `applyLang()` function now owns its own `many()` helper. The similar helper inside `applyScreenLanguage()` remains scoped to that function.
- This allows the Flag Badges manager to finish rendering after the shortcut scan instead of stopping at the language-refresh step.

## Regression protection
- Adds a CI assertion that the `many()` helper is declared in the `applyLang()` scope next to the global settings-label updater.
- Confirms the backup-retention language update still calls that helper.
- Keeps the generated browser JavaScript syntax check, Review grid / Flag Badges navigation assertions, and Windows shortcut regression tests.

## Preserved functionality
- Retains v6.52's balanced Review grid and visible **🏳 Add Flags** controls in the top toolbar and Review screen.
- Retains the 20 bundled country flags, per-shortcut country selection, badge appearance controls, source-icon backups and Restore Point / Undo integration.
- Does not modify game executables, installed game data, launch targets or launch arguments.

## Upgrade
- Existing v6.52 users: download `Game-Icons-Studio-v6.53-Upgrade.zip` and extract it over the current program folder.
- New users: download `Game-Icons-Studio-v6.53.zip`.
- The upgrade overlay preserves local settings, browser profile data, Cache, Icons, artwork choices, history and restore points.
