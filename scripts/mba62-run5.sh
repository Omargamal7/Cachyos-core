#!/usr/bin/env bash
# Companion to Cachyos-core Actions run 51967853931 (ISO #5).
# After installing, run as your normal user from a terminal.
# --check is offline. No package installs, boot changes or credential copies.
set -euo pipefail
umask 077

usage() { echo 'Usage: bash mba62-run5.sh [--check | --device-auth]'; }
case "$#:${1-}" in
    0:|1:--device-auth|1:--check) ;;
    1:-h|1:--help) usage; exit 0 ;;
    *) usage >&2; exit 2 ;;
esac

if (( EUID == 0 )); then
    echo "Run this as your desktop user without sudo." >&2
    exit 1
fi
if ! command -v codex >/dev/null; then
    echo "Install the openai-codex package first." >&2
    exit 1
fi
check_system() {
    local k config flag state result=0
    k=$(uname -r)
    printf 'Running kernel  %s\n' "$k"
    if [[ $k != 6.18.42-1-cachyos-bore-mba62 ]]; then
        echo "This differs from the original run 5 kernel. Checking the running kernel."
    fi
    config="/usr/lib/modules/$k/build/.config"
    if [[ -r /proc/config.gz ]]; then
        flag=$(gzip -cd /proc/config.gz | grep -x 'CONFIG_SCHED_BORE=y' || true)
    elif [[ -r $config ]]; then
        flag=$(grep -x 'CONFIG_SCHED_BORE=y' "$config" || true)
    elif [[ -r /boot/config-$k ]]; then
        flag=$(grep -x 'CONFIG_SCHED_BORE=y' "/boot/config-$k" || true)
    else
        flag=''
    fi
    if [[ $flag == CONFIG_SCHED_BORE=y ]]; then
        echo "BORE compiled in  $flag"
    else
        echo "Could not verify CONFIG_SCHED_BORE=y for this kernel." >&2
        result=1
    fi
    if [[ -r /proc/sys/kernel/sched_bore ]]; then
        state=$(< /proc/sys/kernel/sched_bore)
        echo "kernel.sched_bore  $state"
        if [[ $state == 0 ]]; then
            echo "BORE is disabled at runtime." >&2
            result=1
        fi
    fi
    codex --version || return 1
    return "$result"
}
if [[ ${1-} == --check ]]; then
    check_system
    exit 0
fi
if [[ -d /run/archiso/bootmnt ]]; then
    echo "Boot your installed system before signing in. Use --check for a live session." >&2
    exit 1
fi
if codex login status >/dev/null 2>&1; then
    echo "Codex reports an existing login for this user."
    exit 0
fi
if [[ ! -t 0 || ! -t 1 || ! -t 2 ]]; then
    echo "Open a terminal to sign in interactively." >&2
    exit 1
fi

codex login "$@"
if ! codex login status >/dev/null 2>&1; then
    echo "Codex could not confirm the login. Try again from your desktop." >&2
    exit 1
fi
echo "Signed in. Run codex in your project directory."
