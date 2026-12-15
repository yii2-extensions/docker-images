#!/bin/bash
#==============================================================================
# FrankenPHP in the foreground for tini (30-frankenphp.sh, flavor_start), with
# a bound on how long it may take to stop
#
# tini passes SIGTERM, the image's stop signal, to this script, which passes
# it on to FrankenPHP: Caddy stops accepting connections and lets the requests
# in flight finish, however long they take (PHP runs them to the end; Caddy's
# own grace_period would close a client's connection, not stop its PHP), then
# exits with 0. Until then Caddy acts on no other signal: it handles signals
# one at a time, and a second SIGTERM, a SIGINT or a SIGQUIT waits for the
# graceful stop to end. When FrankenPHP still runs FRANKENPHP_STOP_TIMEOUT
# seconds after the stop signal, this script therefore logs one line and sends
# SIGKILL: the requests still running are cut, and their clients get no
# answer. The script then exits with 143, the status of a process the stop
# signal ended, so that the container's status tells a cut request (143) from
# a stop whose requests all finished (0). FRANKENPHP_STOP_TIMEOUT 0 sets no
# bound. Otherwise the script exits with the status of FrankenPHP; other
# signals are passed on.
#
# The entrypoint always exports FRANKENPHP_STOP_TIMEOUT, validated: a number
# of seconds, 0 for no bound.
#==============================================================================
# shellcheck disable=SC2329 # the functions run from the signal traps below
set -u

# The log function of the entrypoint and the colors it uses
source /usr/local/lib/yii2-docker/common/01-globals.sh
source /usr/local/lib/yii2-docker/common/10-log.sh

# Status of a process the stop signal ended (128 plus SIGTERM), as tini reports for one
readonly STATUS_STOPPED=143
# Status of FrankenPHP when SIGKILL ended it (128 plus SIGKILL)
readonly STATUS_KILLED=137

frankenphp_pid=""
# Watchdog that tells this script when FRANKENPHP_STOP_TIMEOUT seconds have passed since the first stop signal
timer=""
expired=false

# Passes a stop signal on to FrankenPHP and starts the watchdog at the first one. Before FrankenPHP runs, the script
# ends instead.
stop() {
    if [[ -z "$frankenphp_pid" ]]; then
        exit "$STATUS_STOPPED"
    fi
    kill "-$1" "$frankenphp_pid" 2>/dev/null || true
    if [[ -z "$timer" ]] && ((FRANKENPHP_STOP_TIMEOUT > 0)); then
        # A process of its own, which signals this script whatever it is waiting for at that moment; ended early, it
        # takes its sleep with it
        (
            trap 'kill "$sleeper" 2>/dev/null; exit 0' TERM
            sleep "$FRANKENPHP_STOP_TIMEOUT" &
            sleeper=$!
            wait "$sleeper" && kill -ALRM "$$"
        ) &
        timer=$!
    fi
}

# The watchdog ran out while FrankenPHP still runs: end it, which cuts the requests in flight.
expire() {
    if [[ "$expired" == true || -z "$frankenphp_pid" ]] || ! kill -0 "$frankenphp_pid" 2>/dev/null; then
        return
    fi
    expired=true
    log WARNING "FrankenPHP was still running ${FRANKENPHP_STOP_TIMEOUT} seconds after the stop signal" \
        "(FRANKENPHP_STOP_TIMEOUT): ending it, which cuts the requests still in flight"
    kill -KILL "$frankenphp_pid" 2>/dev/null || true
}

# Passes another signal on to FrankenPHP, which reacts to it as it would without this script.
forward() {
    if [[ -n "$frankenphp_pid" ]]; then
        kill "-$1" "$frankenphp_pid" 2>/dev/null || true
    fi
}

trap 'stop TERM' TERM
trap 'stop INT' INT
trap 'expire' ALRM
trap 'forward HUP' HUP
trap 'forward QUIT' QUIT
trap 'forward USR1' USR1
trap 'forward USR2' USR2

frankenphp "$@" &
frankenphp_pid=$!

# wait returns the status of FrankenPHP, also when it had already exited. A trapped signal interrupts it with a status
# above 128: while FrankenPHP still runs, wait again. When FrankenPHP is gone by then, that status is either its own (a
# signal ended it) or the interruption's, FrankenPHP having exited right after it: bash remembers the status of a child,
# so one more wait gives the real one (127 from a bash that forgets a status once collected: keep the first).
while :; do
    wait "$frankenphp_pid"
    status=$?
    if ((status <= 128)); then
        break
    fi
    if kill -0 "$frankenphp_pid" 2>/dev/null; then
        continue
    fi
    wait "$frankenphp_pid" 2>/dev/null
    remembered=$?
    if ((remembered != 127)); then
        status=$remembered
    fi
    break
done

if [[ -n "$timer" ]]; then
    kill "$timer" 2>/dev/null || true
fi

# SIGKILL from the watchdog ended FrankenPHP
if [[ "$expired" == true ]] && ((status == STATUS_KILLED)); then
    exit "$STATUS_STOPPED"
fi

exit "$status"
