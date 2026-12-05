#!/bin/bash
# Claude Code hook: records this session's state for cm2-lightd (Creator Micro 2 status light).
# It only writes small files, prints nothing and always exits 0, because a Stop hook
# that exits 2 would make Claude Code keep working. Events and arguments: see README.md.
state=$1
input=$(cat)
field() { plutil -extract "$1" raw -o - - <<<"$input" 2>/dev/null; }
id=$(field session_id) || exit 0
[[ $id =~ ^[A-Za-z0-9_-]+$ ]] || exit 0
event=$(field hook_event_name)
agent=$(field agent_id)

umask 077
dir="$HOME/.local/state/cm2-lights/sessions"
mkdir -p "$dir" 2>/dev/null || exit 0
file="$dir/$id"
# Dot files are ignored by cm2-lightd. This one names the tool call a waiting state belongs to.
wait_file="$dir/.$id.wait"
current=$(cat "$file" 2>/dev/null)

write() {
    local tmp="$dir/.$id.$$"
    printf '%s' "$1" >"$tmp" 2>/dev/null && mv -f "$tmp" "$file" 2>/dev/null
}
# PermissionRequest carries no tool_use_id, so the tool name and input identify the call.
call_key() {
    { field tool_name; plutil -extract tool_input json -o - - <<<"$input" 2>/dev/null; } | shasum | cut -c1-40
}

case $state in
    end)
        rm -f "$file" "$wait_file"
        exit 0 ;;
    clear)
        # No Stop event follows an interrupt, so the idle notice ends a turn that is still marked active.
        [[ $current == running || $current == waiting ]] && rm -f "$file" "$wait_file"
        exit 0 ;;
    waiting)
        call_key >"$wait_file" 2>/dev/null
        write waiting
        exit 0 ;;
    done | error)
        rm -f "$wait_file"
        write "$state"
        exit 0 ;;
esac

# running: other tool calls, including parallel ones and subagents, must not hide a waiting state.
# Only the call that was waiting, or a finished batch or new prompt of the main session, ends it.
if [[ $current == waiting ]]; then
    if [[ $event == PostToolUse* && $(call_key) == "$(cat "$wait_file" 2>/dev/null)" ]] ||
        [[ -z $agent && ($event == PostToolBatch || $event == UserPromptSubmit) ]]; then
        rm -f "$wait_file"
        write running
    fi
    exit 0
fi
# A subagent's tool calls keep a long turn alive, but must not turn a finished main session back to running.
if [[ -n $agent ]]; then
    [[ $current == running ]] && touch "$file" 2>/dev/null
    exit 0
fi
write running
exit 0
