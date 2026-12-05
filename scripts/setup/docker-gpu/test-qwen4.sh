#!/usr/bin/env bash
# test-qwen4.sh - offline checks for qwen4.sh: no docker, no network, no model files; a temp state and model folder.
set -u
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
T=$(mktemp -d); trap 'rm -f -- "$T"/state/* "$T"/state/*/* 2>/dev/null; rmdir "$T"/state/* "$T"/state "$T"/models "$T" 2>/dev/null' EXIT
mkdir -p "$T/models"
pass=0; fail=0
expect() { local d=$1; shift; if "$@"; then pass=$((pass + 1)); else fail=$((fail + 1)); echo "FAIL: $d"; fi; }
q() { AIW_TEST_MODE=1 AIW_STATE_DIR="$T/state" QWEN4_MODEL_DIR="$T/models" bash "$HERE/qwen4.sh" "$@" >"$T/out" 2>&1; }

q --help;                           expect "help exits 0 and names the commands" grep -q "download | start | stop | undo" "$T/out"
q status --bogus; rc=$?;            expect "unknown option: exit 2" test $rc -eq 2
QWEN4_PORT=abc q status; rc=$?;     expect "bad port: exit 2" test $rc -eq 2
q download --dry-run;               expect "dry-run download lists both files" test "$(grep -c 'would download and verify' "$T/out")" -eq 2
q start --dry-run; rc=$?;           expect "start without model files: refused" test $rc -ne 0
expect "start without model files: says why" grep -q "model files missing" "$T/out"
q nonsense; rc=$?;                  expect "unknown command: refused" test $rc -ne 0
expect "dry-run created no model files" test -z "$(ls -A "$T/models")"

echo "test-qwen4: $pass passed, $fail failed"; [[ $fail -eq 0 ]]
