#!/bin/bash
#==============================================================================
# Steps of the road-runner flavor (05-flavor.sh): RoadRunner serving HTTP
# through PHP worker processes, under tini
#
# RoadRunner reads the application's own configuration, .rr.yaml in
# APP_BASE_DIR, or the file ROADRUNNER_CONFIG names, as it is; an application
# without one gets the image's /etc/rr.yaml. The image sets nothing on the
# command line but the file and the working directory (APP_BASE_DIR, where
# relative paths of the file start): the values the image and the file must
# agree on are environment variables, which RoadRunner expands in the file
# (${VAR}), and which the entrypoint guarantees to be set. The image's file
# reads them all: the address of the HTTP server (ROADRUNNER_HTTP_ADDRESS),
# the address of the status plugin, which the health check asks
# (ROADRUNNER_STATUS_ADDRESS), the address of the RPC server
# (ROADRUNNER_RPC_ADDRESS), the seconds RoadRunner's plugins get to stop
# (ROADRUNNER_GRACE_PERIOD), the mode of the log (ROADRUNNER_LOG_MODE) and
# the public directory (APP_PUBLIC_DIR). An
# application's file is expected to read the same variables; one that does not
# keeps its own values, and the container is unhealthy when its status plugin
# is not on ROADRUNNER_STATUS_ADDRESS. What the health check asks the status
# plugin for is HEALTHCHECK_PATH, the variable that names the health endpoint
# of the apache flavor.
#
# RoadRunner runs under tini, the container's main process, which passes
# SIGTERM, the image's stop signal, on and reaps the processes that
# RoadRunner's workers leave behind (RoadRunner as the main process handles
# SIGTERM, but does not reap orphans). Between the two runs yii2-roadrunner
# (roadrunner.sh), which passes the signal on to RoadRunner and ends it when it
# still runs ROADRUNNER_STOP_TIMEOUT seconds later: RoadRunner itself waits
# for a running request however long it takes. In root mode RoadRunner, its
# workers and yii2-roadrunner run as www-data.
#==============================================================================

# Configuration used when the application has none, and the defaults of the Dockerfile, restored when a variable is
# unset or empty
readonly ROADRUNNER_IMAGE_CONFIG=/etc/rr.yaml
readonly ROADRUNNER_DEFAULT_HTTP_ADDRESS=0.0.0.0:8080
readonly ROADRUNNER_DEFAULT_STATUS_ADDRESS=127.0.0.1:2114
readonly ROADRUNNER_DEFAULT_RPC_ADDRESS=tcp://127.0.0.1:6001
readonly ROADRUNNER_DEFAULT_GRACE_PERIOD=5
readonly ROADRUNNER_DEFAULT_LOG_MODE=production
# Seconds a stop may take beyond ROADRUNNER_GRACE_PERIOD when ROADRUNNER_STOP_TIMEOUT is unset or empty: with the
# default grace period, a stop that cuts a request ends the container within a second of these 7 seconds, well inside
# the 10-second grace period of docker stop
readonly ROADRUNNER_DEFAULT_STOP_MARGIN=2
# Runs RoadRunner and bounds its stop at ROADRUNNER_STOP_TIMEOUT
readonly ROADRUNNER_RUNNER=/usr/local/lib/yii2-docker/yii2-roadrunner
# Log modes of RoadRunner: JSON lines, key and value text, the message alone, and no log (two spellings)
readonly ROADRUNNER_LOG_MODES='^(production|development|raw|off|none)$'
readonly ROADRUNNER_DEFAULT_HEALTHCHECK_PATH='/health?plugin=http'
# A path and an optional query of the characters the health check sends as they are (healthcheck.php checks the same)
readonly ROADRUNNER_HEALTHCHECK_PATH_PATTERN='^/[A-Za-z0-9/_.~-]*(\?[A-Za-z0-9/_.~=&,%-]*)?$'

# Variables a configuration file is expected to read, so that the image and RoadRunner agree
readonly ROADRUNNER_CONFIG_VARIABLES=(ROADRUNNER_HTTP_ADDRESS ROADRUNNER_STATUS_ADDRESS ROADRUNNER_GRACE_PERIOD)

# Configuration file RoadRunner reads, chosen by flavor_configure
ROADRUNNER_CONFIG_FILE=""

#------------------------------------------------------------------------------
# Entry points of the flavor, called by the entrypoint in this order
#------------------------------------------------------------------------------

# Prepares the environment before anything is logged.
flavor_environment() {
    # A variable passed without a value (-e VAR with VAR unset on the host) is removed from the container; restore the
    # Dockerfile defaults of the values the server, the health check and the stop depend on
    export ROADRUNNER_HTTP_ADDRESS="${ROADRUNNER_HTTP_ADDRESS:-$ROADRUNNER_DEFAULT_HTTP_ADDRESS}"
    export ROADRUNNER_STATUS_ADDRESS="${ROADRUNNER_STATUS_ADDRESS:-$ROADRUNNER_DEFAULT_STATUS_ADDRESS}"
    export ROADRUNNER_RPC_ADDRESS="${ROADRUNNER_RPC_ADDRESS:-$ROADRUNNER_DEFAULT_RPC_ADDRESS}"
    export ROADRUNNER_GRACE_PERIOD="${ROADRUNNER_GRACE_PERIOD:-$ROADRUNNER_DEFAULT_GRACE_PERIOD}"
    export ROADRUNNER_LOG_MODE="${ROADRUNNER_LOG_MODE:-$ROADRUNNER_DEFAULT_LOG_MODE}"
    export HEALTHCHECK_PATH="${HEALTHCHECK_PATH:-$ROADRUNNER_DEFAULT_HEALTHCHECK_PATH}"
}

# Checks the RoadRunner settings and chooses the configuration file, after the application directories exist.
flavor_configure() {
    log INFO "Configuring RoadRunner..."

    roadrunner_check_address ROADRUNNER_HTTP_ADDRESS "$ROADRUNNER_DEFAULT_HTTP_ADDRESS"
    roadrunner_check_address ROADRUNNER_STATUS_ADDRESS "$ROADRUNNER_DEFAULT_STATUS_ADDRESS"
    if [[ "$ROADRUNNER_HTTP_ADDRESS" == "$ROADRUNNER_STATUS_ADDRESS" ]]; then
        log ERROR "ROADRUNNER_HTTP_ADDRESS and ROADRUNNER_STATUS_ADDRESS must differ" \
            "(both '${ROADRUNNER_HTTP_ADDRESS}')"
        log INFO "Remedy: keep the status plugin on its own port, for example ${ROADRUNNER_DEFAULT_STATUS_ADDRESS}"
        exit 1
    fi

    # The RPC server takes a scheme; the workers and rr reset reach it over TCP
    local rpc_address="${ROADRUNNER_RPC_ADDRESS#tcp://}"
    if [[ "$ROADRUNNER_RPC_ADDRESS" != tcp://* ]]; then
        log ERROR "ROADRUNNER_RPC_ADDRESS must start with tcp:// (got '${ROADRUNNER_RPC_ADDRESS}')"
        log INFO "Remedy: unset ROADRUNNER_RPC_ADDRESS or set it like ${ROADRUNNER_DEFAULT_RPC_ADDRESS}"
        exit 1
    fi
    roadrunner_check_address rpc_address "${ROADRUNNER_DEFAULT_RPC_ADDRESS#tcp://}" ROADRUNNER_RPC_ADDRESS
    if [[ "$rpc_address" == "$ROADRUNNER_HTTP_ADDRESS" || "$rpc_address" == "$ROADRUNNER_STATUS_ADDRESS" ]]; then
        log ERROR "ROADRUNNER_RPC_ADDRESS must differ from ROADRUNNER_HTTP_ADDRESS and ROADRUNNER_STATUS_ADDRESS" \
            "(got '${ROADRUNNER_RPC_ADDRESS}')"
        log INFO "Remedy: keep the RPC server on its own port, for example ${ROADRUNNER_DEFAULT_RPC_ADDRESS}"
        exit 1
    fi

    if [[ ! "$ROADRUNNER_LOG_MODE" =~ $ROADRUNNER_LOG_MODES ]]; then
        log ERROR "ROADRUNNER_LOG_MODE must be production, development, raw, off or none" \
            "(got '${ROADRUNNER_LOG_MODE}')"
        log INFO "Remedy: unset ROADRUNNER_LOG_MODE or set production for JSON lines, development for text"
        exit 1
    fi

    if [[ ! "$ROADRUNNER_GRACE_PERIOD" =~ ^[0-9]{1,4}$ ]] || ((10#$ROADRUNNER_GRACE_PERIOD == 0)); then
        log ERROR "ROADRUNNER_GRACE_PERIOD must be a positive number of seconds (got '${ROADRUNNER_GRACE_PERIOD}')"
        log INFO "Remedy: set it to the seconds RoadRunner may take to stop, for example" \
            "${ROADRUNNER_DEFAULT_GRACE_PERIOD}"
        exit 1
    fi
    export ROADRUNNER_GRACE_PERIOD="$((10#$ROADRUNNER_GRACE_PERIOD))"

    # The bound on the stop: unset or empty, the grace period plus a margin; 0 for none; never shorter than the grace
    # period, which the requests that end in time get in full
    local default_stop_timeout=$((ROADRUNNER_GRACE_PERIOD + ROADRUNNER_DEFAULT_STOP_MARGIN))
    export ROADRUNNER_STOP_TIMEOUT="${ROADRUNNER_STOP_TIMEOUT:-$default_stop_timeout}"
    # One digit more than the grace period may have, for the default of the longest one
    if [[ ! "$ROADRUNNER_STOP_TIMEOUT" =~ ^[0-9]{1,5}$ ]]; then
        log ERROR "ROADRUNNER_STOP_TIMEOUT must be a number of seconds (got '${ROADRUNNER_STOP_TIMEOUT}')"
        log INFO "Remedy: unset it for ${default_stop_timeout} (ROADRUNNER_GRACE_PERIOD plus" \
            "${ROADRUNNER_DEFAULT_STOP_MARGIN}), or set the seconds a stop may take before the requests still running" \
            "are cut, 0 for no limit"
        exit 1
    fi
    export ROADRUNNER_STOP_TIMEOUT="$((10#$ROADRUNNER_STOP_TIMEOUT))"
    if ((ROADRUNNER_STOP_TIMEOUT > 0 && ROADRUNNER_STOP_TIMEOUT < ROADRUNNER_GRACE_PERIOD)); then
        log ERROR "ROADRUNNER_STOP_TIMEOUT (${ROADRUNNER_STOP_TIMEOUT}) must not be shorter than" \
            "ROADRUNNER_GRACE_PERIOD (${ROADRUNNER_GRACE_PERIOD})"
        log INFO "Remedy: unset ROADRUNNER_STOP_TIMEOUT for ${default_stop_timeout}, or set at least" \
            "${ROADRUNNER_GRACE_PERIOD}, and keep the grace period of docker stop longer"
        exit 1
    fi

    if [[ ! "$HEALTHCHECK_PATH" =~ $ROADRUNNER_HEALTHCHECK_PATH_PATTERN ]]; then
        log ERROR "HEALTHCHECK_PATH must be an absolute URL path with an optional query, of letters, digits and" \
            "/ _ . ~ - (query also = & , %) (got '${HEALTHCHECK_PATH}')"
        log INFO "Remedy: unset HEALTHCHECK_PATH or set what the health check asks RoadRunner's status plugin for," \
            "for example ${ROADRUNNER_DEFAULT_HEALTHCHECK_PATH} or /ready?plugin=http"
        exit 1
    fi

    local origin
    if [[ -n "${ROADRUNNER_CONFIG:-}" ]]; then
        ROADRUNNER_CONFIG_FILE="$ROADRUNNER_CONFIG"
        if [[ "$ROADRUNNER_CONFIG_FILE" != /* ]]; then
            ROADRUNNER_CONFIG_FILE="${APP_BASE_DIR}/${ROADRUNNER_CONFIG_FILE}"
        fi
        if [[ ! -f "$ROADRUNNER_CONFIG_FILE" || ! -r "$ROADRUNNER_CONFIG_FILE" ]]; then
            log ERROR "ROADRUNNER_CONFIG names no readable file: ${ROADRUNNER_CONFIG_FILE}"
            log INFO "Remedy: set ROADRUNNER_CONFIG to the RoadRunner configuration file, absolute or relative to" \
                "${APP_BASE_DIR}, or unset it to use ${APP_BASE_DIR}/.rr.yaml or the image's ${ROADRUNNER_IMAGE_CONFIG}"
            exit 1
        fi
        origin="ROADRUNNER_CONFIG"
    elif [[ -f "${APP_BASE_DIR}/.rr.yaml" ]]; then
        ROADRUNNER_CONFIG_FILE="${APP_BASE_DIR}/.rr.yaml"
        origin="the application's"
    else
        ROADRUNNER_CONFIG_FILE="$ROADRUNNER_IMAGE_CONFIG"
        origin="the image's, the application has no .rr.yaml"
    fi

    # The file is used as it is; say which variables it does not read, the usual cause of an unhealthy container
    local variable
    local -a unread=()
    for variable in "${ROADRUNNER_CONFIG_VARIABLES[@]}"; do
        if ! grep -qF -e "\${${variable}}" -e "\${${variable}:-" -- "$ROADRUNNER_CONFIG_FILE"; then
            unread+=("$variable")
        fi
    done

    log INFO "RoadRunner configuration: ${ROADRUNNER_CONFIG_FILE} (${origin}), expected to read" \
        "\${ROADRUNNER_HTTP_ADDRESS} (${ROADRUNNER_HTTP_ADDRESS}), \${ROADRUNNER_STATUS_ADDRESS}" \
        "(${ROADRUNNER_STATUS_ADDRESS}) and \${ROADRUNNER_GRACE_PERIOD} (${ROADRUNNER_GRACE_PERIOD}); the health" \
        "check asks the status plugin for ${HEALTHCHECK_PATH}"
    if [[ ${#unread[@]} -gt 0 ]]; then
        log WARNING "${ROADRUNNER_CONFIG_FILE} does not read ${unread[*]}: RoadRunner keeps the values the file" \
            "sets there, and the health check fails unless the file enables the status plugin on" \
            "${ROADRUNNER_STATUS_ADDRESS}"
        log INFO "Remedy: set http.address to \${ROADRUNNER_HTTP_ADDRESS}, status.address to" \
            "\${ROADRUNNER_STATUS_ADDRESS} and endure.grace_period to \${ROADRUNNER_GRACE_PERIOD}s in the file" \
            "(docs/road-runner.md, Configuration file)"
    fi

    if ((ROADRUNNER_STOP_TIMEOUT > 0)); then
        log INFO "On a stop, requests in flight get up to ${ROADRUNNER_STOP_TIMEOUT} seconds" \
            "(ROADRUNNER_STOP_TIMEOUT); RoadRunner is then ended and the container exits with status 143"
    else
        log INFO "On a stop, RoadRunner waits for the requests in flight however long they take" \
            "(ROADRUNNER_STOP_TIMEOUT=0), until the runtime kills the container"
    fi

    log SUCCESS "RoadRunner configured"
}

# Starts RoadRunner under tini, through yii2-roadrunner, when no command is given; in root mode both and the workers run
# as www-data; the workers read the PHP settings of the requests.
flavor_start() {
    local -a command=("$ROADRUNNER_RUNNER" serve -c "$ROADRUNNER_CONFIG_FILE" -w "$APP_BASE_DIR")

    php_server_ini_export

    if is_root; then
        command=(setpriv --reuid=www-data --regid=www-data --init-groups -- "${command[@]}")
    fi

    exec tini -s -- "${command[@]}"
}

# Runs the command under tini; -s keeps it the reaper of orphans when the container runs another init (docker --init).
flavor_exec() {
    exec tini -s -- "$@"
}

#------------------------------------------------------------------------------
# Helpers
#------------------------------------------------------------------------------

# Usage: roadrunner_check_address <variable> <default> [name in messages]
# Accepts host:port, [IPv6]:port or :port with a port from 1 to 65535, which the health check can parse too.
roadrunner_check_address() {
    local value="${!1}" name="${3:-$1}"
    if [[ ! "$value" =~ ^(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9.-]*):([0-9]{1,5})$ ]] \
        || ((10#${BASH_REMATCH[2]} < 1 || 10#${BASH_REMATCH[2]} > 65535)); then
        log ERROR "${name} must be an address such as $2, [::]:${2##*:} or :${2##*:} (got '${value}')"
        log INFO "Remedy: unset ${name} or set a host and a port from 1 to 65535"
        exit 1
    fi
}
