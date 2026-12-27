# Elgato Stream Deck Integration for MacWebcamController

MacWebcamController works with every Elgato Stream Deck (Mini, MK.2, XL, +, Pedal, and Mobile) without requiring third-party plugins or cloud accounts.

## 1. Zero-Setup Method: Built-in "System → Website" Action

1. Drag **System → Website** onto any Stream Deck key.
2. Paste a `macwebcamcontroller://` URL into the URL field (for any saved preset, open its `…` menu in MacWebcamController and click **Copy Automation URL**).
3. Pressing the key applies the setting silently in the background without stealing focus from Teams, Zoom, or OBS.

### Useful URLs
- Apply preset: `macwebcamcontroller://preset/apply?name=Meeting`
- Cycle favorite presets: `macwebcamcontroller://preset/cycle?favorites=true`
- Auto Adjust & Lock: `macwebcamcontroller://auto-lock`
- Toggle Auto Exposure: `macwebcamcontroller://auto?mode=exposure&state=toggle`
- Toggle Auto White Balance: `macwebcamcontroller://auto?mode=white-balance&state=toggle`
- Toggle Auto Focus: `macwebcamcontroller://auto?mode=focus&state=toggle`
- Step Brightness: `macwebcamcontroller://control/set?control=brightness&delta=10` / `delta=-10`
- Reset all controls: `macwebcamcontroller://reset`
- Undo the last change with `macwebcamcontroller://undo`
- Redo the last undone change with `macwebcamcontroller://redo`

## 2. Exportable Stream Deck Helper Pack

Open **MacWebcamController → Settings → Automation & Integrations** (`⇧⌘A`) and click **Export Stream Deck Helper Pack…**.

This exports:
- Dedicated executable `.sh` launcher scripts for each of your saved presets and core actions (ready to assign to **System → Open**).
- A personalized `STREAM_DECK_SETUP.md` cheat sheet listing every preset's URL and `mwc` CLI command.

## 3. Stream Deck+ Rotary Dials

Install the bundled `mwc` CLI from **Settings → Automation & Integrations** and bind dial turns to relative adjustments:

```bash
# Brightness dial
mwc set brightness +5
mwc set brightness -5

# Exposure dial
mwc set exposure +10 --disable-auto
mwc set exposure -10 --disable-auto

# White Balance dial
mwc set white-balance +100 --disable-auto
mwc set white-balance -100 --disable-auto

# Focus dial
mwc set focus +5 --disable-auto
mwc set focus -5 --disable-auto
```

## 4. Apple Shortcuts Plugin

If you use the Stream Deck Apple Shortcuts plugin, all 12 native MacWebcamController App Intents are available directly inside Shortcuts.
