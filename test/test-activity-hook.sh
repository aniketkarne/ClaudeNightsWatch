#!/bin/bash

# Contract tests for hooks/scripts/log-file-changes.sh
#
# Claude Code delivers PostToolUse input as JSON on stdin. These tests pin
# that contract: the tool name and file path must reach the audit trail, the
# trail must live in the project directory, and the hook must never block a
# session or emit output.

# Note: deliberately NO `set -e`. A test suite must keep running after a
# failure so the summary reports every check. `set -e` plus the
# post-increment `((PASS++))` pattern makes the first counter increment
# evaluate to 0, a falsy exit code that `set -e` treats as failure.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
HOOK_SRC="$PLUGIN_ROOT/hooks/scripts/log-file-changes.sh"
HOOKS_JSON="$PLUGIN_ROOT/hooks/hooks.json"

PASS=0
FAIL=0

GREEN='\033[0;32m'
RED='\033[0;31m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

print_header() { echo ""; echo -e "${BLUE}=== $1 ===${NC}"; }
print_test() { echo -e "${YELLOW}[TEST]${NC} $1"; }
print_pass() { echo -e "  ${GREEN}[PASS]${NC} $1"; PASS=$((PASS + 1)); }
print_fail() { echo -e "  ${RED}[FAIL]${NC} $1"; FAIL=$((FAIL + 1)); }

check() {
    local desc="$1" ok="$2"
    if [ "$ok" = "yes" ]; then print_pass "$desc"; else print_fail "$desc"; fi
}

# Sandbox: a fake plugin root plus a separate project directory, so a hook
# writing to the wrong one is detectable.
SANDBOX="$(mktemp -d)"
trap 'rm -rf "$SANDBOX"' EXIT

new_case() {
    CASE_DIR="$SANDBOX/case$1"
    PLUGIN_COPY="$CASE_DIR/plugin"
    PROJECT="$CASE_DIR/project"
    mkdir -p "$PLUGIN_COPY/hooks/scripts" "$PROJECT"
    cp "$HOOK_SRC" "$PLUGIN_COPY/hooks/scripts/log-file-changes.sh"
    chmod +x "$PLUGIN_COPY/hooks/scripts/log-file-changes.sh"
    HOOK="$PLUGIN_COPY/hooks/scripts/log-file-changes.sh"
    LOG="$PROJECT/logs/nights-watch-activity.log"
    PLUGIN_LOG="$PLUGIN_COPY/logs/nights-watch-activity.log"
}

# run_hook <payload> [extra env assignments as VAR=VAL ...]
# Captures exit status, stdout and stderr separately.
run_hook() {
    local payload="$1"; shift
    HOOK_OUT="$(printf '%s' "$payload" | env CLAUDE_NIGHTS_WATCH_DIR="$PROJECT" "$@" \
        bash "$HOOK" 2>"$CASE_DIR/stderr")"
    HOOK_RC=$?
    HOOK_ERR="$(cat "$CASE_DIR/stderr" 2>/dev/null)"
}

# Minimal PATH without jq, to exercise the sed fallback. Only the binaries
# the hook itself uses are linked in.
no_jq_path() {
    local bin="$SANDBOX/nojq-bin"
    mkdir -p "$bin"
    local tool
    for tool in cat sed head tr date mkdir dirname bash; do
        local resolved
        resolved="$(command -v "$tool" 2>/dev/null)" && ln -sf "$resolved" "$bin/$tool"
    done
    printf '%s' "$bin"
}

print_header "Hook script structure"
print_test "Hook script exists"
[ -f "$HOOK_SRC" ] && check "log-file-changes.sh exists" yes || check "log-file-changes.sh exists" no

print_test "Hook script is executable"
[ -x "$HOOK_SRC" ] && check "log-file-changes.sh is executable" yes || check "log-file-changes.sh is executable" no

print_test "Hook passes bash syntax check"
if bash -n "$HOOK_SRC" 2>/dev/null; then check "bash -n clean" yes; else check "bash -n clean" no; fi

print_test "Hook no longer reads the non-existent CLAUDE_TOOL_USE variable"
# Only an expansion counts — the comment explaining the old bug names it too.
if grep -qE '\$\{?CLAUDE_TOOL_USE' "$HOOK_SRC"; then
    check "CLAUDE_TOOL_USE is never expanded" no
else
    check "CLAUDE_TOOL_USE is never expanded" yes
fi

print_test "Hook reads its payload from stdin"
if grep -q 'INPUT="\$(cat' "$HOOK_SRC"; then
    check "stdin is drained" yes
else
    check "stdin is drained" no
fi

print_header "Write tool"
print_test "Write payload records tool name and file path"
new_case 1
run_hook '{"hook_event_name":"PostToolUse","tool_name":"Write","tool_input":{"file_path":"/proj/src/app.py","content":"x"},"cwd":"/proj"}'
if [ -f "$LOG" ] && grep -q 'Write: /proj/src/app.py' "$LOG"; then
    check "Write: /proj/src/app.py recorded" yes
else
    check "Write: /proj/src/app.py recorded (got: $(cat "$LOG" 2>/dev/null | tr '\n' '|'))" no
fi

print_test "Write payload does not leave an empty tool value"
if [ -f "$LOG" ] && grep -q 'File operation: *$' "$LOG"; then
    check "no empty 'File operation:' line" no
else
    check "no empty 'File operation:' line" yes
fi

print_header "Edit tool"
print_test "Edit payload records the edited path"
new_case 2
run_hook '{"hook_event_name":"PostToolUse","tool_name":"Edit","tool_input":{"file_path":"/proj/README.md","old_string":"a","new_string":"b"},"cwd":"/proj"}'
if [ -f "$LOG" ] && grep -q 'Edit: /proj/README.md' "$LOG"; then
    check "Edit: /proj/README.md recorded" yes
else
    check "Edit: /proj/README.md recorded (got: $(cat "$LOG" 2>/dev/null | tr '\n' '|'))" no
fi

print_header "NotebookEdit tool"
print_test "NotebookEdit payload records notebook_path"
new_case 3
run_hook '{"hook_event_name":"PostToolUse","tool_name":"NotebookEdit","tool_input":{"notebook_path":"/proj/an.ipynb","new_source":"x"},"cwd":"/proj"}'
if [ -f "$LOG" ] && grep -q 'NotebookEdit: /proj/an.ipynb' "$LOG"; then
    check "NotebookEdit: /proj/an.ipynb recorded" yes
else
    check "NotebookEdit: /proj/an.ipynb recorded (got: $(cat "$LOG" 2>/dev/null | tr '\n' '|'))" no
fi

print_test "hooks.json matcher covers NotebookEdit"
if grep -q 'NotebookEdit' "$HOOKS_JSON"; then
    check "hooks.json matcher includes NotebookEdit" yes
else
    check "hooks.json matcher includes NotebookEdit" no
fi

print_header "Log location"
print_test "Activity log lands in the project directory"
new_case 4
run_hook '{"tool_name":"Write","tool_input":{"file_path":"/proj/a.txt"}}'
if [ -f "$LOG" ]; then
    check "log written under \$CLAUDE_NIGHTS_WATCH_DIR" yes
else
    check "log written under \$CLAUDE_NIGHTS_WATCH_DIR" no
fi

print_test "Activity log is NOT written into the plugin directory"
if [ -f "$PLUGIN_LOG" ]; then
    check "plugin root left clean (found $PLUGIN_LOG)" no
else
    check "plugin root left clean" yes
fi

print_test "Log directory is created when absent"
new_case 5
run_hook '{"tool_name":"Write","tool_input":{"file_path":"/proj/b.txt"}}'
if [ -d "$PROJECT/logs" ] && [ -f "$LOG" ]; then
    check "logs/ created on demand" yes
else
    check "logs/ created on demand" no
fi

print_test "CLAUDE_NIGHTS_WATCH_DIR is honoured over the working directory"
new_case 6
ALT="$CASE_DIR/elsewhere"
mkdir -p "$ALT"
( cd "$PLUGIN_COPY" && printf '%s' '{"tool_name":"Write","tool_input":{"file_path":"/proj/c.txt"}}' \
    | env CLAUDE_NIGHTS_WATCH_DIR="$ALT" bash "$HOOK" >/dev/null 2>&1 )
if [ -f "$ALT/logs/nights-watch-activity.log" ]; then
    check "log follows CLAUDE_NIGHTS_WATCH_DIR" yes
else
    check "log follows CLAUDE_NIGHTS_WATCH_DIR" no
fi

print_header "Robustness"
print_test "Non-object tool_input does not crash the hook"
new_case 7
run_hook '{"tool_name":"Write","tool_input":"just a string"}'
check "exit 0 on non-object tool_input" "$([ "$HOOK_RC" -eq 0 ] && echo yes || echo no)"

print_test "Missing tool_input does not crash the hook"
new_case 8
run_hook '{"hook_event_name":"PostToolUse","tool_name":"Write"}'
check "exit 0 on missing tool_input" "$([ "$HOOK_RC" -eq 0 ] && echo yes || echo no)"

print_test "Malformed JSON does not crash the hook"
new_case 9
run_hook 'not json at all'
check "exit 0 on malformed input" "$([ "$HOOK_RC" -eq 0 ] && echo yes || echo no)"

print_test "Empty stdin writes nothing"
new_case 10
run_hook ''
if [ -f "$LOG" ]; then
    check "no log created for empty stdin" no
else
    check "no log created for empty stdin" yes
fi
check "exit 0 on empty stdin" "$([ "$HOOK_RC" -eq 0 ] && echo yes || echo no)"

print_test "Hook never blocks: exit 0 across every payload"
new_case 11
ALL_ZERO=yes
for payload in \
    '{"tool_name":"Write","tool_input":{"file_path":"/a"}}' \
    '{"tool_name":"Edit","tool_input":{"file_path":"/b"}}' \
    '{"tool_name":"NotebookEdit","tool_input":{"notebook_path":"/c.ipynb"}}' \
    '{"tool_name":"Bash","tool_input":{"command":"ls"}}' \
    '{"tool_input":{"file_path":"/d"}}' \
    '{}' \
    'garbage' \
    ''; do
    run_hook "$payload"
    [ "$HOOK_RC" -eq 0 ] || ALL_ZERO=no
done
check "every payload exits 0" "$ALL_ZERO"

print_test "Hook stays silent (no stdout, no stderr)"
new_case 12
run_hook '{"tool_name":"Write","tool_input":{"file_path":"/proj/e.txt"}}'
if [ -z "$HOOK_OUT" ] && [ -z "$HOOK_ERR" ]; then
    check "no output on stdout or stderr" yes
else
    check "no output on stdout or stderr (out='$HOOK_OUT' err='$HOOK_ERR')" no
fi

print_header "Audit trail integrity"
print_test "A newline in the path cannot forge an extra log entry"
new_case 13
run_hook '{"tool_name":"Write","tool_input":{"file_path":"/a\n[2026-01-01 00:00:00] Write: /FORGED"}}'
LINES="$(wc -l < "$LOG" 2>/dev/null | tr -d ' ')"
if [ "$LINES" = "1" ]; then
    check "one payload produces exactly one line" yes
else
    check "one payload produces exactly one line (got $LINES)" no
fi

print_test "Forged entry is flattened onto the original line"
# `grep -c` prints 0 and still exits 1 when nothing matches, so capture the
# count without a `|| echo 0` fallback that would append a second line.
FORGED_LINES="$(grep -c '^\[2026-01-01' "$LOG" 2>/dev/null)"
[ -n "$FORGED_LINES" ] || FORGED_LINES=0
if [ "$FORGED_LINES" = "0" ]; then
    check "no line starts with the forged timestamp" yes
else
    check "no line starts with the forged timestamp (got $FORGED_LINES)" no
fi

print_test "Each operation appends rather than truncating"
new_case 14
run_hook '{"tool_name":"Write","tool_input":{"file_path":"/proj/one.txt"}}'
run_hook '{"tool_name":"Edit","tool_input":{"file_path":"/proj/two.txt"}}'
run_hook '{"tool_name":"Write","tool_input":{"file_path":"/proj/three.txt"}}'
LINES="$(wc -l < "$LOG" 2>/dev/null | tr -d ' ')"
if [ "$LINES" = "3" ]; then
    check "three operations produce three lines" yes
else
    check "three operations produce three lines (got $LINES)" no
fi

print_test "Entries carry a timestamp"
if [ -f "$LOG" ] && grep -qE '^\[[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}\]' "$LOG"; then
    check "entries are timestamped" yes
else
    check "entries are timestamped" no
fi

print_header "jq-free fallback"
print_test "Hook records the path with jq absent from PATH"
new_case 15
NOJQ="$(no_jq_path)"
if env PATH="$NOJQ" bash -c 'command -v jq' >/dev/null 2>&1; then
    print_pass "skipped - jq still resolvable in the trimmed PATH"
else
    run_hook '{"tool_name":"Write","tool_input":{"file_path":"/proj/nojq.txt"}}' PATH="$NOJQ"
    if [ -f "$LOG" ] && grep -q 'Write: /proj/nojq.txt' "$LOG"; then
        check "sed fallback records the path" yes
    else
        check "sed fallback records the path (got: $(cat "$LOG" 2>/dev/null | tr '\n' '|'))" no
    fi
fi

print_test "sed fallback reads notebook_path too"
new_case 16
NOJQ="$(no_jq_path)"
run_hook '{"tool_name":"NotebookEdit","tool_input":{"notebook_path":"/proj/nb.ipynb"}}' PATH="$NOJQ"
if [ -f "$LOG" ] && grep -q 'NotebookEdit: /proj/nb.ipynb' "$LOG"; then
    check "sed fallback records notebook_path" yes
else
    check "sed fallback records notebook_path (got: $(cat "$LOG" 2>/dev/null | tr '\n' '|'))" no
fi

echo ""
echo "================================"
echo "Test Summary"
echo "================================"
echo ""
echo "Passed: $PASS"
echo "Failed: $FAIL"
echo "Total:  $((PASS + FAIL))"
echo ""

if [ "$FAIL" -eq 0 ]; then
    echo -e "${GREEN}✅ All activity-hook tests passed!${NC}"
    exit 0
else
    echo -e "${RED}❌ $FAIL test(s) failed${NC}"
    exit 1
fi
