# Game Icons Studio v6.58 — reliable administrator results and self-update recovery

## Protected shortcut updates
- Fixes the PowerShell array return contract in the shared elevated worker. Per-shortcut results are now returned as flat objects, so Control, Thronebreaker and other protected GOG/Steam/Epic Shell Links can be matched back to their original items.
- Applies the same flat result handling to Undo / Restore.
- Adds tests for one and multiple worker results and for the final path-to-result mapping, without displaying UAC in CI.
- Actual worker exception details continue to flow into the failed-item report instead of being replaced by a generic message.

## Self-update installation root
- Main.ps1 passes the data directory (app/data); the self-update installer now resolves and uses the actual application root (the folder containing Game Icons Studio.bat).
- New updates are installed beside the top-level launcher, not inside a second data folder.
- Self-update logs and runtime update backups are stored under data/Logs and data/UpdateBackups.

## Recover installations created by v6.57
- Detects a nested app/data/data layout created by the v6.57 updater.
- On first launch from the correct top-level v6.58 installation, merges missing Icons, Cache, Logs, Backups and UpdateBackups files into the canonical data folder.
- Copies known settings JSON files when missing; if the nested copy is newer, preserves the current settings in UpdateBackups before replacing it.
- Leaves the old nested data folder untouched as a safety copy. A migration marker prevents repeating the migration on every launch.

## One-time installation note
- The v6.57 in-app updater has the root-path bug being fixed here, so do not use it to install v6.58.
- Close Game Icons Studio, extract Game-Icons-Studio-v6.58-Upgrade.zip into the top-level folder that contains the original Game Icons Studio.bat, overwrite runtime files, then launch that top-level BAT. The first start performs the data recovery.
- Keep the old data/data folder until the icons, settings and restore points have been verified.