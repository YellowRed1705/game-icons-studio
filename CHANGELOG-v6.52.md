# Game Icons Studio v6.52 — aligned Review grid and visible Flag Badges access

## Review screen layout
- Rebuilds each Review tile with a consistent square artwork frame and fixed-height title/subtitle area.
- Aligns all Change Game buttons to the bottom of their cards, regardless of game-title length.
- Uses a responsive grid with more readable tile sizing and spacing.
- Removes intrinsic placeholder sizing from the visible Review grid so cards calculate their real, consistent height.

## Flag Badges discoverability and navigation
- Adds a persistent **🏳 Add Flags** button to the top toolbar, accessible from every screen.
- Adds a direct **🏳 Add Flags** action to the Review screen.
- Translates the new buttons into English, Turkish and Arabic.
- Returns to the screen that opened Flag Badges, including Review, when leaving the manager or cancelling its folder picker.

## Regression protection
- Extends release validation to verify the global and Review flag buttons, aligned Review card styles and the return-navigation function.
- Continues validating the actual generated browser JavaScript with `node --check`, rather than checking the unresolved script placeholder.

## Preserved behaviour
- Retains the existing 20 bundled country flags, per-shortcut country selection and badge appearance settings.
- Retains original icon source backups, multi-size ICO output and Restore Point / Undo integration.
- Does not modify game executables, installed game data, launch targets or launch arguments.

## Upgrade
- Existing v6.51 users: download `Game-Icons-Studio-v6.52-Upgrade.zip` and extract it over the current program folder.
- New users: download `Game-Icons-Studio-v6.52.zip`.
- The upgrade overlay preserves local settings, browser profile data, Cache, Icons, artwork choices, history and restore points.
