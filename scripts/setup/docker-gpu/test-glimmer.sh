#!/usr/bin/env bash
# test-glimmer.sh - offline checks for glimmer.sh: no docker needed, no network, no model files; a temp state and model folder.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T=$(mktemp -d); trap 'rm -f -- "$T"/state/* "$T"/state/*/* 2>/dev/null; rmdir "$T"/state/* "$T"/state "$T"/models "$T" 2>/dev/null' EXIT
mkdir -p "$T/models"
pass=0; fail=0
expect() { local d=$1; shift; if "$@"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $d"; fi; }
g() { AIW_TEST_MODE=1 AIW_STATE_DIR="$T/state" GLIMMER_MODEL_DIR="$T/models" bash "$HERE/glimmer.sh" "$@" >"$T/out" 2>&1; }

g --help;                              expect "help exits 0 and names the commands" grep -q "download | start | stop | undo" "$T/out"
g status --bogus; rc=$?;               expect "unknown option: exit 2" test $rc -eq 2
GLIMMER_PORT=abc g status; rc=$?;      expect "bad port: exit 2" test $rc -eq 2
GLIMMER_QUANT=Q9 g status; rc=$?;      expect "unknown quant: exit 2" test $rc -eq 2
GLIMMER_NGL=lots g status; rc=$?;      expect "bad ngl: exit 2" test $rc -eq 2
g download --dry-run;                  expect "dry-run download lists the IQ3_S file" test "$(grep -c 'would download and verify Muse-Glimmer-1.5-30B-Uncensored-IQ3_S' "$T/out")" -eq 1
GLIMMER_QUANT=IQ4_XS g download --dry-run; expect "dry-run download lists the IQ4_XS file" grep -q "IQ4_XS.gguf" "$T/out"
GLIMMER_VISION=maybe g status; rc=$?;  expect "bad vision value: exit 2" test $rc -eq 2
GLIMMER_VISION=cpu g download --dry-run;   expect "vision cpu: the F16 projector is listed" grep -q "mmproj-Muse-Glimmer-1.5-30B-Uncensored-F16.gguf" "$T/out"
GLIMMER_VISION=gpu g download --dry-run;   expect "vision gpu: the BF16 projector is listed" grep -q "mmproj-Muse-Glimmer-1.5-30B-Uncensored-BF16.gguf" "$T/out"
g download --dry-run;                      expect "vision off: no projector is listed" test "$(grep -c mmproj "$T/out")" -eq 0
g start --dry-run; rc=$?;              expect "start without the model file: refused" test $rc -ne 0
expect "start without the model file: says why" grep -q "model file missing" "$T/out"
g nonsense; rc=$?;                     expect "unknown command: refused" test $rc -ne 0
expect "dry-run created no model files" test -z "$(ls -A "$T/models")"

echo "test-glimmer: $pass passed, $fail failed"; [[ $fail -eq 0 ]]
