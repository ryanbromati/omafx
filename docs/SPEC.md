# Omafx specification

Omafx puts EasyEffects in the Omarchy bar so audio presets, bypass, the equalizer and per-device
presets are one click away, without opening the EasyEffects window.

- **Name:** Omafx (`oma` as in Omarchy's own tools + `fx` for effects)
- **Plugin id:** `io.github.ryanbromati.omafx`
- **Targets:** Omarchy 4.5+, EasyEffects 8.x (tested with 8.3.0)

## Functional requirements

| Id | Requirement | Status |
|---|---|---|
| FR01 | Bar icon shows effects on / bypassed / EasyEffects stopped; tooltip with loaded output and input presets | Done |
| FR02 | Click opens a keyboard-driven panel with Output and Input tabs | Done |
| FR03 | List output and input presets, highlight the loaded one, load with click or `Enter` | Done |
| FR04 | Global bypass switch (panel switch, middle-click, `b`, IPC) | Done |
| FR05 | Mouse wheel over the icon cycles output presets, favorites first (setting) | Done |
| FR06 | When EasyEffects is missing or stopped: install hint, "Start in background", "Open Easy Effects" | Done |
| FR07 | Link the loaded preset to the current device so it loads automatically (EasyEffects' native autoload) | Done |
| FR08 | Visual equalizer: response curve, drag band gain, wheel/double-click per band, reset to flat, add an EQ to presets without one (quick shapes replaced by AutoEQ in 0.5.0) | Done |
| FR09 | Effects chain of the loaded preset with an on/off switch per effect | Done |
| FR10 | Notification when the preset changes from the wheel or a keybinding (setting) | Done |
| FR11 | Settings: wheel behaviour, notifications, preset name in the bar (Omarchy's settings UI from the manifest schema); favorites from the panel | Done |
| FR12 | IPC for keybindings: `toggle`, `next`, `prev`, `set <name>`, `bypassToggle` | Done |
| FR13 | Create a preset and "Save as" a copy from the panel | Done |
| FR15 | Import EasyEffects preset files through the desktop file chooser; the pipeline comes from the file, names never overwrite, missing convolver impulses are reported | Done |
| FR16 | Output and input presets are independent, as in EasyEffects: the same name may exist in both, and loading one never loads the other | Done |
| FR18 | AutoEQ headphone correction: search the AutoEQ index (downloaded on demand from a fixed HTTPS source, cached a week) and build an output preset from a measurement's parametric correction; existing corrections load instead of duplicating | Done |
| FR20 | Rename a preset in place (double-click or `r`); its backup, autoload rules and favorite follow, and a loaded preset is reloaded under the new name | Done |
| FR21 | Show the device EasyEffects plays to / records from, and offer to point the system default back at it when it is EasyEffects' own virtual device | Done |
| FR19 | Panel layout: the loaded preset is the title, one cursor across presets, search, equalizer (band editing by keyboard), effects and auto-load; deletion from the preset row; scrollable content; live band readout in the EQ header | Done |
| FR17 | The equalizer shows its own on/off switch, and the curve turns quiet when edits would not be heard (equalizer off or effects bypassed), with an inline "Turn on" when bypassed | Done |
| FR14 | Delete a preset with inline confirmation (button, `Delete`/`x`); moves it and its `.bak` to the trash, drops its autoload rules and favorite | Done |

## Non-functional requirements

| Id | Requirement | How it is met |
|---|---|---|
| NFR01 | Never block or overload the shell | Every process whose output the panel reads runs through `bin/omafx-guard`: a deadline per call (5 s for reads, 15 s for actions, 45 s for AutoEQ) after which the command and its process group are stopped, a hard stdout cap (64 KiB to 1.5 MiB) and a 4 KiB stderr cap enforced before QML reads anything, and verdicts reported by stderr markers. The QML runner adds its own watchdog, calls back exactly once and always destroys the process. A timeout or overflow fails closed: the previous state is kept and `busy` clears. Refreshes poll every 10 s (3 s with the panel open), at most one call per resource (tab and preset included) at a time. Only the EasyEffects window and notifications are launched detached, with no output read |
| NFR02 | Safe with untrusted text | Every text sink is `Text.PlainText` (Omarchy's own components included); notification bodies are markup-escaped; preset names are validated and passed as arguments, never through a shell; preset files are size-capped; the only network access is AutoEQ: on demand, HTTPS to one fixed repository, timeouts and size caps, and only paths listed in its index |
| NFR03 | Never lose a user's preset | Atomic writes (temp file + rename); the first edit keeps the original as `.bak` and it is never overwritten; split-channel presets keep their right-channel offsets; band order and filter types are preserved |
| NFR04 | Native look that follows the theme | Only `qs.Ui` components, `bar.foreground` and `Commons.Color`; the EQ canvas repaints when theme colours change; motion via the kit |
| NFR05 | Consistent strings | English strings in one catalog (`i18n/en.json`) through `Commons.Translations`; numbers through `I18n.formatNumber` |
| NFR06 | Compatible and honest about EasyEffects | Uses the CLI under `LC_ALL=C`; lists presets from disk so it works while EasyEffects is stopped; never reads `~/.config/easyeffects/db` (only written on quit) |
| NFR07 | Tested | `bats` for the backend with stubbed `easyeffects`, `pactl` and `pw-metadata`; `node --test` for the pure model; `shellcheck`; `omarchy plugin validate` |
| NFR08 | Publishable | MIT licence, README with screenshot, `preview.png`, valid manifest with settings schema |

## Design

```
manifest.json            one bar-widget kind, settings schema
qml/Widget.qml           Panel root: bar icon, KeyboardPanel, IPC, state, actions
qml/EqCurve.qml          equalizer curve and draggable band handles (Canvas)
qml/Model.js             pure parsing, EQ math, AutoEQ helpers (runs under node for tests)
bin/omafx                JSON backend over the EasyEffects CLI and preset files
i18n/en.json             strings
test/                    bats + node tests, stubs and fixtures
```

The widget follows the shape of Omarchy's built-in `omarchy.power` panel: a single `Panel` root that
owns its `BarIconButton`, its `KeyboardPanel` and its own `ShellIpc` handler (`manageIpc: false`) so
it can expose extra methods. Settings come from `setting()` and are saved with
`bar.shell.updateEntryInline`.

`bin/omafx` keeps the QML free of EasyEffects details. Every command prints one JSON document;
errors print `{"error": …}` on stderr with a non-zero exit.

| Command | Purpose |
|---|---|
| `status` | installed, running, bypass, loaded output/input preset |
| `list` | preset names per pipeline, plus names present in both |
| `load <type> <name>` | load a preset |
| `bypass on\|off\|toggle\|status` | global bypass |
| `read <type> <name>` | preset JSON |
| `set-eq <type> <name> <json>` | write equalizer bands, reload if active |
| `set-effect <type> <name> <id> on\|off` | enable or disable one effect |
| `create <type> <name>` / `save-as <type> <src> <dst>` | new preset / copy |
| `delete <type> <name>` | move preset and backup to the trash, remove its autoload rules |
| `rename <type> <old> <new>` | rename preset, backup and autoload rules; reload if loaded |
| `device use <type>` | set the system default to the real device EasyEffects uses |
| `import <file>...` | copy preset files in, validated all-or-nothing; type from the file, unique names |
| `autoeq search <words>` / `autoeq apply <path>` | search the cached AutoEQ index; build and load an output preset from one result |
| `device <type>` | current real device (node name, description, route) |
| `autoload list\|set\|clear <type> [name]` | EasyEffects autoload files |
| `start` | start EasyEffects in service mode |

### EasyEffects facts the design relies on (verified on 8.3.0)

- `-b 3` prints `1` when bypass is on (effects off) and `2` when effects are active.
- `-s` prints the last loaded input and output presets; `-l <name>` loads a preset into every
  pipeline that has a preset with that name.
- The local server `$XDG_RUNTIME_DIR/EasyEffectsServer` takes one command per line;
  `load_preset:<input|output>:<name>` (name of 1 to 100 characters) loads into that pipeline only.
  It also answers `get_property` / takes `set_property` for plugin values (e.g.
  `equalizer:0:left:band0Gain`), which a later version can use for live EQ edits.
- Rewriting a preset file and loading it again applies the new values.
- Autoload files live in `~/.local/share/easyeffects/autoload/{output,input}/` and are named
  `<node name>:<route description>.json` with `/` replaced by `_`; the JSON holds `device`,
  `device-description`, `device-profile` (the route description) and `preset-name`.
- EasyEffects may make its virtual source the default; the real device is the
  `default.configured.audio.*` entry of PipeWire's default metadata.

## Roadmap

Released as 0.1.x with every requirement above. Ideas for later versions:

- Per-application presets (Spotify → "Music", Discord → "Voice") from PipeWire stream names.
- Live level meter in the panel.
- Live EQ edits through the local server (`set_property`), without reloading the preset.
- Keep the bar tooltip and label from showing a preset whose file was deleted.
- Translate effect names if other languages return.
- Detect when EasyEffects' "process all apps" setting is off and apps bypass it.
- AutoEQ results rank by name, then by trusted source (oratory1990, crinacle, Rtings, Innerfidelity)
  among the same headphone; consider ranking by source first if users ask for it.
- Edit band frequency and Q, not only gain; draw shelves and pass filters exactly.
- A/B compare two presets while a key is held.
- Import community headphone corrections (AutoEQ) with validation and no downloaded code.
- Presets by time of day or focus mode; hook into `omarchy theme set`.
- Entry in the Omarchy menu: Audio › Preset.
- More languages.

## Publishing

1. Accept GitHub's SSH host key once in a terminal (`ssh -T git@github.com`, compare the fingerprint
   with GitHub's published one), then push to `git@github.com:ryanbromati/omafx.git`. If the remote
   already has commits (README/LICENSE created on GitHub), fetch and rebase; never force-push.
2. Tag the release (`v0.1.x`) and create a GitHub release.
3. Submit through the marketplace issue form:
   https://github.com/omacom/omarchy-plugin-marketplace/issues/new?template=submit-plugin.yml
   (public repo, valid root `manifest.json`, README and licence; category and one to three tags;
   automated validation of the exact commit, then maintainer approval). Read the repository's
   `SUBMISSION.md` and `SECURITY.md` first.
