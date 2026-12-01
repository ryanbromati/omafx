# Omafx

[EasyEffects](https://github.com/wwmm/easyeffects) in the [Omarchy](https://omarchy.org) bar.
Switch presets, bypass effects, shape the equalizer, toggle effects and link presets to
devices without opening the EasyEffects window. Follows the active Omarchy theme and
language live.

![Omafx panel](preview.png)

Requirements, design and roadmap: [docs/SPEC.md](docs/SPEC.md).

## Features

- **Bar icon** showing whether effects are on, bypassed, or EasyEffects is stopped; tooltip with the
  loaded output and input presets.
- **The loaded preset up front**: the panel's title is the preset playing now, with the global
  bypass switch beside it (also middle-click on the icon).
- **Presets** for output and input, kept separate as in EasyEffects (an output and an input preset
  may share a name): click to load, double-click to rename, star favorites, create a new preset,
  save a copy, delete one from its row (it goes to the trash, with its backup and autoload rules), or
  **import**
  EasyEffects preset files. A link mark shows which preset this device auto-loads.
- **Headphone correction (AutoEQ)**: search your headphone model and Omafx builds an output preset
  from [AutoEQ](https://github.com/jaakkopasanen/AutoEq)'s published correction for it (filters and
  preamp, in EasyEffects' APO filter mode) and loads it. The index (about 1 MB) is downloaded from
  AutoEQ's GitHub repository when you first search and refreshed weekly; nothing else is fetched,
  and only paths listed in that index are ever requested.
- **Equalizer curve**: drag a band to change its gain, wheel over it for 0.5 dB steps,
  double-click to reset it, or reset every band at once. The header shows the band under the
  pointer ("125 Hz +3 dB"); the equalizer's switch sits beside its title, and the curve turns
  quiet when edits would not be heard (equalizer off or effects bypassed). Shelves are drawn as
  shelves. Presets without an equalizer get a 10-band one.
- **Effects chain**: turn each other effect of the loaded preset on or off.
- **Auto-load on this device**: link the loaded preset to the current headphones/speakers/mic using
  EasyEffects' own autoload, so it switches by itself when the device changes.
- **Start EasyEffects** in the background from the panel when it is not running.
- Keybindings through IPC; English interface.

## Requirements

- Omarchy 4.5 or newer
- EasyEffects 8 (`omarchy pkg add easyeffects`)
- `jq` and `pactl` (both present on a stock Omarchy install)

## How EasyEffects routes audio

You do not pick EasyEffects as your output. Keep your **real** devices (headphones, speakers,
microphone) as the system output and input in Omarchy's Audio panel. While EasyEffects runs, it
moves every app's sound through its effects by itself and plays the result on the system output;
switch the system output and it follows.

Easy Effects Sink and Easy Effects Source, which also show up in the Audio panel, are its internal
virtual devices. Selecting them as the system default still works (EasyEffects keeps playing to
the last real device), but the Audio panel's volume then drives the virtual device and hides where
the sound really goes. Omafx shows the real device ("Playing through …") and, when the system
default is a virtual one, offers a button to switch back to the real device.

## Install

```bash
omarchy plugin add https://github.com/ryanbromati/omafx --enable
```

Or open the Plugin Manager in the bar and add the URL there. Settings (wheel behaviour,
notifications, preset name in the bar) are in the widget's settings in Omarchy.

## Usage

| Action | Result |
|---|---|
| Click | Open the panel |
| Middle-click | Toggle bypass |
| Right-click | Open the EasyEffects window |
| Wheel | Next / previous output preset (favorites first) |

In the panel, one cursor walks presets → equalizer → search → effects → auto-load:

| Key | Action |
|---|---|
| `j` / `k` (arrows) | Move the cursor |
| `h` / `l` | Switch Output/Input; on the equalizer, pick a band |
| `Enter` / `Space` | Load the preset, apply the AutoEQ result, toggle the effect or auto-load; on the equalizer, start or stop editing bands |
| `j` / `k` on a band | Gain −/+ 0.5 dB |
| `0` on a band | Reset the band to 0 dB |
| `/` | Search headphones (AutoEQ); `Enter` applies the first result, `Down` goes to the results, `Esc` clears |
| `r` | Rename the preset under the cursor (`Enter` saves, `Esc` cancels); double-click does the same |
| `f` | Star the preset under the cursor |
| `Delete` / `x` | Delete the preset under the cursor (`Enter` confirms, `Esc` cancels) |
| `b` | Toggle bypass |
| `Esc` | Release the band, cancel, or close |

### Keybindings

```bash
omarchy-shell ryanbromati.omafx toggle        # open/close the panel
omarchy-shell ryanbromati.omafx next          # next output preset
omarchy-shell ryanbromati.omafx prev          # previous output preset
omarchy-shell ryanbromati.omafx set "Music"   # load an output preset by name
omarchy-shell ryanbromati.omafx bypassToggle  # effects on/off
```

In `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + ALT + E", "EasyEffects bypass", "omarchy-shell ryanbromati.omafx bypassToggle")
o.bind("SUPER + ALT + bracketright", "Next audio preset", "omarchy-shell ryanbromati.omafx next")
```

## How it works

`bin/omafx` wraps EasyEffects and its preset files and prints JSON; the QML widget only parses it.
Presets are loaded through EasyEffects' local server (`$XDG_RUNTIME_DIR/EasyEffectsServer`), which
takes the pipeline, so loading an output preset never touches the input one; the CLI is the fallback.
Presets are listed from `~/.local/share/easyeffects/{output,input}`, so the list works even while
EasyEffects is stopped. Equalizer and effect edits are written to the preset file atomically and the preset is reloaded
when it is the active one. The first edit keeps the untouched preset as `<name>.json.bak`; later
edits never overwrite that backup, so restoring it (`mv Music.json.bak Music.json`) always brings
back the original. With split channels, the right channel keeps its own bands and moves by the
same amount as the left.

Known limitations:

- Only when the local server is unavailable, the CLI fallback (`easyeffects -l <name>`) loads both
  pipelines if an output and an input preset share a name.
- Imported presets that use convolver impulse files need those files in EasyEffects; the panel
  lists the missing ones after an import.
- The curve draws every band as a peaking (bell) filter, so shelves and pass filters are only
  approximated; the values written to the preset are exact.

## Development

```bash
git clone git@github.com:ryanbromati/omafx.git ~/Projects/apps/omafx
ln -sfn ~/Projects/apps/omafx ~/.config/omarchy/plugins/ryanbromati.omafx
omarchy-shell shell rescanPlugins && omarchy plugin enable ryanbromati.omafx

mise install                 # bats + shellcheck
bats test/                   # backend tests (stubbed EasyEffects and pactl)
node --test test/*.test.js   # Model.js tests
shellcheck bin/omafx
omarchy plugin validate .
```

Saving a QML file reloads the plugin in the running shell. Changes to `qml/Model.js` are cached
by the QML engine: run `omarchy restart shell` to pick them up.

## License

MIT
