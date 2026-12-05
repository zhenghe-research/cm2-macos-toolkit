#!/bin/bash
# Removes what install.sh installed: cm2-lightd, the hook script, the LaunchAgent plist, the session
# states and the log. Keymap backups (~/.local/state/cm2-config-backup) stay. It never edits
# ~/.claude/settings.json: remove the cm2-state.sh entries there yourself (see README.md).
#
# Usage: ./uninstall.sh [--home DIR] [--unload] [--dry-run]
#   --home DIR  uninstall from DIR instead of $HOME (or set CM2_HOME), e.g. a test directory
#   --unload    stop the LaunchAgent first; only for your own home directory
#   --dry-run   print what would be removed and change nothing
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/common.sh
. "$here/lib/common.sh"

home_arg=${CM2_HOME:-$HOME}
unload=0
dry=0
while (($#)); do
    case $1 in
        --home) [[ $# -ge 2 ]] || die "--home needs a directory"; home_arg=$2; shift 2 ;;
        --unload) unload=1; shift ;;
        --dry-run) dry=1; shift ;;
        -h | --help) awk 'NR == 1 { next } /^#/ { print; next } { exit }' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done
set_paths "$home_arg"
own_home=0
if is_account_home; then own_home=1; fi
if ((unload && !own_home)); then die "--unload only works for your own home directory, not $target_home"; fi

# Check everything before removing anything.
if [[ -e $plist || -L $plist ]]; then
    [[ -f $plist && ! -L $plist ]] || die "not a regular file: $plist"
    found=$(plutil -extract Label raw -o - "$plist" 2>/dev/null || true)
    [[ $found == "$label" ]] || die "$plist belongs to ${found:-something else}, not $label; left as is"
fi
for f in "$lightd" "$hook" "$log"; do
    [[ ! -e $f && ! -L $f ]] || [[ -f $f && ! -L $f ]] || die "not a regular file: $f"
done
[[ ! -L $state_root ]] || die "not a directory: $state_root"
if ((own_home && !unload)) && is_loaded; then
    die "$label is loaded; run ./uninstall.sh --unload to stop it first"
fi

targets=()
for f in "$plist" "$lightd" "$hook" "$log"; do
    if [[ -e $f ]]; then targets+=("$f"); fi
done
if [[ -d $state_root ]]; then targets+=("$state_root"); fi

if ((dry)); then
    echo "dry run, nothing is changed. uninstall.sh would:"
    if ((unload)); then echo "  stop    $label with launchctl"; fi
    if ((${#targets[@]})); then
        for f in "${targets[@]}"; do echo "  remove  $f"; done
    else
        echo "  find nothing to remove under $target_home"
    fi
    exit 0
fi

if ((unload)); then
    launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
    wait_unloaded
    echo "stopped $label"
fi
if ((${#targets[@]})); then
    for f in "${targets[@]}"; do
        if [[ -d $f ]]; then rm -rf "$f"; else rm -f "$f"; fi
        echo "removed $f"
    done
else
    echo "nothing to remove under $target_home"
fi

cat <<EOF

Still to do by hand:
  1. Remove the hook entries whose command contains cm2-state.sh from ~/.claude/settings.json
     (back it up first and check the JSON afterwards), then restart running sessions.
  2. Remove cm2-lightd from System Settings > Privacy & Security > Input Monitoring.
EOF
