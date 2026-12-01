#!/bin/bash

# Regression tests for setup-nights-watch.sh's CLI surface.
#
# 1. A scheduled start time must reach the manager as a single argument:
#    `start --at "YYYY-MM-DD HH:MM"`. The wizard builds its call from an
#    unquoted string, so the documented datetime form used to arrive at the
#    manager as two words and was rejected as "Invalid time format".
# 2. `--help` must print usage and exit without running the wizard. The wizard
#    used to ignore its arguments and run the full interactive flow (creating
#    an empty task.md in whatever directory it was invoked from).
#
# The wizard runs in a sandbox: a copy of setup-nights-watch.sh next to a stub
# manager that records its argv, with a stub `claude` on PATH so the
# prerequisite check passes. Answers are piped on stdin; the wizard's
# `read -n 1` prompts consume one character each, so the y/n answers are
# written without separators and only the free-form time is a full line.

PLUGIN_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PASS=0
FAIL=0

print_pass() {
    echo "[PASS] $1"
    PASS=$((PASS + 1))
}

print_fail() {
    echo "[FAIL] $1"
    FAIL=$((FAIL + 1))
}

print_test() {
    echo "[TEST] $1"
}

SANDBOX=""
cleanup() {
    if [ -n "$SANDBOX" ] && [ -d "$SANDBOX" ]; then
        rm -rf "$SANDBOX"
    fi
}
trap cleanup EXIT

# Sandbox layout:
#   $SANDBOX/setup-nights-watch.sh   copy of the real wizard
#   $SANDBOX/claude-nights-watch-manager.sh   stub, records argv to $SANDBOX/args
#   $SANDBOX/bin/claude              stub so check_claude passes
#   $SANDBOX/work/                   cwd for the wizard (task.md + rules.md seeded)
make_sandbox() {
    SANDBOX="$(mktemp -d)"
    cp "$PLUGIN_ROOT/setup-nights-watch.sh" "$SANDBOX/setup-nights-watch.sh"

    cat > "$SANDBOX/claude-nights-watch-manager.sh" << 'EOF'
#!/bin/bash
: > "$ARGS_FILE"
for arg in "$@"; do
    printf '%s\n' "$arg" >> "$ARGS_FILE"
done
EOF

    mkdir -p "$SANDBOX/bin" "$SANDBOX/work"
    cat > "$SANDBOX/bin/claude" << 'EOF'
#!/bin/bash
exit 0
EOF
    chmod +x "$SANDBOX/setup-nights-watch.sh" \
             "$SANDBOX/claude-nights-watch-manager.sh" \
             "$SANDBOX/bin/claude"

    printf '# test task\n' > "$SANDBOX/work/task.md"
    printf '# test rules\n' > "$SANDBOX/work/rules.md"
}

# run_wizard <answers-string> <extra arg...>
# Feeds the given bytes to the wizard's stdin, run from the sandbox work dir.
# The wizard's y/n prompts use `read -n 1`, which returns after a single
# keystroke and does NOT consume a line delimiter — so the scripted answers
# must carry no newlines between keystrokes, exactly like a real interactive
# run where the user presses only 'y'/'n'. The free-form start-time prompt is
# a full `read` and does take one newline-terminated line.
run_wizard() {
    local answers="$1"
    shift
    printf '%s' "$answers" | (
        cd "$SANDBOX/work" || exit 1
        PATH="$SANDBOX/bin:$PATH" ARGS_FILE="$SANDBOX/args" \
            bash "$SANDBOX/setup-nights-watch.sh" "$@"
    ) > "$SANDBOX/out" 2>&1
}

assert_args() {
    local label="$1"
    shift
    local expected=""
    local arg
    for arg in "$@"; do
        expected="${expected}${arg}"$'\n'
    done
    local actual=""
    if [ -f "$SANDBOX/args" ]; then
        actual="$(cat "$SANDBOX/args")"$'\n'
    fi
    if [ "$actual" = "$expected" ]; then
        print_pass "$label"
    else
        print_fail "$label"
        echo "      expected argv: $*"
        echo "      actual argv:   $(tr '\n' ' ' < "$SANDBOX/args" 2>/dev/null)"
    fi
}

echo "=== Claude Nights Watch Setup Wizard Tests ==="
echo ""

# Test 1: datetime schedule reaches the manager as one argument
print_test "Scheduled 'YYYY-MM-DD HH:MM' start time stays one argument"
make_sandbox
run_wizard $'nnyy2026-12-01 09:00\n'
assert_args "--at datetime passed intact" start --at "2026-12-01 09:00"

# Test 2: plain HH:MM schedule still works
print_test "Scheduled 'HH:MM' start time passes through"
make_sandbox
run_wizard $'nnyy09:00\n'
assert_args "--at HH:MM passed intact" start --at "09:00"

# Test 3: declining the schedule starts immediately with no --at
print_test "Declining a schedule calls the manager with no --at"
make_sandbox
run_wizard 'nnyn'
assert_args "no --at when schedule declined" start

# Test 4: --help prints usage and does not run the wizard
print_test "--help prints usage without running the wizard"
make_sandbox
rm -f "$SANDBOX/work/task.md" "$SANDBOX/work/rules.md"
run_wizard '' --help
if grep -q "Usage" "$SANDBOX/out"; then
    print_pass "--help prints usage"
else
    print_fail "--help prints usage"
fi
if [ ! -f "$SANDBOX/args" ]; then
    print_pass "--help does not invoke the manager"
else
    print_fail "--help does not invoke the manager"
fi
if [ ! -f "$SANDBOX/work/task.md" ]; then
    print_pass "--help creates no task.md in the working directory"
else
    print_fail "--help creates no task.md in the working directory"
fi

echo ""
echo "================================"
echo "Passed: $PASS"
echo "Failed: $FAIL"
echo "Total: $((PASS + FAIL))"
echo "================================"

if [ $FAIL -eq 0 ]; then
    echo "ALL TESTS PASSED"
    exit 0
else
    echo "TESTS FAILED"
    exit 1
fi
