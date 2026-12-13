#!/bin/bash
#==============================================================================
# RoadRunner in the foreground for tini (30-road-runner.sh, flavor_start),
# with a bound on how long it may take to stop
#
# tini passes SIGTERM, the image's stop signal, to this script, which passes
# it on to RoadRunner: RoadRunner stops accepting connections and lets the
# requests in flight finish, however long they take (endure.grace_period,
# ROADRUNNER_GRACE_PERIOD, bounds its plugins, not a running request). When
# RoadRunner still runs ROADRUNNER_STOP_TIMEOUT seconds after the stop signal,
# this script logs one line and sends SIGTERM again, on which RoadRunner exits
# at once ("exit forced"): the requests still running are cut, their clients
# get no answer, and the workers running them end with the container. The
# script then exits with 143, the status of a process the stop signal ended,
# so that the container's status tells a cut request (143) from a stop whose
# requests all finished (0, or RoadRunner's own 1 when one of them outlasted
# the grace period). ROADRUNNER_STOP_TIMEOUT 0 sets no bound. Otherwise the
# script exits with the status of RoadRunner; other signals are passed on.
#
# The entrypoint always exports ROADRUNNER_STOP_TIMEOUT, validated: a number
# of seconds, 0 or not shorter than ROADRUNNER_GRACE_PERIOD.
#==============================================================================
# shellcheck disable=SC2329 # the functions run from the signal traps below
set -u

# The log function of the entrypoint and the colors it uses
source /usr/local/lib/yii2-docker/common/01-globals.sh
source /usr/local/lib/yii2-docker/common/10-log.sh

# Status of a process the stop signal ended (128 plus SIGTERM), as tini reports for one
readonly STATUS_STOPPED=143

rr_pid=""
# Watchdog that tells this script when ROADRUNNER_STOP_TIMEOUT seconds have passed since the first stop signal
timer=""
expired=false

# Passes a stop signal on to RoadRunner and starts the watchdog at the first one; a second stop signal, from tini or
# from the watchdog, makes RoadRunner exit at once. Before RoadRunner runs, the script ends instead.
stop() {
    if [[ -z "$rr_pid" ]]; then
        exit "$STATUS_STOPPED"
    fi
    kill "-$1" "$rr_pid" 2>/dev/null || true
    if [[ -z "$timer" ]] && ((ROADRUNNER_STOP_TIMEOUT > 0)); then
        # A process of its own, which signals this script whatever it is waiting for at that moment; ended early, it
        # takes its sleep with it
        (
            trap 'kill "$sleeper" 2>/dev/null; exit 0' TERM
            sleep "$ROADRUNNER_STOP_TIMEOUT" &
            sleeper=$!
            wait "$sleeper" && kill -ALRM "$$"
        ) &
        timer=$!
    fi
}

# The watchdog ran out while RoadRunner still runs: end it, which cuts the requests in flight.
expire() {
    if [[ "$expired" == true || -z "$rr_pid" ]] || ! kill -0 "$rr_pid" 2>/dev/null; then
        return
    fi
    expired=true
    log WARNING "RoadRunner was still running ${ROADRUNNER_STOP_TIMEOUT} seconds after the stop signal" \
        "(ROADRUNNER_STOP_TIMEOUT): ending it, which cuts the requests still in flight"
    kill -TERM "$rr_pid" 2>/dev/null || true
}

# Passes another signal on to RoadRunner, which reacts to it as it would without this script.
forward() {
    if [[ -n "$rr_pid" ]]; then
        kill "-$1" "$rr_pid" 2>/dev/null || true
    fi
}

trap 'stop TERM' TERM
trap 'stop INT' INT
trap 'expire' ALRM
trap 'forward HUP' HUP
trap 'forward QUIT' QUIT
trap 'forward USR1' USR1
trap 'forward USR2' USR2

rr "$@" &
rr_pid=$!

# wait returns the status of RoadRunner, also when it had already exited. A trapped signal interrupts it with a status
# above 128: while RoadRunner still runs, wait again. When RoadRunner is gone by then, that status is either its own (a
# signal ended it) or the interruption's, RoadRunner having exited right after it: bash remembers the status of a child,
# so one more wait gives the real one (127 from a bash that forgets a status once collected: keep the first).
while :; do
    wait "$rr_pid"
    status=$?
    if ((status <= 128)); then
        break
    fi
    if kill -0 "$rr_pid" 2>/dev/null; then
        continue
    fi
    wait "$rr_pid" 2>/dev/null
    remembered=$?
    if ((remembered != 127)); then
        status=$remembered
    fi
    break
done

if [[ -n "$timer" ]]; then
    kill "$timer" 2>/dev/null || true
fi

# RoadRunner reports 1 when it was forced to exit, the status of a stop that outlasted its grace period
if [[ "$expired" == true ]] && ((status == 1)); then
    exit "$STATUS_STOPPED"
fi

exit "$status"
