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
# Process that counts ROADRUNNER_STOP_TIMEOUT down from the first stop signal; "expired" once it has run out
timer=""
signalled=false

# Passes a stop signal on to RoadRunner and starts the countdown at the first one; a second stop signal, from tini or
# from the end of the countdown, makes RoadRunner exit at once. Before RoadRunner runs, the script ends instead.
stop() {
    signalled=true
    if [[ -z "$rr_pid" ]]; then
        exit "$STATUS_STOPPED"
    fi
    kill "-$1" "$rr_pid" 2>/dev/null || true
    if [[ -z "$timer" ]] && ((ROADRUNNER_STOP_TIMEOUT > 0)); then
        sleep "$ROADRUNNER_STOP_TIMEOUT" &
        timer=$!
    fi
}

# Passes another signal on to RoadRunner, which reacts to it as it would without this script.
forward() {
    signalled=true
    if [[ -n "$rr_pid" ]]; then
        kill "-$1" "$rr_pid" 2>/dev/null || true
    fi
}

trap 'stop TERM' TERM
trap 'stop INT' INT
trap 'forward HUP' HUP
trap 'forward QUIT' QUIT
trap 'forward USR1' USR1
trap 'forward USR2' USR2

rr "$@" &
rr_pid=$!

# A trapped signal interrupts wait with a status above 128 and leaves "finished" unset: wait again. The countdown ending
# before RoadRunner means it still runs: end it, and wait for its status.
while :; do
    signalled=false
    if [[ "$timer" =~ ^[0-9]+$ ]]; then
        wait -n -p finished "$rr_pid" "$timer"
    else
        wait -n -p finished "$rr_pid"
    fi
    status=$?
    finished="${finished-}"
    if [[ -n "$finished" && "$finished" == "$timer" ]]; then
        timer=expired
        log WARNING "RoadRunner was still running ${ROADRUNNER_STOP_TIMEOUT} seconds after the stop signal" \
            "(ROADRUNNER_STOP_TIMEOUT): ending it, which cuts the requests still in flight"
        kill -TERM "$rr_pid" 2>/dev/null || true
        continue
    fi
    if [[ -z "$finished" && "$signalled" == true ]]; then
        continue
    fi
    break
done

if [[ "$timer" =~ ^[0-9]+$ ]]; then
    kill "$timer" 2>/dev/null || true
fi

# RoadRunner reports 1 when it was forced to exit, the status of a stop that outlasted its grace period
if [[ "$timer" == expired ]] && ((status == 1)); then
    exit "$STATUS_STOPPED"
fi

exit "$status"
