# Game Icons Studio v6.50 — customizable country flag badges

## Flag Badges

- Adds a dedicated **Flag Badges** action to the Home screen. Scan a folder of existing Windows game shortcuts and select exactly which icons should receive a country badge.
- Adds 20 bundled country flags: Türkiye, United States, United Kingdom, Germany, France, Italy, Spain, Portugal, Japan, China, Ukraine, Poland, Netherlands, Brazil, Canada, India, Australia, South Korea, Ireland and Switzerland.
- Adds a separate country selector for every shortcut, so one batch can use different flags on different games.
- Adds customizable badge shape (circle, rounded square, square or pill), corner position, size, opacity, edge inset, outline width, outline colour and soft shadow.
- Matches the supplied Claude BAT defaults: circular Turkish flag, bottom-right corner, 15.5% size, 66% opacity, 5% inset, thin white outline and soft shadow.
- Bundles flag artwork as locally rendered vector-style shapes. Flag rendering does not depend on external downloads, emoji fonts, or network services.
- Saves a clean source copy of each shortcut icon under `Cache/FlagBadgeSources`. Re-editing a badge always starts from the saved original artwork instead of stacking another badge layer.
- Builds real multi-size Windows ICO files through the shared icon pipeline. Flag updates and badge removal use the existing Restore Point / Undo transaction workflow.
- Keeps the change limited to shortcut icons. Installed game files, executable binaries, launch arguments and working directories remain untouched.

## Interface and preferences

- Adds the Flag Badges manager in the existing compact Home tools row.
- Remembers shared badge appearance settings in the current browser profile.
- Keeps the per-game country selection available while selecting and applying several shortcuts.
- Adds English, Turkish and Arabic labels for the new workflow.

## Compatibility fix

- Adds the `System.Drawing.Primitives` compile reference required by newer Windows PowerShell/.NET runner images when building the bundled flag renderer.

## Compatibility fix

- Adds an optional `System.Private.Windows.GdiPlus` reference for .NET 10 Windows runners while retaining Windows PowerShell 5.1 compatibility.

## Compatibility fix

- Adds the optional `System.Private.Windows.Core` reference used by the .NET 10 GDI+ implementation.

## Upgrade

- Full package: `Game-Icons-Studio-v6.50.zip`.
- Existing installation: extract `Game-Icons-Studio-v6.50-Upgrade.zip` over the current program folder.
- Existing settings, browser API key, artwork cache, icon files, history and restore points are not included in the upgrade archive and remain local.

## Validation

- Release automation checks browser JavaScript syntax and parses all PowerShell runtime and test scripts.
- Windows regression tests exercise all 20 bundled flag renderers and verify that a badge can be converted into a valid multi-size Windows ICO.
- Existing shortcut compatibility, restore and undo regression tests remain enabled.
