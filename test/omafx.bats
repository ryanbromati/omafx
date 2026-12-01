#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  ROOT="$BATS_TEST_DIRNAME/.."
  export OMAFX_DATA_DIR="$BATS_TEST_TMPDIR/data"
  export OMAFX_STUB_STATE="$BATS_TEST_TMPDIR/state"
  export OMAFX_EE_BIN="$BATS_TEST_DIRNAME/stubs/easyeffects"
  export OMAFX_PACTL="$BATS_TEST_DIRNAME/stubs/pactl"
  export OMAFX_PWMETA="$BATS_TEST_DIRNAME/stubs/pw-metadata"
  export OMAFX_PWLINK="$BATS_TEST_DIRNAME/stubs/pw-link"
  export OMAFX_TRASH=none
  export OMAFX_EE_SOCKET=none
  export OMAFX_CACHE_DIR="$BATS_TEST_TMPDIR/cache"
  export OMAFX_AUTOEQ_BASE="file://$BATS_TEST_DIRNAME/fixtures-autoeq"
  export OMAFX_ASSUME_RUNNING=1
  cp -r "$BATS_TEST_DIRNAME/fixtures" "$OMAFX_DATA_DIR"
  printf 'bypass=2\n' > "$OMAFX_STUB_STATE"
  omafx() { "$ROOT/bin/omafx" "$@"; }
}

@test "list returns both pipelines" {
  run omafx list
  [ "$status" -eq 0 ]
  [ "$(jq -c . <<<"$output")" = '{"output":["<img src=x>","Music"],"input":["Music","Voice"]}' ]
}

@test "list ignores .bak files and symlinks" {
  touch "$OMAFX_DATA_DIR/output/Music.json.bak"
  ln -s /etc/passwd "$OMAFX_DATA_DIR/output/evil.json"
  run omafx list
  [ "$(jq -c .output <<<"$output")" = '["<img src=x>","Music"]' ]
}

@test "status maps bypass 2 to effects active" {
  run omafx status
  [ "$status" -eq 0 ]
  [ "$(jq -c '{installed, running, bypass}' <<<"$output")" = '{"installed":true,"running":true,"bypass":false}' ]
}

@test "status when EasyEffects is not running" {
  OMAFX_ASSUME_RUNNING=0 run omafx status
  [ "$(jq -c '{running, bypass}' <<<"$output")" = '{"running":false,"bypass":null}' ]
}

@test "load passes the name and reports it" {
  run omafx load input Voice
  [ "$status" -eq 0 ]
  [ "$(jq -r .input <<<"$output")" = "Voice" ]
}

@test "markup-shaped preset names round-trip as plain data" {
  run omafx load output '<img src=x>'
  [ "$status" -eq 0 ]
  [ "$(jq -r .output <<<"$output")" = "<img src=x>" ]
}

@test "unsafe names are rejected before reaching the CLI" {
  for name in ../etc/passwd -l --quit .hidden "a/b" ""; do
    run omafx load output "$name"
    [ "$status" -ne 0 ]
  done
  ! grep -q -- "-l " "$OMAFX_STUB_STATE.log" 2>/dev/null
}

@test "missing preset and bad type fail" {
  run omafx load output Nope
  [ "$status" -ne 0 ]
  run omafx load sideways Music
  [ "$status" -ne 0 ]
}

@test "bypass on, off and toggle" {
  run omafx bypass on
  [ "$(jq .bypass <<<"$output")" = true ]
  run omafx bypass toggle
  [ "$(jq .bypass <<<"$output")" = false ]
  run omafx bypass maybe
  [ "$status" -ne 0 ]
}

@test "set-eq writes both channels, keeps band fields and a backup" {
  run omafx set-eq output Music '[{"frequency":60,"gain":3},{"frequency":250,"gain":-1.5,"q":0.7}]'
  [ "$status" -eq 0 ]
  eq=$(jq -c '.output["equalizer#0"]' "$OMAFX_DATA_DIR/output/Music.json")
  [ "$(jq '."num-bands"' <<<"$eq")" = 2 ]
  [ "$(jq -c '[.left[] | .gain]' <<<"$eq")" = '[3,-1.5]' ]
  [ "$(jq -c '[.right[] | .gain]' <<<"$eq")" = '[3,-1.5]' ]
  [ "$(jq -r '.left.band0.type' <<<"$eq")" = "Bell" ]
  [ "$(jq '.left.band1.q' <<<"$eq")" = 0.7 ]
  [ -f "$OMAFX_DATA_DIR/output/Music.json.bak" ]
}

@test "set-eq reloads the preset only when it is the active one" {
  omafx set-eq output Music '[{"frequency":60,"gain":1}]' >/dev/null
  ! grep -q "^-l Music" "$OMAFX_STUB_STATE.log" 2>/dev/null
  omafx load output Music >/dev/null
  : > "$OMAFX_STUB_STATE.log"
  omafx set-eq output Music '[{"frequency":60,"gain":2}]' >/dev/null
  grep -q "^-l Music" "$OMAFX_STUB_STATE.log"
}

@test "set-eq adds an equalizer to a preset without one" {
  run omafx set-eq input Voice '[{"frequency":1000,"gain":2}]'
  [ "$status" -eq 0 ]
  [ "$(jq -c '.input.plugins_order' "$OMAFX_DATA_DIR/input/Voice.json")" = '["rnnoise#0","equalizer#0"]' ]
}

@test "set-eq rejects out-of-range or malformed bands" {
  for bands in '[]' '[{"frequency":5,"gain":0}]' '[{"frequency":100,"gain":99}]' '{"a":1}' 'nope'; do
    run omafx set-eq output Music "$bands"
    [ "$status" -ne 0 ]
  done
}

@test "set-effect toggles a plugin's bypass flag" {
  run omafx set-effect input Voice 'rnnoise#0' off
  [ "$(jq '.input["rnnoise#0"].bypass' <<<"$output")" = true ]
  run omafx set-effect input Voice 'rnnoise#0' on
  [ "$(jq '.input["rnnoise#0"].bypass' <<<"$output")" = false ]
  run omafx set-effect input Voice 'compressor#0' on
  [ "$status" -ne 0 ]
  run omafx set-effect input Voice 'x;rm' on
  [ "$status" -ne 0 ]
}

@test "save-as copies and refuses to overwrite" {
  run omafx save-as output Music "Music 2"
  [ "$status" -eq 0 ]
  [ -f "$OMAFX_DATA_DIR/output/Music 2.json" ]
  run omafx save-as output Music "Music 2"
  [ "$status" -ne 0 ]
}

@test "device reports node name and active route description" {
  run omafx device output
  [ "$(jq -c . <<<"$output")" = '{"name":"alsa_output.usb-Fake.analog-stereo","description":"Fake DAC","route":"Analog/Line Out","systemDefault":"alsa_output.usb-Fake.analog-stereo"}' ]
}

@test "autoload set writes the EasyEffects file format, clear removes it" {
  run omafx autoload set output Music
  [ "$status" -eq 0 ]
  file="$OMAFX_DATA_DIR/autoload/output/alsa_output.usb-Fake.analog-stereo:Analog_Line Out.json"
  [ -f "$file" ]
  [ "$(jq -c . "$file")" = '{"device":"alsa_output.usb-Fake.analog-stereo","device-description":"Fake DAC","device-profile":"Analog/Line Out","preset-name":"Music"}' ]
  [ "$(jq -r '.[0].preset' <<<"$output")" = "Music" ]
  run omafx autoload clear output
  [ ! -f "$file" ]
  [ "$output" = "[]" ]
}

@test "create makes a loadable preset with a flat 10-band equalizer" {
  run omafx create output "Fresh"
  [ "$status" -eq 0 ]
  file="$OMAFX_DATA_DIR/output/Fresh.json"
  [ "$(jq -c '.output.plugins_order' "$file")" = '["equalizer#0"]' ]
  [ "$(jq '.output["equalizer#0"]."num-bands"' "$file")" = 10 ]
  [ "$(jq '[.output["equalizer#0"].left[] | .gain] | add' "$file")" = 0 ]
  run omafx create output "Fresh"
  [ "$status" -ne 0 ]
}

@test "status makes no more than two EasyEffects calls" {
  : > "$OMAFX_STUB_STATE.log"
  omafx status >/dev/null
  [ "$(wc -l < "$OMAFX_STUB_STATE.log")" -le 2 ]
}

@test "the .bak keeps the preset as it was before the first edit" {
  original=$(cat "$OMAFX_DATA_DIR/output/Music.json")
  omafx set-eq output Music '[{"frequency":60,"gain":1}]' >/dev/null
  omafx set-eq output Music '[{"frequency":60,"gain":2}]' >/dev/null
  [ "$(cat "$OMAFX_DATA_DIR/output/Music.json.bak")" = "$original" ]
}

@test "set-eq keeps band order and filter types of out-of-order presets" {
  jq -n '{output: {plugins_order: ["equalizer#0"], "equalizer#0": {"num-bands": 2, "split-channels": false,
    left:  {band0: {frequency: 8000, gain: 2, q: 0.7, type: "Hi-shelf"}, band1: {frequency: 80, gain: 4, q: 0.7, type: "Lo-shelf"}},
    right: {band0: {frequency: 8000, gain: 2, q: 0.7, type: "Hi-shelf"}, band1: {frequency: 80, gain: 4, q: 0.7, type: "Lo-shelf"}}}}}' \
    > "$OMAFX_DATA_DIR/output/Shelves.json"
  run omafx set-eq output Shelves '[{"frequency":8000,"gain":0,"q":0.7},{"frequency":80,"gain":6,"q":0.7}]'
  [ "$status" -eq 0 ]
  [ "$(jq -c '.output["equalizer#0"].left | [.band0.type, .band0.gain, .band1.type, .band1.gain]' "$OMAFX_DATA_DIR/output/Shelves.json")" = '["Hi-shelf",0,"Lo-shelf",6]' ]
}

@test "set-eq with split channels moves the right side by the same delta" {
  jq -n '{output: {plugins_order: ["equalizer#0"], "equalizer#0": {"num-bands": 1, "split-channels": true,
    left:  {band0: {frequency: 100, gain: 2, q: 1, type: "Bell"}},
    right: {band0: {frequency: 120, gain: 5, q: 2, type: "Bell"}}}}}' > "$OMAFX_DATA_DIR/output/Split.json"
  run omafx set-eq output Split '[{"frequency":100,"gain":3,"q":1}]'
  [ "$status" -eq 0 ]
  [ "$(jq -c '.output["equalizer#0"] | [.left.band0.gain, .right.band0.gain, .right.band0.frequency, .right.band0.q]' "$OMAFX_DATA_DIR/output/Split.json")" = '[3,6,120,2]' ]
}

@test "device looks past the EasyEffects virtual source to the configured mic" {
  OMAFX_STUB_DEFAULT_SOURCE=easyeffects_source run omafx device input
  [ "$(jq -c 'del(.systemDefault)' <<<"$output")" = '{"name":"alsa_input.usb-Fake.mono","description":"Fake Mic","route":"Microphone"}' ]
}

@test "device is empty when the configured mic is unplugged" {
  OMAFX_STUB_DEFAULT_SOURCE=easyeffects_source OMAFX_STUB_CONFIGURED=alsa_input.gone run omafx device input
  [ "$(jq -r .name <<<"$output")" = "" ]
  run omafx autoload set input Voice
  [ "$status" -eq 0 ]
  OMAFX_STUB_DEFAULT_SOURCE=easyeffects_source OMAFX_STUB_CONFIGURED=alsa_input.gone run omafx autoload set input Voice
  [ "$status" -ne 0 ]
}

@test "output and input presets may share a name; the same pipeline may not" {
  run omafx create input "<img src=x>"
  [ "$status" -eq 0 ]
  run omafx save-as output Music Voice
  [ "$status" -eq 0 ]
  run omafx create output Music
  [ "$status" -ne 0 ]
}

@test "read of a missing preset prints exactly one JSON error" {
  run --separate-stderr omafx read output Nope
  [ "$status" -ne 0 ]
  [ "$(wc -l <<<"$stderr")" -eq 1 ]
  [ "$(jq -r .error <<<"$stderr")" = "preset not found: output/Nope" ]
}

@test "writes keep the preset file mode" {
  chmod 0644 "$OMAFX_DATA_DIR/output/Music.json"
  omafx set-eq output Music '[{"frequency":60,"gain":1}]' >/dev/null
  [ "$(stat -c %a "$OMAFX_DATA_DIR/output/Music.json")" = 644 ]
  omafx create output Brand >/dev/null
  [ "$(stat -c %a "$OMAFX_DATA_DIR/output/Brand.json")" = 644 ]
}

@test "create leaves no backup; the first edit backs up the flat preset" {
  omafx create output Flat >/dev/null
  [ ! -e "$OMAFX_DATA_DIR/output/Flat.json.bak" ]
  omafx set-eq output Flat '[{"frequency":60,"gain":3}]' >/dev/null
  [ "$(jq '.output["equalizer#0"]."num-bands"' "$OMAFX_DATA_DIR/output/Flat.json.bak")" = 10 ]
  [ "$(jq '[.output["equalizer#0"].right[] | .gain] | add' "$OMAFX_DATA_DIR/output/Flat.json.bak")" = 0 ]
}

@test "delete removes the preset, its backup and only its autoload rules" {
  omafx set-eq output Music '[{"frequency":60,"gain":1}]' >/dev/null
  omafx autoload set output Music >/dev/null
  mkdir -p "$OMAFX_DATA_DIR/autoload/input"
  jq -n '{device: "x", "device-profile": "y", "preset-name": "Music"}' > "$OMAFX_DATA_DIR/autoload/input/x:y.json"
  run omafx delete output Music
  [ "$status" -eq 0 ]
  [ ! -e "$OMAFX_DATA_DIR/output/Music.json" ]
  [ ! -e "$OMAFX_DATA_DIR/output/Music.json.bak" ]
  [ "$(jq -c .output <<<"$output")" = '["<img src=x>"]' ]
  [ "$(omafx autoload list output)" = "[]" ]
  [ -f "$OMAFX_DATA_DIR/autoload/input/x:y.json" ]
  [ -f "$OMAFX_DATA_DIR/input/Music.json" ]
}

@test "delete validates names and refuses missing presets" {
  run omafx delete output Nope
  [ "$status" -ne 0 ]
  run omafx delete output ../input/Voice
  [ "$status" -ne 0 ]
  [ -f "$OMAFX_DATA_DIR/input/Voice.json" ]
}

@test "delete uses the trash when one is available" {
  cat > "$BATS_TEST_TMPDIR/fake-gio" <<'STUB'
#!/bin/bash
[[ $1 == trash && $2 == -- ]] || exit 1
mkdir -p "$TRASHED_DIR" && mv -- "$3" "$TRASHED_DIR/"
STUB
  chmod +x "$BATS_TEST_TMPDIR/fake-gio"
  OMAFX_TRASH="$BATS_TEST_TMPDIR/fake-gio" TRASHED_DIR="$BATS_TEST_TMPDIR/trash" run omafx delete input Voice
  [ "$status" -eq 0 ]
  [ -f "$BATS_TEST_TMPDIR/trash/Voice.json" ]
}

@test "a trash that fails stops the delete instead of removing the file" {
  printf '#!/bin/bash\nexit 1\n' > "$BATS_TEST_TMPDIR/broken-gio"
  chmod +x "$BATS_TEST_TMPDIR/broken-gio"
  OMAFX_TRASH="$BATS_TEST_TMPDIR/broken-gio" run --separate-stderr omafx delete input Voice
  [ "$status" -ne 0 ]
  [ "$(jq -r .error <<<"$stderr")" = "could not move to the trash: Voice.json" ]
  [ -f "$OMAFX_DATA_DIR/input/Voice.json" ]
}

# A stand-in for EasyEffects' local server that records each command line.
start_fake_server() {
  export OMAFX_EE_SOCKET="$BATS_TEST_TMPDIR/ee.sock"
  python3 -I -c '
import socket, sys, os
srv = socket.socket(socket.AF_UNIX); srv.bind(sys.argv[1]); srv.listen(5)
open(sys.argv[3], "w").close()
while True:
    c, _ = srv.accept()
    data = b""
    while True:
        chunk = c.recv(4096)
        if not chunk: break
        data += chunk
    c.close()
    with open(sys.argv[2], "a") as f: f.write(data.decode())
' "$OMAFX_EE_SOCKET" "$BATS_TEST_TMPDIR/server.log" "$BATS_TEST_TMPDIR/server.ready" 3>&- &
  SERVER_PID=$!
  for _ in $(seq 50); do [ -S "$OMAFX_EE_SOCKET" ] && break; sleep 0.05; done
}

teardown() {
  [ -n "${SERVER_PID:-}" ] && kill "$SERVER_PID" 2>/dev/null || true
}

@test "load goes through the local server with the pipeline, not easyeffects -l" {
  start_fake_server
  run omafx load input Music
  [ "$status" -eq 0 ]
  sleep 0.2
  [ "$(cat "$BATS_TEST_TMPDIR/server.log")" = "load_preset:input:Music" ]
  ! grep -q "^-l " "$OMAFX_STUB_STATE.log" 2>/dev/null
}

@test "load falls back to easyeffects -l when the server is absent" {
  run omafx load output Music
  [ "$status" -eq 0 ]
  grep -q "^-l Music" "$OMAFX_STUB_STATE.log"
}

@test "names longer than the server accepts are refused" {
  run omafx create output "$(printf 'a%.0s' $(seq 101))"
  [ "$status" -ne 0 ]
}

write_preset() { jq -n "$2" > "$BATS_TEST_TMPDIR/$1"; }

@test "import copies presets into the pipeline named by the file" {
  write_preset "Bass Head.json" '{output: {blocklist: [], plugins_order: []}}'
  write_preset "Mic.json" '{input: {blocklist: [], plugins_order: []}}'
  run omafx import "$BATS_TEST_TMPDIR/Bass Head.json" "$BATS_TEST_TMPDIR/Mic.json"
  [ "$status" -eq 0 ]
  [ "$(jq -c '[.imported[] | [.type, .name]]' <<<"$output")" = '[["output","Bass Head"],["input","Mic"]]' ]
  [ -f "$OMAFX_DATA_DIR/output/Bass Head.json" ]
  [ -f "$OMAFX_DATA_DIR/input/Mic.json" ]
  [ "$(stat -c %a "$OMAFX_DATA_DIR/input/Mic.json")" = 644 ]
}

@test "import never overwrites: a taken name gets a number" {
  write_preset "Music.json" '{output: {blocklist: [], plugins_order: []}}'
  original=$(cat "$OMAFX_DATA_DIR/output/Music.json")
  run omafx import "$BATS_TEST_TMPDIR/Music.json"
  [ "$(jq -r '.imported[0].name' <<<"$output")" = "Music 2" ]
  [ "$(cat "$OMAFX_DATA_DIR/output/Music.json")" = "$original" ]
}

@test "import rejects files that are not one Easy Effects preset, and imports nothing" {
  write_preset "Good.json" '{output: {}}'
  write_preset "Both.json" '{output: {}, input: {}}'
  write_preset "Other.json" '{foo: 1}'
  printf 'not json' > "$BATS_TEST_TMPDIR/Broken.json"
  for bad in Both Other Broken; do
    run omafx import "$BATS_TEST_TMPDIR/Good.json" "$BATS_TEST_TMPDIR/$bad.json"
    [ "$status" -ne 0 ]
  done
  [ ! -e "$OMAFX_DATA_DIR/output/Good.json" ]
  run omafx import "$BATS_TEST_TMPDIR/missing.json"
  [ "$status" -ne 0 ]
}

@test "import makes odd file names safe" {
  write_preset "-.hidden.json" '{output: {}}'
  run omafx import "$BATS_TEST_TMPDIR/-.hidden.json"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.imported[0].name' <<<"$output")" = "hidden" ]
}

@test "import reports convolver impulses this machine lacks" {
  mkdir -p "$OMAFX_DATA_DIR/irs"
  touch "$OMAFX_DATA_DIR/irs/Have.irs"
  write_preset "Room.json" '{output: {plugins_order: ["convolver#0", "convolver#1"],
    "convolver#0": {"kernel-name": "Have"}, "convolver#1": {"kernel-name": "Lack"}}}'
  run omafx import "$BATS_TEST_TMPDIR/Room.json"
  [ "$status" -eq 0 ]
  [ "$(jq -c '.imported[0].missingImpulses' <<<"$output")" = '["Lack"]' ]
}

@test "autoeq search matches every word, prefers trusted sources, skips unsafe paths" {
  run omafx autoeq search test 600
  [ "$status" -eq 0 ]
  [ "$(jq -c 'map([.name, .source, .rig, .preset])' <<<"$output")" = '[["Test Phone 600","oratory1990","","Test Phone 600 (AutoEQ oratory1990)"],["Test Phone 600","crinacle","GRAS 43AG-7","Test Phone 600 (AutoEQ crinacle GRAS 43AG-7)"]]' ]
  run omafx autoeq search sneaky
  [ "$output" = "[]" ]
  run omafx autoeq search ""
  [ "$output" = "[]" ]
}

@test "autoeq apply builds an APO-mode equalizer preset from the correction" {
  path=$(omafx autoeq search test 600 | jq -r '.[0].path')
  run omafx autoeq apply "$path"
  [ "$status" -eq 0 ]
  [ "$(jq -r .preset <<<"$output")" = "Test Phone 600 (AutoEQ oratory1990)" ]
  eq=$(jq -c '.output["equalizer#0"]' "$OMAFX_DATA_DIR/output/Test Phone 600 (AutoEQ oratory1990).json")
  [ "$(jq '."input-gain"' <<<"$eq")" = "-6.3" ]
  [ "$(jq -c '[.left[] | [.type, .frequency, .gain, .q, .mode]]' <<<"$eq")" = '[["Lo-shelf",105,6.5,0.70,"APO (DR)"],["Bell",125,-2.7,0.55,"APO (DR)"],["Hi-shelf",10000,-3.1,0.70,"APO (DR)"]]' ]
  [ "$(jq -c '.right' <<<"$eq")" = "$(jq -c '.left' <<<"$eq")" ]
  before=$(cat "$OMAFX_DATA_DIR/output/Test Phone 600 (AutoEQ oratory1990).json")
  run omafx autoeq apply "$path"
  [ "$(jq -c '[.preset, .existed]' <<<"$output")" = '["Test Phone 600 (AutoEQ oratory1990)",true]' ]
  [ ! -e "$OMAFX_DATA_DIR/output/Test Phone 600 (AutoEQ oratory1990) 2.json" ]
  [ "$(cat "$OMAFX_DATA_DIR/output/Test Phone 600 (AutoEQ oratory1990).json")" = "$before" ]
}

@test "autoeq apply only fetches paths listed in the index" {
  run omafx autoeq apply "../../etc"
  [ "$status" -ne 0 ]
  run omafx autoeq apply "oratory1990/over-ear/Nope"
  [ "$status" -ne 0 ]
}

@test "autoeq apply refuses a correction with no usable filters" {
  run omafx autoeq apply "Rtings/over-ear/Empty%20Phone"
  [ "$status" -ne 0 ]
  [ ! -e "$OMAFX_DATA_DIR/output/Empty Phone (AutoEQ Rtings).json" ]
}

@test "autoeq uses a stale index when the download fails, and fails without one" {
  omafx autoeq search test >/dev/null
  touch -d "30 days ago" "$OMAFX_CACHE_DIR/autoeq-index-v2.json"
  OMAFX_AUTOEQ_BASE="file:///nonexistent" run omafx autoeq search test
  [ "$status" -eq 0 ]
  [ "$(jq length <<<"$output")" -gt 0 ]
  rm -rf "$OMAFX_CACHE_DIR"
  OMAFX_AUTOEQ_BASE="file:///nonexistent" run omafx autoeq search test
  [ "$status" -ne 0 ]
}

@test "device is empty when even the configured device is EasyEffects' own" {
  OMAFX_STUB_DEFAULT_SOURCE=easyeffects_source OMAFX_STUB_CONFIGURED=easyeffects_source run omafx device input
  [ "$(jq -r .name <<<"$output")" = "" ]
}

@test "device follows the hardware EasyEffects is linked to, not a virtual default" {
  export OMAFX_STUB_PWLINK="$BATS_TEST_DIRNAME/fixtures-pwlink.txt"
  OMAFX_STUB_DEFAULT_SINK=easyeffects_sink run omafx device output
  [ "$(jq -r .name <<<"$output")" = "alsa_output.usb-Fake.analog-stereo" ]
  [ "$(jq -r .systemDefault <<<"$output")" = "easyeffects_sink" ]
  OMAFX_STUB_DEFAULT_SOURCE=easyeffects_source run omafx device input
  [ "$(jq -r .name <<<"$output")" = "alsa_input.usb-Fake.mono" ]
  [ "$(jq -r .systemDefault <<<"$output")" = "easyeffects_source" ]
}

@test "device use points the system default at the real device" {
  export OMAFX_STUB_PWLINK="$BATS_TEST_DIRNAME/fixtures-pwlink.txt"
  export OMAFX_STUB_PACTL_LOG="$BATS_TEST_TMPDIR/pactl.log"
  OMAFX_STUB_DEFAULT_SINK=easyeffects_sink run omafx device use output
  [ "$status" -eq 0 ]
  grep -qx "set-default-sink alsa_output.usb-Fake.analog-stereo" "$OMAFX_STUB_PACTL_LOG"
}

@test "device use refuses when there is no real device" {
  export OMAFX_STUB_PACTL_LOG="$BATS_TEST_TMPDIR/pactl.log"
  OMAFX_STUB_DEFAULT_SOURCE=easyeffects_source OMAFX_STUB_CONFIGURED=easyeffects_source run omafx device use input
  [ "$status" -ne 0 ]
  [ ! -s "$OMAFX_STUB_PACTL_LOG" ]
}

@test "autoeq index keeps only allow-listed paths and bounds its fields" {
  run omafx autoeq search sneaky
  [ "$output" = "[]" ]
  [ "$(jq '[.[] | select(.path | test("\\.\\."))] | length' "$OMAFX_CACHE_DIR/autoeq-index-v2.json")" = 0 ]
  [ "$(jq '[.[] | select((.name | length) > 120)] | length' "$OMAFX_CACHE_DIR/autoeq-index-v2.json")" = 0 ]
}

@test "device ignores sink monitors feeding EasyEffects' input chain" {
  printf '%s\n' "alsa_output.usb-Fake.analog-stereo:monitor_FL" "  |-> ee_sie_echo_canceller:probe_FL" \
    "alsa_input.usb-Fake.mono:capture_MONO" "  |-> ee_sie_echo_canceller:input_FL" > "$BATS_TEST_TMPDIR/links.txt"
  OMAFX_STUB_PWLINK="$BATS_TEST_TMPDIR/links.txt" run omafx device input
  [ "$(jq -r .name <<<"$output")" = "alsa_input.usb-Fake.mono" ]
}

@test "rename moves the preset, its backup and its autoload rules" {
  omafx set-eq output Music '[{"frequency":60,"gain":1}]' >/dev/null
  omafx autoload set output Music >/dev/null
  run omafx rename output Music "Music Loud"
  [ "$status" -eq 0 ]
  [ "$(jq -c .output <<<"$output")" = '["<img src=x>","Music Loud"]' ]
  [ -f "$OMAFX_DATA_DIR/output/Music Loud.json" ]
  [ -f "$OMAFX_DATA_DIR/output/Music Loud.json.bak" ]
  [ ! -e "$OMAFX_DATA_DIR/output/Music.json" ]
  [ "$(omafx autoload list output | jq -r '.[0].preset')" = "Music Loud" ]
  [ -f "$OMAFX_DATA_DIR/input/Music.json" ]
}

@test "rename reloads the loaded preset under its new name" {
  omafx load output Music >/dev/null
  : > "$OMAFX_STUB_STATE.log"
  omafx rename output Music Tunes >/dev/null
  grep -q "^-l Tunes" "$OMAFX_STUB_STATE.log"
}

@test "rename refuses taken, invalid or missing names" {
  run omafx rename output Music "<img src=x>"
  [ "$status" -ne 0 ]
  run omafx rename output Music "../x"
  [ "$status" -ne 0 ]
  run omafx rename output Nope Other
  [ "$status" -ne 0 ]
  [ -f "$OMAFX_DATA_DIR/output/Music.json" ]
}

@test "status fails instead of reporting an empty state when EasyEffects does not answer" {
  OMAFX_STUB_BYPASS=" " run --separate-stderr omafx status
  [ "$status" -ne 0 ]
  [ "$(jq -r .error <<<"$stderr")" = "EasyEffects is not answering" ]
}
