# Raycast Integration for MacWebcamController

## Quick Setup

1. Open **Raycast → Settings → Extensions → Script Commands**.
2. Click **Add Directories** and choose this `Integrations/Raycast` folder — or export a personalized pack containing dedicated one-click scripts for all of your saved presets via **MacWebcamController → Settings → Automation & Integrations → Export Raycast Script Pack…**.
3. Optionally install the bundled `mwc` CLI (`Settings → Automation & Integrations`) for instant local IPC responses and structured output. If `mwc` is not installed yet, the scripts automatically fall back to `open -g "macwebcamcontroller://..."`.

## Quicklinks

You can also add Raycast Quicklinks using `macwebcamcontroller://` URLs:
- `macwebcamcontroller://preset/apply?name=Meeting`
- `macwebcamcontroller://preset/cycle?favorites=true`
- `macwebcamcontroller://auto-lock`
- `macwebcamcontroller://reset`
