#!/bin/bash
#==============================================================================
# Steps of the frankenphp flavor (05-flavor.sh): FrankenPHP serving HTTP,
# under tini
#
# FrankenPHP reads the application's own Caddyfile, Caddyfile in APP_BASE_DIR,
# or the file FRANKENPHP_CADDYFILE names, as it is; an application without
# one gets the image's /etc/frankenphp/Caddyfile. FrankenPHP runs in
# APP_BASE_DIR, so relative paths of the file start there. The image sets
# nothing on the command line but the file: the values the image and the file
# must agree on are environment variables, which Caddy expands in the file
# ({$VAR}), and which the entrypoint always sets, restoring the default of a
# variable that is unset or empty (Caddy would listen on port 80 for an empty
# FRANKENPHP_HTTP_PORT). The image's file reads them all: the port of the HTTP
# server (FRANKENPHP_HTTP_PORT), the path the health check asks for, which the
# file answers itself (HEALTHCHECK_PATH), the mode (FRANKENPHP_MODE: classic or
# worker), the workers of the worker mode (FRANKENPHP_WORKER_COUNT), the
# requests after which a PHP thread restarts (FRANKENPHP_MAX_REQUESTS), the
# address of Caddy's admin API (FRANKENPHP_ADMIN_ADDRESS) and the application
# paths (APP_BASE_DIR, APP_PUBLIC_DIR). An application's file is expected to
# read the same variables; one that does not keeps its own values, and the
# container is unhealthy unless the file answers HEALTHCHECK_PATH on
# FRANKENPHP_HTTP_PORT.
#
# The variables of the upstream image (SERVER_NAME, SERVER_ROOT,
# FRANKENPHP_CONFIG, CADDY_GLOBAL_OPTIONS, CADDY_EXTRA_CONFIG,
# CADDY_SERVER_EXTRA_DIRECTIVES) are read only by a Caddyfile that names them;
# the entrypoint warns about each one that is set and that the file does not
# read.
#
# The PHP settings of the requests (the PHP_* variables of the PHP-FPM pool of
# the apache and fpm flavors) are in /usr/local/etc/php/frankenphp.d, a
# directory that FrankenPHP alone scans (PHP_INI_SCAN_DIR), so the command
# line keeps the settings of the variant.
#
# FrankenPHP runs under tini, the container's main process, which passes
# SIGTERM, the image's stop signal, on and reaps the processes that PHP leaves
# behind. Between the two runs yii2-frankenphp (frankenphp.sh), which passes
# the signal on to FrankenPHP and ends it when it still runs
# FRANKENPHP_STOP_TIMEOUT seconds later: FrankenPHP itself waits for a running
# request however long it takes. In root mode FrankenPHP and yii2-frankenphp
# run as www-data.
#==============================================================================

# Caddyfile used when the application has none, and the defaults of the Dockerfile, restored when a variable is unset
# or empty
readonly FRANKENPHP_IMAGE_CADDYFILE=/etc/frankenphp/Caddyfile
readonly FRANKENPHP_DEFAULT_HTTP_PORT=8080
readonly FRANKENPHP_DEFAULT_MODE=classic
readonly FRANKENPHP_DEFAULT_MAX_REQUESTS=0
readonly FRANKENPHP_DEFAULT_ADMIN_ADDRESS=off
readonly FRANKENPHP_DEFAULT_STOP_TIMEOUT=7
readonly FRANKENPHP_DEFAULT_HEALTHCHECK_PATH=/.healthz
# A path of the characters the health check sends as they are, without a query, which Caddy's path matcher ignores, and
# without *, which it reads as a wildcard (healthcheck.php checks the same)
readonly FRANKENPHP_HEALTHCHECK_PATH_PATTERN='^/[A-Za-z0-9/_.~-]*$'
# A . or .. segment, which Caddy removes from the request path but not from the path matcher, so the health check would
# get the hidden path's 403 or the application's answer instead of Caddy's own (healthcheck.php checks the same)
readonly FRANKENPHP_HEALTHCHECK_DOT_SEGMENT_PATTERN='/\.\.?(/|$)'
# Workers per CPU when FRANKENPHP_WORKER_COUNT is unset or empty, FrankenPHP's own default
readonly FRANKENPHP_WORKERS_PER_CPU=2
# Runs FrankenPHP and bounds its stop at FRANKENPHP_STOP_TIMEOUT
readonly FRANKENPHP_RUNNER=/usr/local/lib/yii2-docker/yii2-frankenphp
# PHP settings of the requests FrankenPHP serves, scanned by FrankenPHP after conf.d
readonly FRANKENPHP_INI_DIR=/usr/local/etc/php/frankenphp.d

# Variables a Caddyfile is expected to read, so that the image, the health check and FrankenPHP agree
readonly FRANKENPHP_CADDYFILE_VARIABLES=(FRANKENPHP_HTTP_PORT HEALTHCHECK_PATH)

# Variables of the upstream image, which only a Caddyfile that names them reads, and what this image offers instead
readonly FRANKENPHP_UPSTREAM_VARIABLES=(SERVER_NAME SERVER_ROOT FRANKENPHP_CONFIG CADDY_GLOBAL_OPTIONS
    CADDY_EXTRA_CONFIG CADDY_SERVER_EXTRA_DIRECTIVES)
readonly -A FRANKENPHP_UPSTREAM_REMEDIES=(
    [SERVER_NAME]="set FRANKENPHP_HTTP_PORT for the port; a host name or HTTPS needs an own Caddyfile"
    [SERVER_ROOT]="set APP_PUBLIC_DIR for the public directory"
    [FRANKENPHP_CONFIG]="set FRANKENPHP_MODE=worker for the worker mode; other options need an own Caddyfile"
    [CADDY_GLOBAL_OPTIONS]="write the global options into an own Caddyfile"
    [CADDY_EXTRA_CONFIG]="write the other sites into an own Caddyfile"
    [CADDY_SERVER_EXTRA_DIRECTIVES]="write the other directives into an own Caddyfile"
)

# PHP settings of the requests and their Dockerfile defaults, restored when a variable is unset or empty;
# PHP_DISABLE_FUNCTIONS is restored only when unset, because empty disables no function
readonly -A FRANKENPHP_PHP_DEFAULTS=(
    [PHP_MAX_EXECUTION_TIME]=30
    [PHP_MAX_FILE_UPLOADS]=20
    [PHP_MAX_INPUT_TIME]=60
    [PHP_MAX_INPUT_VARS]=1000
    [PHP_MEMORY_LIMIT]=256M
    [PHP_POST_MAX_SIZE]=50M
    [PHP_UPLOAD_MAX_FILESIZE]=50M
    [PHP_DISPLAY_ERRORS]=0
    [PHP_EXPOSE]=0
    [PHP_ALLOW_URL_FOPEN]=0
    [PHP_ALLOW_URL_INCLUDE]=0
    [PHP_DATE_TIMEZONE]=UTC
)
readonly FRANKENPHP_DEFAULT_DISABLE_FUNCTIONS="exec,passthru,shell_exec,system,proc_open,popen"

# Caddyfile FrankenPHP reads, chosen by flavor_configure
FRANKENPHP_CADDYFILE_PATH=""

#------------------------------------------------------------------------------
# Entry points of the flavor, called by the entrypoint in this order
#------------------------------------------------------------------------------

# Prepares the environment before anything is logged.
flavor_environment() {
    local name

    # A variable passed without a value (-e VAR with VAR unset on the host) is removed from the container; restore the
    # Dockerfile defaults of the values the server, the health check and the stop depend on
    export FRANKENPHP_HTTP_PORT="${FRANKENPHP_HTTP_PORT:-$FRANKENPHP_DEFAULT_HTTP_PORT}"
    export FRANKENPHP_MODE="${FRANKENPHP_MODE:-$FRANKENPHP_DEFAULT_MODE}"
    export FRANKENPHP_MAX_REQUESTS="${FRANKENPHP_MAX_REQUESTS:-$FRANKENPHP_DEFAULT_MAX_REQUESTS}"
    export FRANKENPHP_ADMIN_ADDRESS="${FRANKENPHP_ADMIN_ADDRESS:-$FRANKENPHP_DEFAULT_ADMIN_ADDRESS}"
    export FRANKENPHP_STOP_TIMEOUT="${FRANKENPHP_STOP_TIMEOUT:-$FRANKENPHP_DEFAULT_STOP_TIMEOUT}"
    export HEALTHCHECK_PATH="${HEALTHCHECK_PATH:-$FRANKENPHP_DEFAULT_HEALTHCHECK_PATH}"

    for name in "${!FRANKENPHP_PHP_DEFAULTS[@]}"; do
        if [[ -z "${!name:-}" ]]; then
            export "${name}=${FRANKENPHP_PHP_DEFAULTS[$name]}"
        fi
    done
    export PHP_DISABLE_FUNCTIONS="${PHP_DISABLE_FUNCTIONS-$FRANKENPHP_DEFAULT_DISABLE_FUNCTIONS}"
}

# Checks the FrankenPHP settings and chooses the Caddyfile, after the application directories exist.
flavor_configure() {
    log INFO "Configuring FrankenPHP..."

    if [[ ! "$FRANKENPHP_HTTP_PORT" =~ ^[0-9]{1,5}$ ]] \
        || ((10#$FRANKENPHP_HTTP_PORT < 1 || 10#$FRANKENPHP_HTTP_PORT > 65535)); then
        log ERROR "FRANKENPHP_HTTP_PORT must be a port from 1 to 65535 (got '${FRANKENPHP_HTTP_PORT}')"
        log INFO "Remedy: unset FRANKENPHP_HTTP_PORT or set the port FrankenPHP serves HTTP on, for example" \
            "${FRANKENPHP_DEFAULT_HTTP_PORT}"
        exit 1
    fi
    export FRANKENPHP_HTTP_PORT="$((10#$FRANKENPHP_HTTP_PORT))"

    if [[ ! "$FRANKENPHP_MODE" =~ ^(classic|worker)$ ]]; then
        log ERROR "FRANKENPHP_MODE must be classic or worker (got '${FRANKENPHP_MODE}')"
        log INFO "Remedy: unset FRANKENPHP_MODE for classic, where every request runs the entry script, or set" \
            "worker, where workers boot the entry script once and serve request after request"
        exit 1
    fi

    # The workers of the worker mode: unset or empty, twice the CPUs FrankenPHP may run on
    local default_workers cpus
    cpus="$(nproc)"
    default_workers=$((cpus * FRANKENPHP_WORKERS_PER_CPU))
    export FRANKENPHP_WORKER_COUNT="${FRANKENPHP_WORKER_COUNT:-$default_workers}"
    if [[ ! "$FRANKENPHP_WORKER_COUNT" =~ ^[0-9]{1,4}$ ]] || ((10#$FRANKENPHP_WORKER_COUNT == 0)); then
        log ERROR "FRANKENPHP_WORKER_COUNT must be a positive number of workers (got '${FRANKENPHP_WORKER_COUNT}')"
        log INFO "Remedy: unset it for ${default_workers} (${FRANKENPHP_WORKERS_PER_CPU} per CPU), or set the number" \
            "of workers of the worker mode"
        exit 1
    fi
    export FRANKENPHP_WORKER_COUNT="$((10#$FRANKENPHP_WORKER_COUNT))"

    if [[ ! "$FRANKENPHP_MAX_REQUESTS" =~ ^[0-9]{1,9}$ ]]; then
        log ERROR "FRANKENPHP_MAX_REQUESTS must be a number of requests (got '${FRANKENPHP_MAX_REQUESTS}')"
        log INFO "Remedy: unset it or set 0 to never restart a PHP thread, or the requests after which FrankenPHP" \
            "restarts one, for example 500"
        exit 1
    fi
    export FRANKENPHP_MAX_REQUESTS="$((10#$FRANKENPHP_MAX_REQUESTS))"

    frankenphp_check_admin_address

    if [[ ! "$FRANKENPHP_STOP_TIMEOUT" =~ ^[0-9]{1,5}$ ]]; then
        log ERROR "FRANKENPHP_STOP_TIMEOUT must be a number of seconds (got '${FRANKENPHP_STOP_TIMEOUT}')"
        log INFO "Remedy: unset it for ${FRANKENPHP_DEFAULT_STOP_TIMEOUT}, or set the seconds a stop may take before" \
            "the requests still running are cut, 0 for no limit"
        exit 1
    fi
    export FRANKENPHP_STOP_TIMEOUT="$((10#$FRANKENPHP_STOP_TIMEOUT))"

    if [[ ! "$HEALTHCHECK_PATH" =~ $FRANKENPHP_HEALTHCHECK_PATH_PATTERN ||
        "$HEALTHCHECK_PATH" =~ $FRANKENPHP_HEALTHCHECK_DOT_SEGMENT_PATTERN ]]; then
        log ERROR "HEALTHCHECK_PATH must be an absolute URL path of letters, digits and / _ . ~ -, without a query" \
            "and without a . or .. segment (got '${HEALTHCHECK_PATH}')"
        log INFO "Remedy: unset HEALTHCHECK_PATH or set the path the Caddyfile answers for the health check, for" \
            "example ${FRANKENPHP_DEFAULT_HEALTHCHECK_PATH}"
        exit 1
    fi

    local origin
    if [[ -n "${FRANKENPHP_CADDYFILE:-}" ]]; then
        FRANKENPHP_CADDYFILE_PATH="$FRANKENPHP_CADDYFILE"
        if [[ "$FRANKENPHP_CADDYFILE_PATH" != /* ]]; then
            FRANKENPHP_CADDYFILE_PATH="${APP_BASE_DIR}/${FRANKENPHP_CADDYFILE_PATH}"
        fi
        if [[ ! -f "$FRANKENPHP_CADDYFILE_PATH" || ! -r "$FRANKENPHP_CADDYFILE_PATH" ]]; then
            log ERROR "FRANKENPHP_CADDYFILE names no readable file: ${FRANKENPHP_CADDYFILE_PATH}"
            log INFO "Remedy: set FRANKENPHP_CADDYFILE to the Caddyfile, absolute or relative to ${APP_BASE_DIR}," \
                "or unset it to use ${APP_BASE_DIR}/Caddyfile or the image's ${FRANKENPHP_IMAGE_CADDYFILE}"
            exit 1
        fi
        origin="FRANKENPHP_CADDYFILE"
    elif [[ -f "${APP_BASE_DIR}/Caddyfile" ]]; then
        FRANKENPHP_CADDYFILE_PATH="${APP_BASE_DIR}/Caddyfile"
        origin="the application's"
    else
        FRANKENPHP_CADDYFILE_PATH="$FRANKENPHP_IMAGE_CADDYFILE"
        origin="the image's, the application has no Caddyfile"
    fi

    # The image's Caddyfile runs the entry script as the worker; without it FrankenPHP would retry the boot and stop
    local entry_script
    entry_script="$(app_public_path)/index.php"
    if [[ "$FRANKENPHP_MODE" == worker && "$FRANKENPHP_CADDYFILE_PATH" == "$FRANKENPHP_IMAGE_CADDYFILE" ]] \
        && [[ ! -f "$entry_script" || ! -r "$entry_script" ]]; then
        log ERROR "FRANKENPHP_MODE=worker needs the entry script ${entry_script}, which is missing or not readable" \
            "by $(current_user_label)"
        log INFO "Remedy: mount the application at ${APP_BASE_DIR} with its worker script as" \
            "${APP_PUBLIC_DIR}/index.php, or unset FRANKENPHP_MODE for the classic mode"
        exit 1
    fi

    # The file is used as it is; say which variables it does not read, the usual cause of an unhealthy container
    local variable
    local -a unread=()
    for variable in "${FRANKENPHP_CADDYFILE_VARIABLES[@]}"; do
        if ! frankenphp_caddyfile_reads "$variable"; then
            unread+=("$variable")
        fi
    done

    log INFO "FrankenPHP configuration: ${FRANKENPHP_CADDYFILE_PATH} (${origin}), expected to read" \
        "{\$FRANKENPHP_HTTP_PORT} (${FRANKENPHP_HTTP_PORT}) and {\$HEALTHCHECK_PATH} (${HEALTHCHECK_PATH}), which it" \
        "answers itself for the health check"
    if [[ ${#unread[@]} -gt 0 ]]; then
        log WARNING "${FRANKENPHP_CADDYFILE_PATH} does not read ${unread[*]}: FrankenPHP keeps the values the file" \
            "sets there, and the health check fails unless the file answers ${HEALTHCHECK_PATH} on port" \
            "${FRANKENPHP_HTTP_PORT}"
        log INFO "Remedy: serve http://:{\$FRANKENPHP_HTTP_PORT} and answer {\$HEALTHCHECK_PATH} to the loopback" \
            "address in the file (docs/configuration.md, FrankenPHP)"
    fi

    # The variables of the upstream image mean something only to a Caddyfile that reads them
    for variable in "${FRANKENPHP_UPSTREAM_VARIABLES[@]}"; do
        if [[ -n "${!variable:-}" ]] && ! frankenphp_caddyfile_reads "$variable"; then
            log WARNING "${variable} is set, but ${FRANKENPHP_CADDYFILE_PATH} does not read it: it is ignored"
            log INFO "Remedy: ${FRANKENPHP_UPSTREAM_REMEDIES[$variable]}"
        fi
    done

    if [[ "$FRANKENPHP_MODE" == worker ]]; then
        log INFO "Mode: worker (FRANKENPHP_MODE), ${FRANKENPHP_WORKER_COUNT} workers (FRANKENPHP_WORKER_COUNT) boot" \
            "${entry_script} once and serve request after request"
    else
        log INFO "Mode: classic (FRANKENPHP_MODE), every request runs ${entry_script}"
    fi

    if ((FRANKENPHP_STOP_TIMEOUT > 0)); then
        log INFO "On a stop, requests in flight get up to ${FRANKENPHP_STOP_TIMEOUT} seconds" \
            "(FRANKENPHP_STOP_TIMEOUT); FrankenPHP is then ended and the container exits with status 143"
    else
        log INFO "On a stop, FrankenPHP waits for the requests in flight however long they take" \
            "(FRANKENPHP_STOP_TIMEOUT=0), until the runtime kills the container"
    fi

    log SUCCESS "FrankenPHP configured"
}

# Starts FrankenPHP in APP_BASE_DIR under tini, through yii2-frankenphp, when no command is given; in root mode both run
# as www-data. Only FrankenPHP scans the directory of the PHP settings of the requests.
flavor_start() {
    local -a command=("$FRANKENPHP_RUNNER" run --config "$FRANKENPHP_CADDYFILE_PATH" --adapter caddyfile)

    if ! cd -- "$APP_BASE_DIR" 2>/dev/null; then
        log ERROR "Cannot change to the application directory ${APP_BASE_DIR} as $(current_user_label)"
        log INFO "Remedy: mount the application at ${APP_BASE_DIR}, or set APP_BASE_DIR to where it is mounted"
        exit 1
    fi

    # An empty entry stands for PHP's own scan directory (conf.d); a value set for the container keeps its directories
    export PHP_INI_SCAN_DIR="${PHP_INI_SCAN_DIR-}:${FRANKENPHP_INI_DIR}"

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

# Usage: frankenphp_caddyfile_reads <variable>
# Succeeds when the chosen Caddyfile reads the variable, as {$VAR} or {$VAR:default}.
frankenphp_caddyfile_reads() {
    grep -qF -e "{\$${1}}" -e "{\$${1}:" -- "$FRANKENPHP_CADDYFILE_PATH"
}

# Accepts off, a Unix socket (unix//absolute/path) or a loopback address with a port other than FRANKENPHP_HTTP_PORT:
# the admin API changes the whole configuration, so it is never reachable from outside the container.
frankenphp_check_admin_address() {
    local value="$FRANKENPHP_ADMIN_ADDRESS"
    if [[ "$value" == off ]]; then
        return 0
    fi
    if [[ "$value" =~ ^unix//[A-Za-z0-9._/-]+$ ]]; then
        return 0
    fi
    if [[ "$value" =~ ^(localhost|127\.[0-9]{1,3}\.[0-9]{1,3}\.[0-9]{1,3}|\[::1\]):([0-9]{1,5})$ ]] \
        && ((10#${BASH_REMATCH[2]} >= 1 && 10#${BASH_REMATCH[2]} <= 65535)) \
        && ((10#${BASH_REMATCH[2]} != FRANKENPHP_HTTP_PORT)); then
        return 0
    fi
    log ERROR "FRANKENPHP_ADMIN_ADDRESS must be off, a Unix socket such as unix//tmp/frankenphp-admin.sock, or a" \
        "loopback address such as localhost:2019 on another port than FRANKENPHP_HTTP_PORT (got '${value}')"
    log INFO "Remedy: unset it to keep the admin API off, or set unix//tmp/frankenphp-admin.sock to restart the" \
        "workers or read the metrics from inside the container"
    exit 1
}
