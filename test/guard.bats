#!/usr/bin/env bats

bats_require_minimum_version 1.5.0

setup() {
  GUARD="$BATS_TEST_DIRNAME/../bin/omafx-guard"
  export XDG_RUNTIME_DIR="$BATS_TEST_TMPDIR"
}

@test "output and exit code pass through unchanged" {
  run --separate-stderr "$GUARD" 5 100 bash -c 'printf "%s" "$1"; exit 3' _ '<img src=x> a b'
  [ "$status" -eq 3 ]
  [ "$output" = "<img src=x> a b" ]
}

@test "output exactly at the limit is delivered" {
  run "$GUARD" 5 10 printf '%s' 0123456789
  [ "$status" -eq 0 ]
  [ "$output" = "0123456789" ]
}

@test "more output than the limit is an overflow and delivers nothing" {
  run --separate-stderr "$GUARD" 5 1024 head -c 2097152 /dev/zero
  [ "$status" -eq 125 ]
  [ -z "$output" ]
  [[ $stderr == *"omafx-guard: overflow"* ]]
}

@test "NUL bytes count towards the limit" {
  run "$GUARD" 5 10 head -c 11 /dev/zero
  [ "$status" -eq 125 ]
}

@test "stderr is cut to 4 KiB without failing a chatty command" {
  run --separate-stderr "$GUARD" 5 100 bash -c 'head -c 20000 /dev/zero | tr "\0" e >&2; echo done'
  [ "$status" -eq 0 ]
  [ "$output" = "done" ]
  [ "${#stderr}" -le 4096 ]
}

@test "a command past its deadline stops with 124, children included" {
  start=$(date +%s)
  run --separate-stderr "$GUARD" 1 100 bash -c 'sleep 61.5 & sleep 61.5; wait'
  [ "$status" -eq 124 ]
  [[ $stderr == *"omafx-guard: timeout"* ]]
  [ $(( $(date +%s) - start )) -le 4 ]
  sleep 0.5
  [ "$(ps -eo args | awk '$1=="sleep" && $2=="61.5"' | wc -l)" -eq 0 ]
}

@test "no temporary file is left behind" {
  "$GUARD" 5 10 head -c 100 /dev/zero || true
  "$GUARD" 5 100 printf ok
  [ -z "$(ls "$XDG_RUNTIME_DIR" | grep omafx-guard || true)" ]
}

@test "bad arguments are refused" {
  run "$GUARD" 0 100 true
  [ "$status" -eq 2 ]
  run "$GUARD" 5 abc true
  [ "$status" -eq 2 ]
  run "$GUARD" 5 100
  [ "$status" -eq 2 ]
}

@test "a command's own exit 124 or 125 is not taken for a guard verdict" {
  run --separate-stderr "$GUARD" 5 100 bash -c 'echo out; exit 124'
  [ "$status" -eq 124 ]
  [ "$output" = "out" ]
  [[ $stderr != *"omafx-guard:"* ]]
  run --separate-stderr "$GUARD" 5 100 bash -c 'exit 125'
  [ "$status" -eq 125 ]
  [[ $stderr != *"omafx-guard:"* ]]
}

@test "a descendant that escapes the group and holds stdout cannot outlive the deadline" {
  start=$(date +%s)
  run "$GUARD" 1 100 bash -c 'setsid sleep 62.5 & sleep 30'
  [ $(( $(date +%s) - start )) -le 8 ]
  pkill -x -f "sleep 62.5" || true
}
