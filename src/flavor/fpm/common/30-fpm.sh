#!/bin/bash
#==============================================================================
# Steps of the fpm flavor (05-flavor.sh): PHP-FPM as the container's only
# process, FastCGI on port 9000 for a web server in another container
#
# The pool is the one of the apache flavor (php-fpm.d/zz-docker.conf), with the
# listener and the stop timeout of zz-fpm.conf. PHP-FPM runs in the foreground
# as the main process, so `docker stop` sends SIGQUIT, the image's stop signal,
# to its master: idle workers exit at once, a worker running a request gets
# PHP_FPM_PROCESS_CONTROL_TIMEOUT seconds before the master terminates it.
#==============================================================================

# Longest PHP_FPM_PING_PATH: the health check sends it three times in its request, which stays far below what one
# FastCGI record holds (65,535 bytes)
readonly FPM_MAX_PING_PATH_LENGTH=1024

#------------------------------------------------------------------------------
# Entry points of the flavor, called by the entrypoint in this order
#------------------------------------------------------------------------------

# Prepares the environment before anything is logged: nothing, the pool and server.ini hold the defaults.
flavor_environment() {
    :
}

# Checks the PHP-FPM settings the image depends on, after the application directories exist.
flavor_configure() {
    log INFO "Configuring PHP-FPM..."

    # The health check asks PHP-FPM for this page; PHP-FPM accepts these characters in it. Removed from the container
    # (-e PHP_FPM_PING_PATH without a value), the image's default is gone too.
    if [[ ! "${PHP_FPM_PING_PATH-}" =~ ^/[a-zA-Z0-9/_.~-]+$ ]]; then
        log ERROR "PHP_FPM_PING_PATH must be an absolute URL path of letters, digits, slash, underscore, hyphen, dot or tilde (got '${PHP_FPM_PING_PATH-}')"
        log INFO "Remedy: set PHP_FPM_PING_PATH to a path such as /fpm-ping, the image's default; the health check" \
            "needs the ping page"
        exit 1
    fi
    if ((${#PHP_FPM_PING_PATH} > FPM_MAX_PING_PATH_LENGTH)); then
        log ERROR "PHP_FPM_PING_PATH must be at most ${FPM_MAX_PING_PATH_LENGTH} characters long (got ${#PHP_FPM_PING_PATH})"
        log INFO "Remedy: set PHP_FPM_PING_PATH to a short path such as /fpm-ping; the health check needs the ping page"
        exit 1
    fi

    # The status page is opt-in, as in the apache flavor: PHP-FPM answers it to every FastCGI client, so it is
    # configured only with ENABLE_FPM_STATUS=true; an empty path disables it
    if [[ "${ENABLE_FPM_STATUS:-false}" == "true" ]]; then
        if [[ -n "${PHP_FPM_STATUS_PATH-}" && ! "$PHP_FPM_STATUS_PATH" =~ ^/[a-zA-Z0-9/_.~-]+$ ]]; then
            log ERROR "PHP_FPM_STATUS_PATH must be an absolute URL path of letters, digits, slash, underscore, hyphen, dot or tilde (got '${PHP_FPM_STATUS_PATH}')"
            log INFO "Remedy: set a path such as /fpm-status, or an empty value to disable the status page"
            exit 1
        fi
    else
        export PHP_FPM_STATUS_PATH=""
    fi

    # Unset, zz-fpm.conf applies its default
    if [[ -n "${PHP_FPM_PROCESS_CONTROL_TIMEOUT+set}" ]]; then
        if [[ ! "$PHP_FPM_PROCESS_CONTROL_TIMEOUT" =~ ^[0-9]{1,4}$ ]]; then
            log ERROR "PHP_FPM_PROCESS_CONTROL_TIMEOUT must be a number of seconds (got '${PHP_FPM_PROCESS_CONTROL_TIMEOUT}')"
            log INFO "Remedy: unset it, or set it to the seconds a running request may take when the container stops"
            exit 1
        fi
        export PHP_FPM_PROCESS_CONTROL_TIMEOUT="$((10#$PHP_FPM_PROCESS_CONTROL_TIMEOUT))"
    fi

    log SUCCESS "PHP-FPM configured (FastCGI on port 9000, status page ${PHP_FPM_STATUS_PATH:-disabled})"
}

# Starts PHP-FPM in the foreground as the container's main process when no command is given, with the PHP settings of
# the requests.
flavor_start() {
    php_server_ini_export
    exec php-fpm --nodaemonize
}

# Runs the command given to the container as its main process.
flavor_exec() {
    exec "$@"
}
