#!/usr/bin/env bash
# test-qwen4u.sh - offline checks for qwen4u.sh: no network, no model files; a temp state and model folder.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T=$(mktemp -d); trap 'rm -f -- "$T"/state/* "$T"/state/*/* 2>/dev/null; rmdir "$T"/state/* "$T"/state "$T"/models "$T" 2>/dev/null' EXIT
mkdir -p "$T/models"
pass=0; fail=0
expect() { local d=$1; shift; if "$@"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $d"; fi; }
g() { AIW_TEST_MODE=1 AIW_STATE_DIR="$T/state" QWEN4U_MODEL_DIR="$T/models" bash "$HERE/qwen4u.sh" "$@" >"$T/out" 2>&1; }

g --help;                              expect "help exits 0 and names the commands" grep -q "download | start | stop | undo" "$T/out"
QWEN4U_PORT=abc g status; rc=$?;      expect "bad port: exit 2" test $rc -eq 2
g start --dry-run; rc=$?;              expect "start without the files: refused" test $rc -ne 0
expect "start without the files: says why" grep -q "missing or incomplete" "$T/out"
g status --bogus; rc=$?;               expect "unknown option: exit 2" test $rc -eq 2
g nonsense; rc=$?;                     expect "unknown command: refused" test $rc -ne 0
g download --dry-run;                  expect "dry-run lists the two shards" test "$(grep -c 'would download and verify Qwen4-35B-A3B-Uncensored-AD-IQ4_XS-0000' "$T/out")" -eq 2
expect "dry-run created no model files" test -z "$(ls -A "$T/models")"
g status;                              expect "status: both shards reported missing" test "$(grep -c 'missing or incomplete' "$T/out")" -eq 2
g undo --dry-run;                      expect "undo dry-run: exit 0" grep -q "would delete" "$T/out"

echo "test-qwen4u: $pass passed, $fail failed"; [[ $fail -eq 0 ]]
