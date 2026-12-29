#!/usr/bin/env bash
set -euo pipefail

BIN="${1:-zig-out/bin/md-dialog}"
PASS=0
FAIL=0

ok() {
    echo "PASS: $1"
    PASS=$((PASS + 1))
}

fail() {
    echo "FAIL: $1" >&2
    FAIL=$((FAIL + 1))
}

expect_exit_and_grep() {
    local name="$1"
    local expected_rc="$2"
    local pattern="$3"
    shift 3

    local out err rc
    out="$(mktemp)"
    err="$(mktemp)"
    set +e
    "$@" >"$out" 2>"$err"
    rc=$?
    set -e

    if [[ "$rc" -ne "$expected_rc" ]]; then
        fail "$name (expected exit $expected_rc, got $rc; stderr=$(cat "$err"))"
    elif [[ -n "$pattern" ]] && ! grep -q -- "$pattern" "$err"; then
        fail "$name (stderr missing '$pattern'; got: $(cat "$err"))"
    else
        ok "$name"
    fi
    rm -f "$out" "$err"
}

# CLI / error tests (headless)
expect_exit_and_grep "unknown option exits 255 and names option" 255 "--calendar" "$BIN" --info --calendar
expect_exit_and_grep "unknown option=val exits 255 and names option" 255 "--list" "$BIN" --list=foo --info
expect_exit_and_grep "missing mode exits 255" 255 "missing dialog mode" "$BIN" --title "Oops"
expect_exit_and_grep "conflicting modes exit 255" 255 "conflicting dialog modes" "$BIN" --info --error
expect_exit_and_grep "mismatched mode option exits 255" 255 "--hide-text" "$BIN" --info --hide-text
expect_exit_and_grep "forms without fields exits 255" 255 "--forms requires" "$BIN" --forms
expect_exit_and_grep "area selection without a picture exits 255" 255 "requires --filename" "$BIN" --area-selection
expect_exit_and_grep "extra combo-values exits 255" 255 "--combo-values" "$BIN" --forms --add-entry "A" --combo-values "x|y"
expect_exit_and_grep "help exits 0" 0 "" "$BIN" --help

echo "---"
echo "CLI: $PASS passed, $FAIL failed"

# Every dialog, driven in headless Chromium through an aerogel daemon.
python3 "$(dirname "$0")/e2e.py" "$BIN"
[[ "$FAIL" -eq 0 ]]
