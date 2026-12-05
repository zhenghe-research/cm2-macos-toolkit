# Adds the hooks of examples/claude-code-hooks.json to a Claude Code settings object and keeps
# every other setting and hook. A group that is already present is not added again.
# Usage: jq -s -f examples/merge-hooks.jq ~/.claude/settings.json examples/claude-code-hooks.json
.[0] as $settings
| .[1].hooks as $add
| $settings
| .hooks = reduce ($add | to_entries[]) as $e (($settings.hooks // {});
    (.[$e.key] // []) as $current
    | .[$e.key] = $current + [$e.value[] | select(. as $group | any($current[]; . == $group) | not)])
