#!/usr/bin/env bash
set -euo pipefail

BIN="${1:-zig-out/bin/md-dialog}"
PASS=0
FAIL=0
SKIP=0

ok() {
    echo "PASS: $1"
    PASS=$((PASS + 1))
}

fail() {
    echo "FAIL: $1" >&2
    FAIL=$((FAIL + 1))
}

skip() {
    echo "SKIP: $1"
    SKIP=$((SKIP + 1))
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
expect_exit_and_grep "extra combo-values exits 255" 255 "--combo-values" "$BIN" --forms --add-entry "A" --combo-values "x|y"
expect_exit_and_grep "help exits 0" 0 "" "$BIN" --help

# Display-dependent integration tests
HAS_DISPLAY=0
if [[ -n "${WAYLAND_DISPLAY:-}" || -n "${DISPLAY:-}" ]]; then
    HAS_DISPLAY=1
fi

if [[ "$HAS_DISPLAY" -eq 0 ]]; then
    skip "GUI tests (no WAYLAND_DISPLAY or DISPLAY set)"
else
    # Timeout tests for every mode (expect exit 5)
    expect_exit_and_grep "info --timeout 1 -> 5" 5 "" "$BIN" --info --title "Test Info" --text "Timeout test" --timeout 1 --no-markup
    expect_exit_and_grep "warning --timeout 1 -> 5" 5 "" "$BIN" --warning --title "Test Warn" --text "Timeout test" --timeout 1
    expect_exit_and_grep "error --timeout 1 -> 5" 5 "" "$BIN" --error --title "Test Err" --text "Timeout test" --timeout 1
    expect_exit_and_grep "question --timeout 1 -> 5" 5 "" "$BIN" --question --text "Proceed?" --ok-label "Go" --cancel-label "Stop" --timeout 1
    expect_exit_and_grep "entry --timeout 1 -> 5" 5 "" "$BIN" --entry --text "Name" --entry-text "Default" --timeout 1
    expect_exit_and_grep "password --timeout 1 -> 5" 5 "" "$BIN" --password --timeout 1
    expect_exit_and_grep "file-selection --timeout 1 -> 5" 5 "" "$BIN" --file-selection --filename /tmp/ --timeout 1
    expect_exit_and_grep "forms --timeout 1 -> 5" 5 "" "$BIN" --forms --text "Fill" --add-entry "User" --add-password "Pass" --add-combo "Type" --combo-values "a|b|c" --separator "|" --timeout 1
    expect_exit_and_grep "progress idle stdin --timeout 1 -> 5" 5 "" bash -c "sleep 3 | '$BIN' --progress --text 'Idle' --pulsate --timeout 1"

    # Progress pipe + --auto-close (expect exit 0)
    set +e
    printf '# Starting\n25\n# Halfway\n50\n100\n' | "$BIN" --progress --title "Pipe Test" --text "Init" --auto-close --timeout 5
    rc=$?
    set -e
    if [[ "$rc" -eq 0 ]]; then
        ok "progress pipe to 100 with --auto-close -> 0"
    else
        fail "progress pipe to 100 with --auto-close (expected 0, got $rc)"
    fi

    # Progress EOF with --auto-close before 100% (expect exit 0)
    set +e
    printf '# Working\n40\n' | "$BIN" --progress --text "EOF test" --auto-close --timeout 5
    rc=$?
    set -e
    if [[ "$rc" -eq 0 ]]; then
        ok "progress EOF with --auto-close -> 0"
    else
        fail "progress EOF with --auto-close (expected 0, got $rc)"
    fi

    # Progress /dev/null with --auto-close (expect exit 0)
    set +e
    "$BIN" --progress --text "Immediate EOF" --auto-close --timeout 5 </dev/null
    rc=$?
    set -e
    if [[ "$rc" -eq 0 ]]; then
        ok "progress /dev/null with --auto-close -> 0"
    else
        fail "progress /dev/null with --auto-close (expected 0, got $rc)"
    fi

    # Progress delayed updates + --auto-close (tests non-blocking watch)
    set +e
    (printf '# Step 1\n20\n'; sleep 0.15; printf '# Step 2\n60\n'; sleep 0.15; printf '# Done\n100\n') | "$BIN" --progress --text "Delayed" --auto-close --no-cancel --timeout 5
    rc=$?
    set -e
    if [[ "$rc" -eq 0 ]]; then
        ok "progress delayed pipe with --auto-close --no-cancel -> 0"
    else
        fail "progress delayed pipe with --auto-close --no-cancel (expected 0, got $rc)"
    fi
fi

echo "---"
echo "Summary: $PASS passed, $FAIL failed, $SKIP skipped"
[[ "$FAIL" -eq 0 ]]
