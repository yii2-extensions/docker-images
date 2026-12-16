#!/bin/bash
#==============================================================================
# PHP-FPM in the foreground for supervisord (conf.d/php-fpm.conf)
#
# PHP-FPM starts its own process group, so supervisord's stop signal reaches
# this script only; it passes every signal PHP-FPM handles on to the master.
# On SIGQUIT, the graceful stop, idle workers exit at once and a worker running
# a request may finish it within process_control_timeout (10 seconds,
# zz-docker.conf): the grace for requests a client still waits for, as on
# `supervisorctl stop|restart php-fpm` while Apache serves.
#
# When the container stops, supervisord stops PHP-FPM only after Apache has
# exited: no client waits for a request still running then. If Apache is not
# running when SIGQUIT arrives, this script therefore terminates PHP-FPM with
# SIGTERM when it is still running one second later, so that the whole stop
# fits the grace period of docker stop. It exits with the status of PHP-FPM.
#==============================================================================
# shellcheck disable=SC2329 # the functions run from the signal traps below
set -u

readonly APACHE_PID_FILE=/run/yii2/apache/apache2.pid

# Succeeds while the Apache parent process runs: it removes its pid file when it starts a graceful stop.
apache_running() {
    local pid=""
    if [[ -r "$APACHE_PID_FILE" ]]; then
        read -r pid <"$APACHE_PID_FILE" || true
    fi
    [[ "$pid" =~ ^[0-9]+$ ]] && kill -0 "$pid" 2>/dev/null
}

# The PHP settings of the requests, in a directory only the servers scan (not the console programs of supervisord); an
# empty entry stands for PHP's own conf.d, a value set for the container keeps its directories
export PHP_INI_SCAN_DIR="${PHP_INI_SCAN_DIR-}:/usr/local/etc/php/server.d"

/usr/local/sbin/php-fpm "$@" &
readonly FPM_PID=$!

signalled=false

forward() {
    signalled=true
    kill "-$1" "$FPM_PID" 2>/dev/null || true
}

on_quit() {
    local tenth
    forward QUIT
    if apache_running; then
        return 0
    fi
    # Apache has exited: give a running request one second, checked every tenth so that an idle stop is not delayed
    for ((tenth = 0; tenth < 10; tenth++)); do
        kill -0 "$FPM_PID" 2>/dev/null || return 0
        sleep 0.1
    done
    kill -TERM "$FPM_PID" 2>/dev/null || true
}

trap on_quit QUIT
trap 'forward TERM' TERM
trap 'forward INT' INT
trap 'forward USR1' USR1
trap 'forward USR2' USR2

# A trapped signal interrupts wait with a status above 128 while PHP-FPM may still run; wait again for its own status.
while :; do
    signalled=false
    wait "$FPM_PID"
    status=$?
    if ((status > 128)) && [[ "$signalled" == true ]]; then
        continue
    fi
    break
done

exit "$status"
