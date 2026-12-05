#!/bin/bash
# Installs the Creator Micro 2 status light for one user: builds cm2-lightd, copies the Claude Code
# hook script and renders the LaunchAgent. It never edits ~/.claude/settings.json (merge
# examples/claude-code-hooks.json yourself, see README.md) and only calls launchctl with --load.
#
# Usage: ./install.sh [--home DIR] [--load] [--dry-run]
#   --home DIR  install under DIR instead of $HOME (or set CM2_HOME), e.g. a test directory
#   --load      (re)start the LaunchAgent afterwards; only for your own home directory
#   --dry-run   print what would be done and change nothing
# Environment: SWIFTC (default: swiftc)
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
# shellcheck source=lib/common.sh
. "$here/lib/common.sh"

home_arg=${CM2_HOME:-$HOME}
load=0
dry=0
while (($#)); do
    case $1 in
        --home) [[ $# -ge 2 ]] || die "--home needs a directory"; home_arg=$2; shift 2 ;;
        --load) load=1; shift ;;
        --dry-run) dry=1; shift ;;
        -h | --help) awk 'NR == 1 { next } /^#/ { print; next } { exit }' "$0"; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done
set_paths "$home_arg"
own_home=0
if is_account_home; then own_home=1; fi
if ((load && !own_home)); then die "--load only works for your own home directory, not $target_home"; fi

swiftc=${SWIFTC:-swiftc}
src_lightd="$here/lights/cm2-lightd.swift"
src_hook="$here/lights/cm2-state.sh"
template="$here/lights/$label.plist.template"
for f in "$src_lightd" "$src_hook" "$template"; do [[ -f $f ]] || die "missing $f"; done

if ((dry)); then
    echo "dry run, nothing is changed. install.sh would:"
    echo "  build   $src_lightd -> $lightd"
    echo "  copy    $src_hook -> $hook"
    echo "  render  $template -> $plist"
    echo "  create  $state_root/sessions"
    if ((load)); then echo "  start   $label with launchctl"; fi
    exit 0
fi

tmp_root=${TMPDIR:-/tmp}
stage=$(mktemp -d "${tmp_root%/}/cm2-install.XXXXXX")
cleanup() {
    rm -f "$stage/cm2-lightd" "$stage/plist"
    rmdir "$stage" 2>/dev/null || true
}
trap cleanup EXIT

# Build and render first, so a failure leaves nothing half installed.
"$swiftc" -O -swift-version 5 -o "$stage/cm2-lightd" "$src_lightd"
[[ -s $stage/cm2-lightd ]] || die "the build produced no binary"
text=$(cat "$template")
text=${text//@CM2_LIGHTD@/$lightd}
text=${text//@CM2_LOG@/$log}
[[ $text != *@CM2_* ]] || die "unrendered placeholder in $template"
printf '%s\n' "$text" >"$stage/plist"
plutil -lint "$stage/plist" >/dev/null || die "the rendered plist does not lint"
[[ $(plutil -extract Label raw -o - "$stage/plist") == "$label" ]] || die "plist label mismatch"
[[ $(plutil -extract ProgramArguments.0 raw -o - "$stage/plist") == "$lightd" ]] || die "plist program mismatch"
[[ $(plutil -extract StandardErrorPath raw -o - "$stage/plist") == "$log" ]] || die "plist log path mismatch"

mkdir -p "$(dirname "$lightd")" "$(dirname "$hook")" "$(dirname "$plist")" "$(dirname "$log")"
(umask 077 && mkdir -p "$state_root/sessions")
install -m 755 "$stage/cm2-lightd" "$lightd"
install -m 755 "$src_hook" "$hook"
install -m 644 "$stage/plist" "$plist"
echo "installed $lightd"
echo "installed $hook"
echo "installed $plist"

if ((load)); then
    launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
    wait_unloaded
    launchctl bootstrap "gui/$(id -u)" "$plist"
    echo "started $label"
elif ((own_home)) && is_loaded; then
    echo "note: $label is loaded and still runs the previous build; restart it with ./install.sh --load"
fi

cat <<EOF

Next steps:
  1. Merge the hooks into ~/.claude/settings.json: see "Claude Code hooks" in README.md.
  2. Bluetooth only: add $lightd under System Settings > Privacy & Security >
     Input Monitoring. After every rebuild, remove it there with "-" and add it again.
EOF
if ((!load)); then
    if ((own_home)); then
        echo "  3. Start it: ./install.sh --load"
    else
        echo "  3. This is not your own home directory, so nothing was started."
    fi
fi
