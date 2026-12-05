# Shared by install.sh and uninstall.sh: target home, installed paths and the launchctl guard.
# shellcheck shell=bash
label=local.cm2-lights

die() {
    echo "error: $*" >&2
    exit 1
}

# Sets every installed path from the target home directory.
set_paths() {
    local home=$1 bad=$'\n\t"&<>'
    [[ $home == /* ]] || die "home must be an absolute path: $home"
    [[ -d $home && ! -L $home ]] || die "home is not a directory: $home"
    [[ $home != *["$bad"]* ]] || die "unsupported character in home path: $home"
    target_home=$(cd "$home" && pwd -P)
    lightd="$target_home/.local/bin/cm2-lightd"
    hook="$target_home/.claude/hooks/cm2-state.sh"
    state_root="$target_home/.local/state/cm2-lights"
    plist="$target_home/Library/LaunchAgents/$label.plist"
    log="$target_home/Library/Logs/cm2-lightd.log"
}

# launchctl acts on the logged-in user whatever HOME says, so it is only used when the target is
# that user's own home directory. Any other target (a test directory) never reaches launchctl.
is_account_home() {
    local account
    account=$(id -P | cut -d: -f9)
    [[ -n $account && -d $account ]] || return 1
    [[ $(cd "$account" && pwd -P) == "$target_home" ]]
}

is_loaded() {
    launchctl print "gui/$(id -u)/$label" >/dev/null 2>&1
}

wait_unloaded() {
    local _
    for _ in $(seq 40); do
        is_loaded || return 0
        sleep 0.25
    done
    die "$label is still loaded"
}
