<p align="center">
  <img src="preview.png" alt="Omafx panel: the loaded AutoEQ headphone correction, its equalizer curve and the preset list" width="400">
</p>

<h1 align="center">Omafx</h1>

<p align="center">
  <a href="https://github.com/wwmm/easyeffects">EasyEffects</a> in the <a href="https://omarchy.org">Omarchy</a> bar:
  presets, bypass, an exact equalizer curve and one-click headphone correction from AutoEQ.
</p>

## Why Omafx

- **Correct your headphones in two keystrokes.** Type your model, pick a measurement, and Omafx builds
  and loads an EasyEffects preset from [AutoEQ](https://github.com/jaakkopasanen/AutoEq)'s published
  correction (filters and preamp, in EasyEffects' APO filter mode).
- **An equalizer curve you can trust.** The curve is the real response of every band (bell and shelf
  filters as EasyEffects runs them), with the handles sitting on the sound you hear. Drag a band, scroll
  it in 0.5 dB steps, or edit it from the keyboard.
- **Know where the sound goes.** The panel shows the device EasyEffects plays through, and notices when
  the system default is set to EasyEffects' own virtual device.
- **Never lose a preset.** Edits are atomic, the first one keeps the original as a backup, deletes go
  to the trash, and nothing changes on your system unless you click it.
- **Native to Omarchy.** Built from the shell's own components, it follows your theme live and works
  entirely from the keyboard.

## Screenshots

| AutoEQ search | Delete and rename in place |
|---|---|
| <img src="docs/screenshots/autoeq-search.png" alt="AutoEQ search results for HD 600, by measurement source" width="360"> | <img src="docs/screenshots/delete-confirm.png" alt="Inline confirmation to move a preset to the trash" width="360"><br><img src="docs/screenshots/rename.png" alt="A preset name being edited in its row" width="360"> |

<p align="center">
  <img src="docs/screenshots/virtual-device.png" alt="Notice that the system output is EasyEffects' virtual device, with a button to use the real device" width="360">
</p>

## Features

- **Bar icon** for effects on, bypassed, or EasyEffects stopped; the tooltip lists the loaded presets.
  Middle-click toggles bypass, right-click opens EasyEffects, the wheel steps through output presets
  (favorites first).
- **Presets** for output and input, kept separate as in EasyEffects: load, star, create, save a copy,
  rename in place (double-click or `r`), delete from the row (to the trash, with its backup and
  autoload rules), or import EasyEffects preset files. A link mark shows the preset this device
  auto-loads.
- **Headphone correction (AutoEQ)** with results ranked by trusted measurement sources; applying the
  same correction again loads it instead of duplicating it.
- **Equalizer** with live readout ("125 Hz +3 dB"), reset to flat, its own on/off switch, and a quiet
  curve when edits would not be heard.
- **Effects chain**: turn each effect of the loaded preset on or off.
- **Auto-load on this device**, using EasyEffects' own autoload, so presets follow your headphones,
  speakers or microphone.
- **Start EasyEffects** in the background from the panel when it is not running.
- **Keybindings** through IPC.

## Requirements

- Omarchy 4.5 or newer.
- EasyEffects 8: install the `easyeffects` package (Omarchy menu: Install › Package).
- Tools Omafx calls, all present on a standard Omarchy install: `jq`, `curl`, `python3`, PipeWire's
  `pactl`, `pw-link` and `pw-metadata`, `gio` (GLib), `notify-send` (libnotify) and Omarchy's
  `omarchy-file-select`.

### Network access

The only network access is the AutoEQ search. When you search, Omafx downloads AutoEQ's index (about
1 MB) and, when you pick a result, that headphone's correction file, both over HTTPS from
`raw.githubusercontent.com/jaakkopasanen/AutoEq` only, with timeouts, size limits and no redirects. Only
paths listed in that index are ever requested. The index is cached for a week in `~/.cache/omafx`.
Nothing is sent anywhere else, and nothing runs in the background.

### What Omafx changes on your system

- EasyEffects presets in `~/.local/share/easyeffects/{output,input}`: only when you edit, create,
  rename, import or delete one. The first edit of a preset keeps the original next to it as
  `<name>.json.bak`.
- EasyEffects autoload rules in `~/.local/share/easyeffects/autoload/`: only when you switch
  "Auto-load on this device".
- The system default audio device: only when you click the "Use <device>" button.
- Your favorites and widget settings, stored by Omarchy in `~/.config/omarchy/shell.json`.

## How EasyEffects routes audio

You do not pick EasyEffects as your output. Keep your **real** devices (headphones, speakers,
microphone) as the system output and input in Omarchy's Audio panel. While EasyEffects runs, it moves
every app's sound through its effects by itself and plays the result on the system output; switch the
system output and it follows.

Easy Effects Sink and Easy Effects Source, which also appear in the Audio panel, are its internal
virtual devices. Choosing them as the system default still works, but the Audio panel's volume then
drives the virtual device and hides where the sound really goes. Omafx shows the real device
("Playing through …") and offers a button to switch back to it.

## Install

```bash
omarchy plugin add https://github.com/ryanbromati/omafx --enable
```

Or add the URL from the Plugin Manager in the bar. Settings (wheel behaviour, notifications, preset
name in the bar) are in the widget's settings in Omarchy.

## Update

```bash
omarchy plugin update io.github.ryanbromati.omafx
```

Upgrading from 0.5 or earlier, when the plugin id was `ryanbromati.omafx`: remove the old one first
(`omarchy plugin remove ryanbromati.omafx`), then install as above. Your presets are not affected.

## Remove

```bash
omarchy plugin remove io.github.ryanbromati.omafx
```

This removes the widget and its settings. Your EasyEffects presets and autoload rules stay where they
are, because they belong to EasyEffects. To also drop the cached AutoEQ index, delete `~/.cache/omafx`.

## Keyboard

In the panel, one cursor walks presets → equalizer → search → effects → auto-load.

| Key | Action |
|---|---|
| `j` / `k` (arrows) | Move the cursor |
| `h` / `l` | Switch Output/Input; on the equalizer, pick a band |
| `Enter` / `Space` | Load the preset, apply the AutoEQ result, toggle the effect or auto-load; on the equalizer, start or stop editing bands |
| `j` / `k` on a band | Gain −/+ 0.5 dB |
| `0` on a band | Reset the band to 0 dB |
| `/` | Search headphones (AutoEQ); `Enter` applies the first result, `Down` goes to the results, `Esc` clears |
| `r` | Rename the preset under the cursor (`Enter` or clicking elsewhere saves, `Esc` cancels) |
| `f` | Star the preset under the cursor |
| `Delete` / `x` | Delete the preset under the cursor (`Enter` confirms, `Esc` cancels) |
| `b` | Toggle bypass |
| `Esc` | Release the band, cancel, or close |

### Keybindings

```bash
omarchy-shell io.github.ryanbromati.omafx toggle        # open/close the panel
omarchy-shell io.github.ryanbromati.omafx next          # next output preset
omarchy-shell io.github.ryanbromati.omafx prev          # previous output preset
omarchy-shell io.github.ryanbromati.omafx set "Music"   # load an output preset by name
omarchy-shell io.github.ryanbromati.omafx bypassToggle  # effects on/off
```

In `~/.config/hypr/bindings.lua`:

```lua
o.bind("SUPER + ALT + E", "EasyEffects bypass", "omarchy-shell io.github.ryanbromati.omafx bypassToggle")
o.bind("SUPER + ALT + bracketright", "Next audio preset", "omarchy-shell io.github.ryanbromati.omafx next")
```

## How it works

`bin/omafx` wraps EasyEffects and its preset files and prints JSON; the QML widget only parses it.
Presets load through EasyEffects' local server (`$XDG_RUNTIME_DIR/EasyEffectsServer`), which takes the
pipeline, so loading an output preset never touches the input one; the EasyEffects command line is the
fallback. Presets are listed from disk, so the list works even while EasyEffects is stopped.
Every process whose output the panel reads goes through `bin/omafx-guard`, which gives it a deadline
and a hard output limit, so a stuck or noisy helper can never pile up processes or grow the shell's
memory; a slow call is skipped on the next refresh instead of stacking up. The only other processes
are fire-and-forget launches of the EasyEffects window and of a notification.
Requirements, design and roadmap: [docs/SPEC.md](docs/SPEC.md).

### Known limitations

- Only when the local server is unavailable, the command-line fallback loads both pipelines if an
  output and an input preset share a name.
- Imported presets that use convolver impulse files need those files in EasyEffects; the panel lists
  the missing ones after an import.
- The curve draws bell and shelf filters exactly; pass and notch filters are not drawn, though the
  values written to the preset are exact.

## Development

From a checkout of this repository:

```bash
ln -sfn "$PWD" ~/.config/omarchy/plugins/io.github.ryanbromati.omafx
omarchy-shell shell rescanPlugins && omarchy plugin enable io.github.ryanbromati.omafx

mise install                 # bats + shellcheck
bats test/                   # backend tests (stubbed EasyEffects, PipeWire and AutoEQ)
node --test test/*.test.js   # Model.js tests
shellcheck bin/omafx
omarchy plugin validate .
```

Saving a QML file reloads the plugin in the running shell. Changes to `qml/Model.js` are cached by the
QML engine: run `omarchy restart shell` to pick them up.

## Credits

- [EasyEffects](https://github.com/wwmm/easyeffects) by Wellington Wallace and contributors.
- [AutoEQ](https://github.com/jaakkopasanen/AutoEq) by Jaakko Pasanen (MIT), and the measurements it
  builds on from oratory1990, crinacle, Rtings, Innerfidelity and others.
- [Omarchy](https://omarchy.org) and its shell components.

## License

[MIT](LICENSE)
