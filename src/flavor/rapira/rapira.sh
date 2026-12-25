#!/bin/bash
#==============================================================================
# Rapira in the foreground for tini (30-rapira.sh, flavor_start), with a bound
# on how long it may take to stop
#
# tini passes SIGTERM, the image's stop signal, to this script, which passes
# it on to Rapira: Rapira stops accepting connections, lets the requests in
# flight finish and exits with 0. Its own deadline (server.stop_timeout_secs)
# cuts them and exits with 0 as well, so the entrypoint sets it later than the
# bound of this script: when Rapira still runs RAPIRA_STOP_TIMEOUT seconds
# after the stop signal, this script logs one line and sends SIGTERM again, on
# which Rapira exits at once with 130, whatever PHP is doing: the requests
# still running are cut, and their clients get no answer. The script then
# exits with 143, the status of a process the stop signal ended, so that the
# container's status tells a cut request (143) from a stop whose requests all
# finished (0). RAPIRA_STOP_TIMEOUT 0 sets no bound. Otherwise the script exits
# with the status of Rapira; other signals are passed on.
#
# The entrypoint always exports RAPIRA_STOP_TIMEOUT, validated: a number of
# seconds, 0 for no bound.
#==============================================================================
# shellcheck disable=SC2329 # the functions run from the signal traps below
set -u

# The log function of the entrypoint and the colors it uses
source /usr/local/lib/yii2-docker/common/01-globals.sh
source /usr/local/lib/yii2-docker/common/10-log.sh

# Status of a process the stop signal ended (128 plus SIGTERM), as tini reports for one
readonly STATUS_STOPPED=143
# Status of Rapira when a second stop signal ended it
readonly STATUS_FORCED=130

rapira_pid=""
# Watchdog that tells this script when RAPIRA_STOP_TIMEOUT seconds have passed since the first stop signal
timer=""

# Passes a stop signal on to Rapira and starts the watchdog at the first one. Before Rapira runs, the script ends
# instead.
stop() {
    if [[ -z "$rapira_pid" ]]; then
        exit "$STATUS_STOPPED"
    fi
    kill "-$1" "$rapira_pid" 2>/dev/null || true
    if [[ -z "$timer" ]] && ((RAPIRA_STOP_TIMEOUT > 0)); then
        # A process of its own, which signals this script whatever it is waiting for at that moment; ended early, it
        # takes its sleep with it
        (
            trap 'kill "$sleeper" 2>/dev/null; exit 0' TERM
            sleep "$RAPIRA_STOP_TIMEOUT" &
            sleeper=$!
            wait "$sleeper" && kill -ALRM "$$"
        ) &
        timer=$!
    fi
}

# The watchdog ran out while Rapira still runs: a second stop signal ends it, which cuts the requests in flight.
expire() {
    if [[ -z "$rapira_pid" ]] || ! kill -0 "$rapira_pid" 2>/dev/null; then
        return
    fi
    log WARNING "Rapira was still running ${RAPIRA_STOP_TIMEOUT} seconds after the stop signal" \
        "(RAPIRA_STOP_TIMEOUT): ending it, which cuts the requests still in flight"
    kill -TERM "$rapira_pid" 2>/dev/null || true
}

# Passes another signal on to Rapira, which reacts to it as it would without this script.
forward() {
    if [[ -n "$rapira_pid" ]]; then
        kill "-$1" "$rapira_pid" 2>/dev/null || true
    fi
}

trap 'stop TERM' TERM
trap 'stop INT' INT
trap 'stop QUIT' QUIT
trap 'expire' ALRM
trap 'forward HUP' HUP
trap 'forward USR1' USR1
trap 'forward USR2' USR2

# A session of its own: Ctrl+C on a terminal would otherwise reach Rapira twice, from the terminal and from this
# script, and the second signal cuts the requests in flight
setsid rapira "$@" &
rapira_pid=$!

# A trapped signal interrupts wait with a status above 128. When Rapira is gone by then, one more wait tells its own
# status from the interruption's (127 from a bash that forgets a status once collected: keep the first).
while :; do
    wait "$rapira_pid"
    status=$?
    if ((status <= 128)); then
        break
    fi
    if kill -0 "$rapira_pid" 2>/dev/null; then
        continue
    fi
    wait "$rapira_pid" 2>/dev/null
    remembered=$?
    if ((remembered != 127)); then
        status=$remembered
    fi
    break
done

if [[ -n "$timer" ]]; then
    kill "$timer" 2>/dev/null || true
fi

# A second stop signal, from the watchdog or from outside, ended Rapira before the requests finished
if ((status == STATUS_FORCED)); then
    exit "$STATUS_STOPPED"
fi

exit "$status"
