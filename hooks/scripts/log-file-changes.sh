#!/bin/bash

# Hook: Log file changes after Write/Edit operations
# Tracks significant modifications for task execution audit trail
#
# Claude Code delivers hook input as JSON on stdin — it does NOT export the
# tool call as an environment variable. Reading the CLAUDE_TOOL_USE variable
# therefore logged an empty value for every single operation.
#
# Input schema (PostToolUse):
#   { "hook_event_name": "PostToolUse", "tool_name": "Write",
#     "tool_input": { "file_path": "/abs/path" }, "cwd": "/project", ... }
# NotebookEdit carries the path as "notebook_path" instead.

TASK_DIR="${CLAUDE_NIGHTS_WATCH_DIR:-$(pwd)}"
ACTIVITY_LOG="$TASK_DIR/logs/nights-watch-activity.log"

# Always drain stdin, even on the early-exit paths below: a hook that exits
# without reading its input leaves Claude Code writing into a closed pipe,
# which surfaces as a spurious hook error.
INPUT="$(cat 2>/dev/null || true)"

# Nothing to record — stay silent rather than appending an empty line.
[ -n "$INPUT" ] || exit 0

HAVE_JQ=0
command -v jq >/dev/null 2>&1 && HAVE_JQ=1

# Portable fallback for hosts without jq. BSD sed has no \| alternation in
# BRE, so each key is matched on its own pass.
sed_key() {
    printf '%s' "$INPUT" \
        | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\([^\"]*\)\".*/\1/p" \
        | head -n 1
}

if [ "$HAVE_JQ" = "1" ]; then
    # `objects` keeps a non-object tool_input (a bare string, say) from making
    # jq fail; Write/Edit use file_path, NotebookEdit uses notebook_path.
    TOOL_NAME="$(printf '%s' "$INPUT" | jq -r '.tool_name // empty' 2>/dev/null)"
    FILE_PATH="$(printf '%s' "$INPUT" \
        | jq -r '.tool_input | objects | (.file_path // .notebook_path) // empty' 2>/dev/null)"
else
    TOOL_NAME="$(sed_key 'tool_name')"
    FILE_PATH="$(sed_key 'file_path')"
    [ -n "$FILE_PATH" ] || FILE_PATH="$(sed_key 'notebook_path')"
fi

# Nothing identifiable in the payload — a hook must never block the session.
[ -n "$TOOL_NAME$FILE_PATH" ] || exit 0

# Keep one operation per line: a path containing a newline must not be able
# to forge extra entries in the audit trail.
TOOL_NAME="$(printf '%s' "$TOOL_NAME" | tr '\n\r' '  ')"
FILE_PATH="$(printf '%s' "$FILE_PATH" | tr '\n\r' '  ')"

# The log lives with the project's other logs, not in the plugin directory —
# a marketplace-installed plugin root is shared by every project and may be
# read-only, which silently discarded the trail.
if mkdir -p "$(dirname "$ACTIVITY_LOG")" 2>/dev/null; then
    printf '[%s] %s: %s\n' \
        "$(date '+%Y-%m-%d %H:%M:%S')" \
        "${TOOL_NAME:-unknown}" \
        "${FILE_PATH:-<no path>}" \
        >> "$ACTIVITY_LOG" 2>/dev/null
fi

# Silent operation - don't interrupt Claude's workflow
exit 0
