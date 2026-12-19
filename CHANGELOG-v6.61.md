# Game Icons Studio v6.61 — API-key startup fix

## Fixed
- Fixes a JavaScript scope error in the Home-screen startup path. The More tools menu now uses the global DOM helper after the SteamGridDB API key is validated.
- Separates local-server request failures from Home initialization failures, avoiding the misleading “Error communicating with the local server” message when the server actually returned a successful response.
- Preserves the saved API key and user data. No key re-entry or key replacement is required.

## Updating
- v6.60 users can update through More tools → Check for updates → Install update.
- No manual ZIP extraction or runtime file replacement is required.
