#!/bin/bash
# Synthetic tests for lights/cm2-state.sh under a temporary HOME: running, waiting, parallel tools,
# subagents, clear and end. Nothing outside the temporary directory is read or written.
set -uo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
# shellcheck source=tests/lib.sh
. "$repo/tests/lib.sh"
tmp_root=${TMPDIR:-/tmp}
home=$(mktemp -d "${tmp_root%/}/cm2-state-test.XXXXXX")
trap 'rm -rf "$home"' EXIT
dir="$home/.local/state/cm2-lights/sessions"

# hook STATE JSON: runs the hook as Claude Code would; it must print nothing and exit 0.
hook() {
    local out rc
    out=$(printf '%s' "$2" | HOME="$home" /bin/bash "$repo/lights/cm2-state.sh" "$1")
    rc=$?
    [[ $rc == 0 && -z $out ]] || fail "hook $1 printed '$out' and exited $rc"
}
state_of() { cat "$dir/$1" 2>/dev/null || echo "<none>"; }

bash_call='"tool_name":"Bash","tool_input":{"command":"make test"}'
read_call='"tool_name":"Read","tool_input":{"file_path":"notes.txt"}'

hook running '{"session_id":"s1","hook_event_name":"UserPromptSubmit"}'
expect "a prompt sets running" "$(state_of s1)" running
expect "the sessions directory is private" "$(stat -f %Lp "$dir")" 700
expect "state files are private" "$(stat -f %Lp "$dir/s1")" 600

hook waiting "{\"session_id\":\"s1\",\"hook_event_name\":\"PermissionRequest\",$bash_call}"
expect "a permission request sets waiting" "$(state_of s1)" waiting
check "the waited call is recorded" test -s "$dir/.s1.wait"

hook running "{\"session_id\":\"s1\",\"hook_event_name\":\"PostToolUse\",$read_call,\"tool_response\":{}}"
expect "a parallel tool keeps waiting" "$(state_of s1)" waiting
hook running '{"session_id":"s1","hook_event_name":"PostToolBatch","agent_id":"sub-1"}'
expect "a subagent's batch keeps waiting" "$(state_of s1)" waiting
hook running "{\"session_id\":\"s1\",\"hook_event_name\":\"PostToolUse\",\"agent_id\":\"sub-1\",$read_call}"
expect "a subagent's tool keeps waiting" "$(state_of s1)" waiting

hook running "{\"session_id\":\"s1\",\"hook_event_name\":\"PostToolUse\",$bash_call,\"tool_response\":{\"stdout\":\"ok\"}}"
expect "the waited call ends waiting" "$(state_of s1)" running
check "the wait record is removed" test ! -e "$dir/.s1.wait"

hook waiting "{\"session_id\":\"s1\",\"hook_event_name\":\"PermissionRequest\",$bash_call}"
hook running "{\"session_id\":\"s1\",\"hook_event_name\":\"PostToolUseFailure\",$bash_call,\"error\":\"exit 1\"}"
expect "a failed waited call ends waiting" "$(state_of s1)" running

hook waiting '{"session_id":"s1","hook_event_name":"PreToolUse","tool_name":"AskUserQuestion","tool_input":{"questions":[{"question":"Which one?"}]},"tool_use_id":"t-1"}'
expect "a question sets waiting" "$(state_of s1)" waiting
hook running '{"session_id":"s1","hook_event_name":"PostToolBatch"}'
expect "the main session's batch ends waiting" "$(state_of s1)" running

hook waiting "{\"session_id\":\"s1\",\"hook_event_name\":\"PermissionRequest\",$bash_call}"
hook running '{"session_id":"s1","hook_event_name":"UserPromptSubmit"}'
expect "a new prompt ends waiting" "$(state_of s1)" running

hook done '{"session_id":"s1","hook_event_name":"Stop"}'
expect "stop sets done" "$(state_of s1)" done
hook running "{\"session_id\":\"s1\",\"hook_event_name\":\"PostToolUse\",\"agent_id\":\"sub-2\",$read_call}"
expect "a subagent does not turn a finished session back to running" "$(state_of s1)" done

hook running '{"session_id":"s2","hook_event_name":"UserPromptSubmit"}'
touch -t 202001010000 "$dir/s2"
before=$(stat -f %m "$dir/s2")
hook running "{\"session_id\":\"s2\",\"hook_event_name\":\"PostToolUse\",\"agent_id\":\"sub-3\",$read_call}"
check "a subagent keeps a running session alive" test "$(stat -f %m "$dir/s2")" -gt "$before"
expect "and leaves it running" "$(state_of s2)" running
expect "sessions are independent" "$(state_of s1)" done

hook clear '{"session_id":"s2","hook_event_name":"Notification","notification_type":"idle_prompt"}'
expect "the idle notice clears a running session" "$(state_of s2)" "<none>"
hook clear '{"session_id":"s1","hook_event_name":"Notification","notification_type":"idle_prompt"}'
expect "the idle notice keeps a finished session" "$(state_of s1)" done
hook waiting "{\"session_id\":\"s3\",\"hook_event_name\":\"PermissionRequest\",$bash_call}"
hook clear '{"session_id":"s3","hook_event_name":"Notification","notification_type":"idle_prompt"}'
expect "the idle notice clears a waiting session" "$(state_of s3)" "<none>"
check "with its wait record" test ! -e "$dir/.s3.wait"

hook error '{"session_id":"s4","hook_event_name":"StopFailure"}'
expect "a failed turn sets error" "$(state_of s4)" error
hook end '{"session_id":"s4","hook_event_name":"SessionEnd"}'
expect "session end removes the state" "$(state_of s4)" "<none>"
hook end '{"session_id":"s1","hook_event_name":"SessionEnd"}'

hook running '{"session_id":"../escape","hook_event_name":"UserPromptSubmit"}'
hook running '{"session_id":"a b","hook_event_name":"UserPromptSubmit"}'
hook running 'not json'
hook running '{"hook_event_name":"UserPromptSubmit"}'
check "bad or missing session ids write nothing" test ! -e "$home/.local/state/cm2-lights/escape"
expect "no stray files are left" "$(ls -A "$dir" | tr '\n' ' ')" ""

finish
