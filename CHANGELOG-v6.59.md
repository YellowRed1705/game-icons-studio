# Game Icons Studio v6.59 — verified, self-replacing updates

## Self-updater and installation safety
- Confirms that the active Main.ps1 and updater module resolve to the same running installation before an update is prepared.
- Requires the upgrade archive to contain the application launcher, Main.ps1, SelfUpdate.ps1, GisUpdateInstaller.ps1 and core logger module.
- Confirms the packaged Main.ps1 version matches the GitHub release before the installer is started.
- Installs the updated self-updater and installer from the same SHA-256-verified release archive as the rest of the application runtime.
- Verifies the SHA-256 hash of every copied runtime file and checks the installed Main.ps1 version and updater entry points.
- Makes file installation and post-copy verification transactional: a failed copy or failed verification restores the previous runtime from UpdateBackups.
- Restarts the launcher from the canonical application root and confirms the resulting PowerShell process is running the expected Main.ps1 path.
- If launch verification fails, restores the previous runtime and attempts to restart it.
- Adds Windows regression checks for version extraction, required update payload and the self-update contract.

## Updating
- v6.58 users can update through Home → Check for updates → Install update.
- No manual archive extraction or manual replacement of application/updater files is needed.
- The updater itself is included in each upgrade package and is replaced as part of the normal update transaction.
