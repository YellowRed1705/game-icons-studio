# Game Icons Studio v6.62 — update checks in the top bar

## Improved
- Moves **Check for updates** out of Home → More tools and into the persistent application header, accessible from every screen.
- Adds a clear refresh icon and a **NEW** indicator when a newer stable GitHub release is available.
- Keeps the current version visible and presents the latest version and release notes in the update window.

## Fixed
- Prevents duplicate simultaneous update-check requests.
- Disables the header button while a check is running and reliably restores it after success or failure.
- Keeps update-check errors visible in the status window instead of leaving the control stuck in a loading state.

The verified self-updater, SHA-256 checks, archive validation, backups, rollback and automatic restart remain in place.
