#!/bin/bash
#
# FPPD callback entry point — the fast path in front of callbacks.py.
# (FPP looks for callbacks.sh before callbacks.py.)
#
# fppd waitpid()s on this script, for "playing" even between the start of a
# track's audio and the start of its sequence: every moment spent here is a
# moment the lights are late. Starting a Python interpreter just to forward
# one event takes a second or more on a busy single-core board, so the event
# is written to falconbeatd's FIFO with shell builtins only — and from a
# background child, so that not even a stuck daemon can hold fppd up.
# Everything unusual is left to callbacks.py, also in the background.

LC_ALL=C
NOW=${EPOCHREALTIME:-}      # when fppd dispatched the callback

TYPE= DATA= LIST= LAST=
while [ $# -gt 0 ]; do
    case "$1" in
        --list) LIST=1 ;;
        --type) TYPE=$2; shift ;;
        --data) DATA=$2; shift ;;
        *)      LAST=$1 ;;
    esac
    shift
done

if [ -n "$LIST" ]; then
    echo "media,playlist,lifecycle"
    exit 0
fi

MEDIADIR=${MEDIADIR:-/home/fpp/media}
PLUGIN=fpp-plugin-FalconBeat
DATADIR=$MEDIADIR/plugindata/$PLUGIN
FIFO=$DATADIR/falconbeatd.fifo
HERE=${BASH_SOURCE[0]%/*}

# Off in the settings: nothing to forward, nothing to start.
ENABLED=
while IFS= read -r line || [ -n "$line" ]; do
    [[ $line =~ ^enabled[[:space:]]*=[[:space:]]*\"?1 ]] && ENABLED=1
done 2>/dev/null < "$MEDIADIR/config/plugin.$PLUGIN"
[ -n "$ENABLED" ] || exit 0

daemon_alive() {
    local pid= cmd=()
    [ -p "$FIFO" ] || return 1
    read -r pid 2>/dev/null < "$DATADIR/falconbeatd.pid"
    [ -n "$pid" ] || return 1
    # Not just any process that inherited a dead daemon's pid.
    mapfile -d '' -t cmd 2>/dev/null < "/proc/$pid/cmdline"
    [[ "${cmd[*]}" == *falconbeatd* ]]
}

slow_path() {
    setsid /usr/bin/python3 "$HERE/callbacks.py" "$@" \
        </dev/null >/dev/null 2>&1 &
    exit 0
}

case "$TYPE" in
    media|playlist)
        daemon_alive || slow_path --type "$TYPE" --data "$DATA"
        [ -n "$NOW" ] || slow_path --type "$TYPE" --data "$DATA"
        DATA=${DATA//[$'\r\n']/ }
        [ -n "$DATA" ] || DATA="{}"
        LINE="{\"cb_type\":\"$TYPE\",\"ts\":$NOW,\"data\":$DATA}"
        # <> never blocks on open. The lock keeps two events apart that are
        # larger than the kernel's atomic pipe write (4 KB).
        {
            exec 3<>"$FIFO" || exit 0
            flock -w 2 3
            printf '%s\n' "$LINE" >&3
        } </dev/null >/dev/null 2>&1 &
        ;;
    lifecycle)
        slow_path --type lifecycle "${DATA:-$LAST}"
        ;;
esac
exit 0
