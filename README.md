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
- **Presets** for output and input, kept separate as in EasyEffects (an output and an input preset
  may share a name): click to load, star favorites, create a new preset, save a copy, delete one (it
  goes to the trash, with its backup and autoload rules), or **import** EasyEffects preset files.
- **Global bypass** switch (also middle-click on the icon).
- **Equalizer curve**: drag a band to change its gain, wheel over it for 0.5 dB steps, double-click
  to reset it; quick shapes (Flat, Bass, Vocal, Treble, Loudness) set every band at once. The
  equalizer's switch sits beside its title, and the curve dims with a hint whenever edits would not
  be heard (equalizer off or effects bypassed). Presets without an equalizer get a 10-band one.
- **Effects chain**: turn each effect of the loaded preset on or off.
- **Autoload per device**: link the loaded preset to the current headphones/speakers/mic using
  EasyEffects' own autoload, so it switches by itself when the device changes.
- **Start EasyEffects** in the background from the panel when it is not running.
- Keybindings through IPC; English interface.

## Requirements

- Omarchy 4.5 or newer
- EasyEffects 8 (`omarchy pkg add easyeffects`)
- `jq` and `pactl` (both present on a stock Omarchy install)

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

In the panel: `j`/`k` or arrows move through presets, `Enter` loads, `h`/`l` switch Output/Input,
`f` stars the preset under the cursor, `Delete` or `x` asks to delete it (`Enter` confirms, `Esc`
cancels), `b` toggles bypass, `Esc` closes.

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
