#!/bin/bash
#==============================================================================
# Steps of the rapira flavor (05-flavor.sh): Rapira serving HTTP, under tini
#
# Rapira reads the application's own file, rapira.toml in APP_BASE_DIR, or the
# file RAPIRA_CONFIG names, as it is. Rapira expands no variable in it and
# takes no option on the command line, so for an application without one the
# entrypoint writes /run/yii2/rapira/rapira.toml at every start, from the port
# of the HTTP server (RAPIRA_HTTP_PORT), the address of the probes
# (RAPIRA_STATUS_ADDRESS), the mode (RAPIRA_MODE: classic, worker or
# dispatcher), the workers (RAPIRA_WORKER_COUNT), the requests after which a
# worker boots the application again (RAPIRA_MAX_REQUESTS), the level of the
# log (RAPIRA_LOG_LEVEL), the application paths (APP_BASE_DIR,
# APP_PUBLIC_DIR) and PHP's own limits of a request body. These variables do
# not reach an application's file, and the container is unhealthy unless that
# file serves the probes on RAPIRA_STATUS_ADDRESS.
#
# The PHP settings of the requests (the PHP_* variables of server.ini, shared
# with the other servers) are in /usr/local/etc/php/server.d, a directory that
# Rapira alone scans (PHP_INI_SCAN_DIR), so the command line keeps the
# settings of conf.d.
#
# Rapira runs under tini, the container's main process, which passes SIGTERM,
# the image's stop signal, on and reaps the processes that PHP leaves behind.
# Between the two runs yii2-rapira (rapira.sh), which passes the signal on to
# Rapira and ends it when it still runs RAPIRA_STOP_TIMEOUT seconds later. In
# root mode Rapira and yii2-rapira run as www-data.
#==============================================================================

# Configuration file the entrypoint writes when the application has none, and the defaults of the Dockerfile, restored
# when a variable is unset or empty
readonly RAPIRA_GENERATED_CONFIG="${YII2_RUN_DIR}/rapira/rapira.toml"
readonly RAPIRA_DEFAULT_HTTP_PORT=8080
readonly RAPIRA_DEFAULT_STATUS_ADDRESS=127.0.0.1:2114
readonly RAPIRA_DEFAULT_MODE=classic
readonly RAPIRA_DEFAULT_MAX_REQUESTS=0
readonly RAPIRA_DEFAULT_STOP_TIMEOUT=7
readonly RAPIRA_DEFAULT_LOG_LEVEL=info
# Longest server.stop_timeout_secs, and what it gets beyond RAPIRA_STOP_TIMEOUT: Rapira cuts the requests 5 seconds
# before that deadline and exits with 0, so yii2-rapira must act first
readonly RAPIRA_LONGEST_STOP=86400
readonly RAPIRA_STOP_MARGIN=10
# Body limit, in MiB, for a PHP limit of 0 (none): Rapira has no value for "no limit"
readonly RAPIRA_UNLIMITED_MIB=1048576
# Rapira's own http.listen, for a file that sets none
readonly RAPIRA_OWN_LISTEN="the default of Rapira, 127.0.0.1:8000"
# Runs Rapira and bounds its stop at RAPIRA_STOP_TIMEOUT
readonly RAPIRA_RUNNER=/usr/local/lib/yii2-docker/yii2-rapira

# Configuration file Rapira reads, chosen by flavor_configure
RAPIRA_CONFIG_PATH=""

#------------------------------------------------------------------------------
# Entry points of the flavor, called by the entrypoint in this order
#------------------------------------------------------------------------------

# Prepares the environment before anything is logged.
flavor_environment() {
    # A variable passed without a value (-e VAR with VAR unset on the host) is removed from the container; restore the
    # Dockerfile defaults of the values the server, the health check and the stop depend on
    export RAPIRA_HTTP_PORT="${RAPIRA_HTTP_PORT:-$RAPIRA_DEFAULT_HTTP_PORT}"
    export RAPIRA_STATUS_ADDRESS="${RAPIRA_STATUS_ADDRESS:-$RAPIRA_DEFAULT_STATUS_ADDRESS}"
    export RAPIRA_MODE="${RAPIRA_MODE:-$RAPIRA_DEFAULT_MODE}"
    export RAPIRA_MAX_REQUESTS="${RAPIRA_MAX_REQUESTS:-$RAPIRA_DEFAULT_MAX_REQUESTS}"
    export RAPIRA_STOP_TIMEOUT="${RAPIRA_STOP_TIMEOUT:-$RAPIRA_DEFAULT_STOP_TIMEOUT}"
    export RAPIRA_LOG_LEVEL="${RAPIRA_LOG_LEVEL:-$RAPIRA_DEFAULT_LOG_LEVEL}"
}

# Checks the Rapira settings and chooses or writes the configuration file, after the application directories exist.
flavor_configure() {
    log INFO "Configuring Rapira..."

    rapira_check_settings

    if [[ -n "${RAPIRA_CONFIG:-}" ]]; then
        RAPIRA_CONFIG_PATH="$RAPIRA_CONFIG"
        if [[ "$RAPIRA_CONFIG_PATH" != /* ]]; then
            RAPIRA_CONFIG_PATH="${APP_BASE_DIR}/${RAPIRA_CONFIG_PATH}"
        fi
        if ! rapira_can_read "$RAPIRA_CONFIG_PATH"; then
            log ERROR "RAPIRA_CONFIG names no readable file: ${RAPIRA_CONFIG_PATH}"
            log INFO "Remedy: set RAPIRA_CONFIG to the configuration file, absolute or relative to ${APP_BASE_DIR}," \
                "or unset it to use ${APP_BASE_DIR}/rapira.toml or the file the entrypoint writes"
            exit 1
        fi
        rapira_describe_own_config "RAPIRA_CONFIG"
    elif [[ -f "${APP_BASE_DIR}/rapira.toml" ]]; then
        RAPIRA_CONFIG_PATH="${APP_BASE_DIR}/rapira.toml"
        rapira_describe_own_config "the application's"
    else
        RAPIRA_CONFIG_PATH="$RAPIRA_GENERATED_CONFIG"
        rapira_generate_config
    fi

    if ((RAPIRA_STOP_TIMEOUT > 0)); then
        log INFO "On a stop, requests in flight get up to ${RAPIRA_STOP_TIMEOUT} seconds" \
            "(RAPIRA_STOP_TIMEOUT); Rapira is then ended and the container exits with status 143"
    else
        log INFO "On a stop, Rapira waits for the requests in flight until its own server.stop_timeout_secs" \
            "(RAPIRA_STOP_TIMEOUT=0) or until the runtime kills the container"
    fi

    log SUCCESS "Rapira configured"
}

# Starts Rapira in APP_BASE_DIR under tini, through yii2-rapira, when no command is given; in root mode both run as
# www-data, with the PHP settings of the requests.
flavor_start() {
    local -a command=("$RAPIRA_RUNNER" serve "$RAPIRA_CONFIG_PATH")
    local entry_script
    entry_script="$(app_public_path)/index.php"

    if ! cd -- "$APP_BASE_DIR" 2>/dev/null; then
        log ERROR "Cannot change to the application directory ${APP_BASE_DIR} as $(current_user_label)"
        log INFO "Remedy: mount the application at ${APP_BASE_DIR}, or set APP_BASE_DIR to where it is mounted"
        exit 1
    fi

    # Checked here, not in flavor_configure: a one-off command, such as one that creates the application, needs none
    if [[ "$RAPIRA_CONFIG_PATH" == "$RAPIRA_GENERATED_CONFIG" ]] && ! rapira_can_read "$entry_script"; then
        log ERROR "Rapira needs the entry script ${entry_script}, which is missing or not readable by the user it" \
            "runs as"
        log INFO "Remedy: mount the application at ${APP_BASE_DIR} with its entry script as" \
            "${APP_PUBLIC_DIR}/index.php, or set APP_BASE_DIR and APP_PUBLIC_DIR to where it is"
        exit 1
    fi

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

# Refuses a value Rapira would not accept or that could not be written into its TOML file as it is.
rapira_check_settings() {
    if [[ ! "$RAPIRA_HTTP_PORT" =~ ^[0-9]{1,5}$ ]] \
        || ((10#$RAPIRA_HTTP_PORT < 1 || 10#$RAPIRA_HTTP_PORT > 65535)); then
        log ERROR "RAPIRA_HTTP_PORT must be a port from 1 to 65535 (got '${RAPIRA_HTTP_PORT}')"
        log INFO "Remedy: unset RAPIRA_HTTP_PORT or set the port Rapira serves HTTP on, for example" \
            "${RAPIRA_DEFAULT_HTTP_PORT}"
        exit 1
    fi
    export RAPIRA_HTTP_PORT="$((10#$RAPIRA_HTTP_PORT))"

    # The probes need no password, so they stay inside the container (healthcheck.php checks the same)
    if [[ ! "$RAPIRA_STATUS_ADDRESS" =~ ^(127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|\[::1\]):([0-9]{1,5})$ ]] \
        || ((10#${BASH_REMATCH[2]} < 1 || 10#${BASH_REMATCH[2]} > 65535)); then
        log ERROR "RAPIRA_STATUS_ADDRESS must be a loopback IP address with a port, such as" \
            "${RAPIRA_DEFAULT_STATUS_ADDRESS} or [::1]:2114 (got '${RAPIRA_STATUS_ADDRESS}')"
        log INFO "Remedy: unset RAPIRA_STATUS_ADDRESS or set the loopback address Rapira serves its probes on"
        exit 1
    fi

    if [[ ! "$RAPIRA_MODE" =~ ^(classic|worker|dispatcher)$ ]]; then
        log ERROR "RAPIRA_MODE must be classic, worker or dispatcher (got '${RAPIRA_MODE}')"
        log INFO "Remedy: unset RAPIRA_MODE for classic, where every request runs the entry script, or set worker or" \
            "dispatcher, where workers boot the entry script once and serve request after request"
        exit 1
    fi

    if [[ -n "${RAPIRA_WORKER_COUNT:-}" ]]; then
        if [[ ! "$RAPIRA_WORKER_COUNT" =~ ^[0-9]{1,4}$ ]] || ((10#$RAPIRA_WORKER_COUNT == 0)); then
            log ERROR "RAPIRA_WORKER_COUNT must be a positive number of workers (got '${RAPIRA_WORKER_COUNT}')"
            log INFO "Remedy: unset it for one worker per CPU, or set the number of workers"
            exit 1
        fi
        export RAPIRA_WORKER_COUNT="$((10#$RAPIRA_WORKER_COUNT))"
    fi

    if [[ ! "$RAPIRA_MAX_REQUESTS" =~ ^[0-9]{1,9}$ ]]; then
        log ERROR "RAPIRA_MAX_REQUESTS must be a number of requests (got '${RAPIRA_MAX_REQUESTS}')"
        log INFO "Remedy: unset it or set 0 to never boot the application of a worker again, or the requests after" \
            "which Rapira does, for example 500"
        exit 1
    fi
    export RAPIRA_MAX_REQUESTS="$((10#$RAPIRA_MAX_REQUESTS))"

    if [[ ! "$RAPIRA_STOP_TIMEOUT" =~ ^[0-9]{1,5}$ ]] \
        || ((10#$RAPIRA_STOP_TIMEOUT > RAPIRA_LONGEST_STOP - RAPIRA_STOP_MARGIN)); then
        log ERROR "RAPIRA_STOP_TIMEOUT must be a number of seconds up to" \
            "$((RAPIRA_LONGEST_STOP - RAPIRA_STOP_MARGIN)) (got '${RAPIRA_STOP_TIMEOUT}')"
        log INFO "Remedy: unset it for ${RAPIRA_DEFAULT_STOP_TIMEOUT}, or set the seconds a stop may take before the" \
            "requests still running are cut, 0 for no limit"
        exit 1
    fi
    export RAPIRA_STOP_TIMEOUT="$((10#$RAPIRA_STOP_TIMEOUT))"

    if [[ ! "$RAPIRA_LOG_LEVEL" =~ ^(error|warn|info|debug|trace)$ ]]; then
        log ERROR "RAPIRA_LOG_LEVEL must be error, warn, info, debug or trace (got '${RAPIRA_LOG_LEVEL}')"
        log INFO "Remedy: unset RAPIRA_LOG_LEVEL for ${RAPIRA_DEFAULT_LOG_LEVEL}, or set one of these levels;" \
            "PHP_ERROR_REPORTING chooses the PHP errors that are logged"
        exit 1
    fi
}

# Usage: rapira_can_read <file>
# Succeeds when the user Rapira runs as can read the file.
rapira_can_read() {
    [[ -f "$1" ]] && run_as_app_user test -r "$1"
}

# Usage: rapira_describe_own_config <origin>
# Logs that the file is used as it is, and warns when it does not serve the probes the health check asks.
rapira_describe_own_config() {
    log INFO "Rapira configuration: ${RAPIRA_CONFIG_PATH} (${1}), used as it is: Rapira reads no variable in it, so" \
        "RAPIRA_HTTP_PORT, RAPIRA_MODE, RAPIRA_WORKER_COUNT, RAPIRA_MAX_REQUESTS, RAPIRA_LOG_LEVEL and" \
        "PHP_POST_MAX_SIZE do not change what the file sets"

    if ! grep -qE '^[^#]*\bprobes\b' -- "$RAPIRA_CONFIG_PATH"; then
        log WARNING "${RAPIRA_CONFIG_PATH} has no [observability.probes] table: the health check fails, because it" \
            "asks http://${RAPIRA_STATUS_ADDRESS}/readyz (RAPIRA_STATUS_ADDRESS)"
        log INFO "Remedy: add the tables [observability], with listen = \"${RAPIRA_STATUS_ADDRESS}\", and" \
            "[observability.probes] to the file"
    fi

    local listen
    listen="$(rapira_config_value http listen)"
    if [[ -z "$listen" || "$listen" =~ ^(127\.|localhost:|\[::1\]) ]]; then
        log WARNING "${RAPIRA_CONFIG_PATH} serves HTTP on ${listen:-$RAPIRA_OWN_LISTEN}, a loopback address: a" \
            "published port does not reach Rapira, while the health check still passes"
        log INFO "Remedy: set listen = \"0.0.0.0:${RAPIRA_HTTP_PORT}\" in the [http] table of the file"
    fi

    # The level of the PHP errors: [log.targets] php, else [log] level, else Rapira's default
    local php_level
    php_level="$(rapira_config_value log.targets php)"
    php_level="${php_level:-$(rapira_config_value log level)}"
    if [[ "${php_level:-error}" == error ]]; then
        log WARNING "${RAPIRA_CONFIG_PATH} logs at the level error: Rapira hides the PHP warnings, notices and" \
            "deprecations that PHP_ERROR_REPORTING allows"
        log INFO "Remedy: add the table [log.targets] with php = \"debug\" to the file"
    fi

    # Rapira's own deadline, 30 seconds by default, cuts the requests and exits with 0
    local stop_timeout
    stop_timeout="$(rapira_config_value server stop_timeout_secs)"
    stop_timeout="${stop_timeout:-30}"
    if ((RAPIRA_STOP_TIMEOUT > 0)) && [[ "$stop_timeout" =~ ^[0-9]{1,5}$ ]] \
        && ((10#$stop_timeout < RAPIRA_STOP_TIMEOUT + RAPIRA_STOP_MARGIN)); then
        log WARNING "${RAPIRA_CONFIG_PATH} stops Rapira after ${stop_timeout} seconds (server.stop_timeout_secs)," \
            "too close to RAPIRA_STOP_TIMEOUT (${RAPIRA_STOP_TIMEOUT}): Rapira may cut a request itself and exit" \
            "with status 0 instead of 143"
        log INFO "Remedy: set stop_timeout_secs = $((RAPIRA_STOP_TIMEOUT + RAPIRA_STOP_MARGIN)) or more in the" \
            "[server] table of the file, or lower RAPIRA_STOP_TIMEOUT"
    fi
}

# Usage: rapira_config_value <table> <key>
# Prints the value of a "key = value" line of a [table] of the chosen file, without quotes; nothing when it has none.
rapira_config_value() {
    awk -v table="[$1]" -v key="$2" -v single="'" '
        /^[[:space:]]*\[/ {
            current = $0
            gsub(/[[:space:]]|#.*/, "", current)
            next
        }
        current == table {
            line = $0
            sub(/^[[:space:]]*/, "", line)
            if (index(line, key) != 1 || substr(line, length(key) + 1) !~ /^[[:space:]]*=/) {
                next
            }
            sub(/^[^=]*=[[:space:]]*/, "", line)
            quote = substr(line, 1, 1)
            if (quote == "\"" || quote == single) {
                line = substr(line, 2)
                line = substr(line, 1, index(line, quote) - 1)
            } else {
                sub(/[[:space:]]*(#.*)?$/, "", line)
            }
            print line
            exit
        }
    ' "$RAPIRA_CONFIG_PATH"
}

# Writes RAPIRA_GENERATED_CONFIG for an application without its own file, and logs the mode.
rapira_generate_config() {
    # Only here does RAPIRA_HTTP_PORT name the port of the HTTP server
    if ((10#${RAPIRA_STATUS_ADDRESS##*:} == RAPIRA_HTTP_PORT)); then
        log ERROR "RAPIRA_STATUS_ADDRESS must name another port than RAPIRA_HTTP_PORT (both ${RAPIRA_HTTP_PORT})"
        log INFO "Remedy: unset RAPIRA_STATUS_ADDRESS for ${RAPIRA_DEFAULT_STATUS_ADDRESS}, or set another port"
        exit 1
    fi

    # Root writes there by name, so it takes no directory that another user prepared
    if is_root; then
        rm -rf -- "${YII2_RUN_DIR:?}/rapira"
        install -d -m 0755 -o root -g root "${YII2_RUN_DIR}/rapira"
    fi
    local config entry_script
    entry_script="$(app_public_path)/index.php"
    config="$(rapira_print_config "$entry_script")" || exit 1
    if ! printf '%s\n' "$config" >"$RAPIRA_GENERATED_CONFIG" || ! chmod 0644 "$RAPIRA_GENERATED_CONFIG"; then
        runtime_unwritable "cannot write ${RAPIRA_GENERATED_CONFIG}"
    fi

    log INFO "Rapira configuration: ${RAPIRA_CONFIG_PATH} (written by the entrypoint, the application has no" \
        "rapira.toml), port ${RAPIRA_HTTP_PORT} (RAPIRA_HTTP_PORT), probes on ${RAPIRA_STATUS_ADDRESS}" \
        "(RAPIRA_STATUS_ADDRESS)"
    local workers="${RAPIRA_WORKER_COUNT:-one per CPU}"
    if [[ "$RAPIRA_MODE" == classic ]]; then
        log INFO "Mode: classic (RAPIRA_MODE), every request runs ${entry_script}, workers: ${workers}" \
            "(RAPIRA_WORKER_COUNT)"
    else
        log INFO "Mode: ${RAPIRA_MODE} (RAPIRA_MODE), each worker boots ${entry_script} once and serves request after" \
            "request, workers: ${workers} (RAPIRA_WORKER_COUNT)"
    fi
}

# Usage: rapira_print_config <entry script>
# Prints the TOML file. Every value is checked (rapira_check_settings, app_resolve_paths), so none ends a TOML string.
rapira_print_config() {
    local limits post_max_size upload_max_filesize max_file_uploads
    limits="$(rapira_php_limits)" || return 1
    read -r post_max_size upload_max_filesize max_file_uploads <<<"$limits"

    # Rapira's own deadline never comes before the bound of yii2-rapira
    local stop_timeout="$RAPIRA_LONGEST_STOP"
    if ((RAPIRA_STOP_TIMEOUT > 0)); then
        stop_timeout=$((RAPIRA_STOP_TIMEOUT + RAPIRA_STOP_MARGIN))
    fi

    cat <<TOML
# Written by the entrypoint of the image at every start, from the RAPIRA_*, APP_* and PHP_* variables of the container.
# An application's own rapira.toml in ${APP_BASE_DIR} replaces it.

[http]
listen = "0.0.0.0:${RAPIRA_HTTP_PORT}"
max_body_size_mb = $(rapira_mebibytes "$post_max_size")
middleware = ["compress", "static"]

[http.static]
root = "$(app_public_path)"

[http.pool]
entrypoint = "${1}"
mode = "${RAPIRA_MODE}"
max_requests = ${RAPIRA_MAX_REQUESTS}
TOML
    if [[ -n "${RAPIRA_WORKER_COUNT:-}" ]]; then
        printf 'workers = %s\n' "$RAPIRA_WORKER_COUNT"
    fi

    # Rapira parses the uploads itself in this mode only, and refuses the table in the others
    if [[ "$RAPIRA_MODE" == dispatcher ]]; then
        if ((max_file_uploads < 1)); then
            log ERROR "PHP_MAX_FILE_UPLOADS must be at least 1 with RAPIRA_MODE=dispatcher (got ${max_file_uploads})"
            log INFO "Remedy: unset PHP_MAX_FILE_UPLOADS or set the files one request may upload, for example 20"
            return 1
        fi
        cat <<TOML

[http.uploads]
max_file_size_mb = $(rapira_mebibytes "$upload_max_filesize")
max_files = ${max_file_uploads}
TOML
    fi

    # php = "debug" shows every PHP error that error_reporting allows: Rapira logs deprecations at that level
    cat <<TOML

[observability]
listen = "${RAPIRA_STATUS_ADDRESS}"

[observability.probes]

[server]
stop_timeout_secs = ${stop_timeout}

[log]
level = "${RAPIRA_LOG_LEVEL}"
format = "json"

[log.targets]
php = "debug"
TOML
}

# Prints post_max_size and upload_max_filesize in bytes, and max_file_uploads, as PHP reads them for the requests.
rapira_php_limits() {
    # PHP code, not a shell expansion
    # shellcheck disable=SC2016
    local code='foreach (["post_max_size", "upload_max_filesize", "max_file_uploads"] as $name) {
        echo ini_parse_quantity(ini_get($name)), " ";
    }'
    local limits
    limits="$(
        php_server_ini_export
        XDEBUG_MODE=off php -d display_errors=0 -d display_startup_errors=0 -r "$code" 2>/dev/null
    )"
    if [[ ! "$limits" =~ ^(-?[0-9]+\ ){3}$ ]]; then
        log ERROR "Cannot read post_max_size, upload_max_filesize and max_file_uploads from PHP"
        log INFO "Remedy: check PHP_POST_MAX_SIZE, PHP_UPLOAD_MAX_FILESIZE, PHP_MAX_FILE_UPLOADS and the PHP files" \
            "added to the image"
        return 1
    fi
    printf '%s\n' "$limits"
}

# Usage: rapira_mebibytes <bytes>
# Prints the size in MiB, rounded up, for Rapira's limits; 0 or less is PHP's "no limit".
rapira_mebibytes() {
    local mebibytes=$(($1 / 1048576 + ($1 % 1048576 > 0)))
    if (($1 <= 0 || mebibytes > RAPIRA_UNLIMITED_MIB)); then
        mebibytes=$RAPIRA_UNLIMITED_MIB
    fi
    printf '%s' "$mebibytes"
}
