#!/bin/bash
#==============================================================================
# Steps of the apache flavor (05-flavor.sh): the Apache runtime configuration
# (ports, defines, SSL certificates and health endpoints) and the start of
# supervisord, which runs Apache and PHP-FPM
#
# The configuration under /etc/apache2 is static. This step only decides which
# <IfDefine> sections apply and writes them, with the ports and the certificate
# paths, to an environment file sourced by /etc/apache2/envvars (and therefore
# by every apache2ctl invocation, including supervisord restarts and
# docker exec as the container user).
#==============================================================================

readonly APACHE_RUNTIME_ENV_FILE="${YII2_RUN_DIR}/apache/runtime.env"
readonly SSL_GENERATED_DIR="${YII2_RUN_DIR}/ssl"

# APACHE_DOCUMENT_ROOT of the image; a container cannot tell an explicit value equal to it from the image default
readonly APP_DEFAULT_DOCUMENT_ROOT="${APP_DEFAULT_BASE_DIR}/${APP_DEFAULT_PUBLIC_DIR}"

# Default of APACHE_STATIC_CACHE_MAX_AGE, as in the Dockerfile (one year, the lifetime the image always sent); restored
# when the variable is unset or empty
readonly APACHE_DEFAULT_STATIC_CACHE_MAX_AGE=31536000
# Largest APACHE_STATIC_CACHE_MAX_AGE: mod_expires reads the seconds as a C int, and RFC 9111 caps delta-seconds there
readonly APACHE_MAX_STATIC_CACHE_MAX_AGE=2147483647

# Certificate pair chosen by ssl_prepare_certificates
SSL_ACTIVE_CERT_FILE=""
SSL_ACTIVE_KEY_FILE=""
# true once apache_configure enabled SSL, the only case where Apache listens on APACHE_HTTPS_PORT
SSL_ACTIVE=false

apache_configure() {
    local -a defines=()
    local ssl_dir="${SSL_DIR:-/etc/apache2/ssl}"
    ssl_dir="${ssl_dir%/}"
    local ssl_cert_file="${SSL_CERT_FILE:-${ssl_dir}/cert.pem}"
    local ssl_key_file="${SSL_KEY_FILE:-${ssl_dir}/key.pem}"
    local ssl_chain_file="${SSL_CHAIN_FILE:-}"
    local ssl_auto_generate="${SSL_AUTO_GENERATE:-true}"
    local http_port https_port health_path status_path ping_path static_cache_max_age
    local document_root
    document_root="$(app_document_root)"

    # Equivalent directory spellings must produce the same public-subtree exception. Keep the filesystem root.
    while [[ "$document_root" == */ && "$document_root" != / ]]; do
        document_root="${document_root%/}"
    done

    log INFO "Configuring Apache..."

    http_port="$(apache_port APACHE_HTTP_PORT 80)"
    https_port="$(apache_port APACHE_HTTPS_PORT 443)"
    health_path="$(apache_endpoint_path HEALTHCHECK_PATH /health)"
    status_path="$(apache_endpoint_path PHP_FPM_STATUS_PATH /fpm-status)"
    ping_path="$(apache_endpoint_path PHP_FPM_PING_PATH /fpm-ping)"
    static_cache_max_age="$(apache_static_cache_max_age)"

    if [[ "$static_cache_max_age" == 0 ]]; then
        log INFO "Browsers revalidate images, CSS, JavaScript and fonts on every use (APACHE_STATIC_CACHE_MAX_AGE=0)"
    elif [[ "$static_cache_max_age" != "$APACHE_DEFAULT_STATIC_CACHE_MAX_AGE" ]]; then
        log INFO "Browsers may cache images, CSS, JavaScript and fonts for ${static_cache_max_age} seconds" \
            "(APACHE_STATIC_CACHE_MAX_AGE)"
    fi

    SSL_ACTIVE_CERT_FILE="$ssl_cert_file"
    SSL_ACTIVE_KEY_FILE="$ssl_key_file"

    if [[ "${APACHE_SSL_ENABLED:-true}" != "true" ]]; then
        log INFO "SSL is disabled via APACHE_SSL_ENABLED=false"
    elif [[ "$http_port" == "$https_port" ]]; then
        log ERROR "APACHE_HTTP_PORT and APACHE_HTTPS_PORT are both ${http_port}"
        log WARNING "SSL setup failed, falling back to HTTP-only"
    elif ssl_prepare_certificates "$ssl_dir" "$ssl_cert_file" "$ssl_key_file" "$ssl_auto_generate"; then
        SSL_ACTIVE=true
        defines+=(SSL_ENABLED)
        if [[ "$https_port" == "443" ]]; then
            defines+=(SSL_DEFAULT_PORT)
        fi

        if [[ "${APACHE_SSL_REDIRECT:-false}" == "true" ]]; then
            log INFO "HTTPS enabled on port ${https_port} with HTTP to HTTPS redirect"
            defines+=(SSL_REDIRECT)
        else
            log INFO "HTTPS enabled on port ${https_port} alongside HTTP on port ${http_port}"
        fi

        if [[ -n "$ssl_chain_file" ]]; then
            if [[ -f "$ssl_chain_file" && -r "$ssl_chain_file" ]]; then
                defines+=(SSL_CHAIN)
            else
                log WARNING "SSL_CHAIN_FILE not found or not readable by $(current_user_label), ignoring: ${ssl_chain_file}"
            fi
        fi

        # OCSP stapling only makes sense for CA-issued certificates
        if [[ "$ssl_auto_generate" == "true" || "${APACHE_DISABLE_OCSP_STAPLING:-false}" == "true" ]]; then
            log INFO "OCSP stapling disabled"
        else
            log INFO "OCSP stapling enabled (external certificates)"
            defines+=(SSL_STAPLING)
        fi
    else
        log WARNING "SSL setup failed, falling back to HTTP-only"
    fi

    if [[ "${ENABLE_HEALTH_ENDPOINT:-true}" == "true" ]]; then
        defines+=(HEALTH_ENDPOINT)
    fi

    if [[ "${ENABLE_FPM_STATUS:-false}" == "true" ]]; then
        defines+=(FPM_STATUS)
    fi

    local arguments="${APACHE_ARGUMENTS:-}"
    local define
    for define in "${defines[@]}"; do
        arguments+=" -D ${define}"
    done

    # The directory belongs to the running user (root-owned in root mode), so no other user can replace the file
    {
        echo "# Generated by the entrypoint at container start. Do not edit."
        apache_env_line APACHE_ARGUMENTS "${arguments# }"
        apache_env_line APACHE_HTTP_PORT "$http_port"
        apache_env_line APACHE_HTTPS_PORT "$https_port"
        apache_env_line HEALTHCHECK_PATH "$health_path"
        apache_env_line HEALTHCHECK_PATH_REGEX "$(apache_regex_literal "$health_path")"
        apache_env_line PHP_FPM_STATUS_PATH_REGEX "$(apache_regex_literal "$status_path")"
        apache_env_line PHP_FPM_PING_PATH_REGEX "$(apache_regex_literal "$ping_path")"
        apache_env_line APACHE_DOCUMENT_ROOT "$document_root"
        apache_env_line APACHE_DOCUMENT_ROOT_REGEX "$(apache_regex_literal "$document_root")"
        apache_env_line APP_BASE_DIR_REGEX "$(apache_regex_literal "$APP_BASE_DIR")"
        apache_env_line APACHE_STATIC_CACHE_MAX_AGE "$static_cache_max_age"
        apache_env_line SSL_CERT_FILE "$SSL_ACTIVE_CERT_FILE"
        apache_env_line SSL_KEY_FILE "$SSL_ACTIVE_KEY_FILE"
        apache_env_line SSL_CHAIN_FILE "$ssl_chain_file"
    } >"$APACHE_RUNTIME_ENV_FILE"
    chmod 0644 "$APACHE_RUNTIME_ENV_FILE"

    export APACHE_DOCUMENT_ROOT="$document_root" APACHE_HTTP_PORT="$http_port" APACHE_HTTPS_PORT="$https_port"
    export APACHE_STATIC_CACHE_MAX_AGE="$static_cache_max_age"

    log SUCCESS "Apache configured (defines: ${defines[*]:-none})"
}

# Prints the Apache document root: APACHE_DOCUMENT_ROOT when it is set to anything but its image default (an empty value
# included, as before), otherwise the public directory of the application, which is that default with the defaults.
app_document_root() {
    local document_root="${APACHE_DOCUMENT_ROOT-}"

    while [[ "$document_root" == */ && "$document_root" != / ]]; do
        document_root="${document_root%/}"
    done

    if [[ -z "${APACHE_DOCUMENT_ROOT+set}" || "$document_root" == "$APP_DEFAULT_DOCUMENT_ROOT" ]]; then
        app_public_path
    else
        printf '%s' "$APACHE_DOCUMENT_ROOT"
    fi
}

# Endpoint variables are URL paths, not query strings, fragments or Apache syntax.
apache_endpoint_path() {
    local value="${!1-$2}"

    # Do not substitute another path for an explicitly empty FPM setting.
    if [[ "$1" == PHP_FPM_* && -z "$value" ]]; then
        return 0
    fi
    if [[ "$1" == HEALTHCHECK_PATH && -z "$value" ]]; then value="$2"; fi

    if [[ "$value" != /* || "$value" =~ [[:space:][:cntrl:]] || "$value" == *\"* ||
        "$value" == *\\* || "$value" == *\?* || "$value" == *\#* ]]; then
        log ERROR "$1 must be an absolute URL path without whitespace, quotes, backslashes, a query or a fragment"
        exit 1
    fi

    if [[ "$1" == PHP_FPM_* && ! "$value" =~ ^/[a-zA-Z0-9/_.~-]+$ ]]; then
        log ERROR "$1 must use only letters, digits, slash, underscore, hyphen, dot or tilde, as required by PHP-FPM"
        exit 1
    fi

    printf '%s' "$value"
}

# Keep configured paths literal when they are embedded in Apache regex matchers.
apache_regex_literal() {
    printf '%s' "$1" | sed 's/[][\\.^$*+?(){}|]/\\&/g'
}

# Prints a validated port number from a variable, or exits with an explanation.
# Usage: apache_port <VARIABLE> <default>
apache_port() {
    local value="${!1:-$2}"

    if [[ ! "$value" =~ ^[0-9]{1,5}$ ]] || ((10#$value < 1 || 10#$value > 65535)); then
        log ERROR "$1 must be a port number between 1 and 65535 (got '${value}')"
        exit 1
    fi

    printf '%s' "$((10#$value))"
}

# Prints the seconds of APACHE_STATIC_CACHE_MAX_AGE, the lifetime mod_expires gives the static file types of
# vhost-common.conf (Cache-Control max-age and Expires), or exits with an explanation. Unset or empty takes the default;
# 0 makes browsers revalidate those files on every use, as they do for HTML.
apache_static_cache_max_age() {
    local value="${APACHE_STATIC_CACHE_MAX_AGE:-$APACHE_DEFAULT_STATIC_CACHE_MAX_AGE}"

    if [[ ! "$value" =~ ^[0-9]{1,10}$ ]] || ((10#$value > APACHE_MAX_STATIC_CACHE_MAX_AGE)); then
        log ERROR "APACHE_STATIC_CACHE_MAX_AGE must be a number of seconds from 0 to" \
            "${APACHE_MAX_STATIC_CACHE_MAX_AGE} (got '${value}')"
        log INFO "Remedy: set it to ${APACHE_DEFAULT_STATIC_CACHE_MAX_AGE} (one year, the default) when file names" \
            "change with their content, or to 0 to make browsers revalidate static files on every use"
        exit 1
    fi

    printf '%s' "$((10#$value))"
}

# Exits with an explanation when a non-root user cannot bind the ports Apache listens on: APACHE_HTTP_PORT, and
# APACHE_HTTPS_PORT only when SSL is active (ports.conf). Docker allows every port (ip_unprivileged_port_start=0); hosts
# networking, some Kubernetes runtimes and build steps keep the 1024 limit.
apache_check_ports() {
    local start variable
    local -a variables=(APACHE_HTTP_PORT)

    if is_root || [[ ! -r /proc/sys/net/ipv4/ip_unprivileged_port_start ]]; then
        return 0
    fi

    if [[ "$SSL_ACTIVE" == true ]]; then
        variables+=(APACHE_HTTPS_PORT)
    fi

    start="$(</proc/sys/net/ipv4/ip_unprivileged_port_start)"
    for variable in "${variables[@]}"; do
        if ((${!variable} < start)); then
            log ERROR "Port ${!variable} is privileged here (ip_unprivileged_port_start=${start}) and $(current_user_label) cannot bind it"
            log INFO "Remedy: set ${variable} to a port >= ${start} (for example APACHE_HTTP_PORT=8080, APACHE_HTTPS_PORT=8443)"
            exit 1
        fi
    done
}

# Prints a POSIX shell export line with a single-quoted value.
apache_env_line() {
    local value="${2//\'/\'\\\'\'}"
    printf "export %s='%s'\n" "$1" "$value"
}

# Prints how long supervisord waits for Apache's graceful stop before it kills Apache (stopwaitsecs of the apache2
# program): APACHE_GRACEFUL_SHUTDOWN_TIMEOUT itself. Apache's own timeout does not end a request that still waits for
# PHP-FPM (its children finish their requests), so supervisord's kill is the bound; supervisord acts on its next
# one-second tick. With 0, or a value that is not a number of seconds, Apache waits indefinitely, and so does
# supervisord, until the container runtime ends the stop.
apache_stop_wait_seconds() {
    local timeout="${APACHE_GRACEFUL_SHUTDOWN_TIMEOUT:-0}"

    if [[ "$timeout" =~ ^[0-9]{1,5}$ ]] && ((10#$timeout > 0)); then
        printf '%s' "$((10#$timeout))"
    else
        printf '%s' 86400
    fi
}

# Uses existing certificates, or generates a self-signed pair in the runtime directory when allowed. Sets
# SSL_ACTIVE_CERT_FILE and SSL_ACTIVE_KEY_FILE. Returns 1 when no usable pair exists.
ssl_prepare_certificates() {
    local ssl_dir="$1"
    local ssl_cert_file="$2"
    local ssl_key_file="$3"
    local ssl_auto_generate="$4"

    if [[ -f "$ssl_cert_file" && -f "$ssl_key_file" ]]; then
        if [[ ! -r "$ssl_cert_file" || ! -r "$ssl_key_file" ]]; then
            log ERROR "SSL certificate or key is not readable by $(current_user_label): ${ssl_cert_file}, ${ssl_key_file}"
            log INFO "Remedy: make both files readable for this user (for example chgrp to its group and chmod 0640), or set APACHE_SSL_ENABLED=false"
            return 1
        fi

        log INFO "Using existing SSL certificates"
        if [[ "${DEBUG_ENTRYPOINT:-false}" == "true" ]]; then
            log DEBUG "Certificate: ${ssl_cert_file} ($(openssl x509 -in "$ssl_cert_file" -subject -enddate -noout 2>/dev/null | tr '\n' ' '))"
            log DEBUG "Private key: ${ssl_key_file}"
        fi
        return 0
    fi

    if [[ "$ssl_auto_generate" != "true" ]]; then
        log WARNING "SSL certificates not found and auto-generation is disabled"
        log INFO "Please mount certificates or set SSL_AUTO_GENERATE=true"
        return 1
    fi

    # An OpenSSL configuration shipped in SSL_DIR wins over the image default; root only loads one that no other user
    # can modify, because an OpenSSL configuration can load arbitrary modules
    local ssl_config="/etc/apache2/ssl/openssl.conf"
    if [[ -f "${ssl_dir}/openssl.conf" && -r "${ssl_dir}/openssl.conf" ]]; then
        if ! is_root || path_trusted_by_root "${ssl_dir}/openssl.conf"; then
            ssl_config="${ssl_dir}/openssl.conf"
        else
            log WARNING "Ignoring ${ssl_dir}/openssl.conf: as root only a file owned by root and not writable by others is loaded"
        fi
    fi

    SSL_ACTIVE_CERT_FILE="${SSL_GENERATED_DIR}/cert.pem"
    SSL_ACTIVE_KEY_FILE="${SSL_GENERATED_DIR}/key.pem"

    log INFO "Generating self-signed SSL certificates for HTTP/2 in ${SSL_GENERATED_DIR}..."
    if ! (umask 077 && openssl req -x509 -newkey rsa:2048 -nodes \
        -keyout "$SSL_ACTIVE_KEY_FILE" -out "$SSL_ACTIVE_CERT_FILE" \
        -days 365 -config "$ssl_config" -extensions v3_req \
        -sha256 >/dev/null 2>&1); then
        log ERROR "Failed to generate SSL certificates"
        rm -f "$SSL_ACTIVE_KEY_FILE" "$SSL_ACTIVE_CERT_FILE"
        return 1
    fi

    chmod 644 "$SSL_ACTIVE_CERT_FILE"
    chmod 600 "$SSL_ACTIVE_KEY_FILE"

    log SUCCESS "Self-signed SSL certificates generated"
    log DEBUG "Certificate: ${SSL_ACTIVE_CERT_FILE}"
    log DEBUG "Private key: ${SSL_ACTIVE_KEY_FILE}"
    return 0
}

#------------------------------------------------------------------------------
# Entry points of the flavor, called by the entrypoint in this order
#------------------------------------------------------------------------------

# Prepares the environment before anything is logged.
flavor_environment() {
    # Docker and Compose remove an image variable passed without a value (-e VAR with VAR unset on the host), and
    # supervisord refuses its configuration when %(ENV_PHP_DISABLE_FUNCTIONS)s cannot be expanded. Restore the
    # Dockerfile default in that case; an explicitly empty value stays empty.
    export PHP_DISABLE_FUNCTIONS="${PHP_DISABLE_FUNCTIONS-exec,passthru,shell_exec,system,proc_open,popen}"
    # supervisord reads it for the stopwaitsecs of Apache (conf.d/apache2.conf), so it must always be set
    YII2_APACHE_STOPWAITSECS="$(apache_stop_wait_seconds)"
    export YII2_APACHE_STOPWAITSECS
}

# Apache ports, defines, SSL certificates and health endpoints, after the application directories exist.
flavor_configure() {
    YII2_APACHE_CONFIGURED=false
    if [[ "${SERVICE_TYPE:-}" == "apache-fpm" ]] && command -v apache2 >/dev/null 2>&1; then
        YII2_APACHE_CONFIGURED=true
        apache_configure
    fi
}

# Starts supervisord, the container's main process, when no command is given.
flavor_start() {
    if [[ "$YII2_APACHE_CONFIGURED" == true ]]; then
        apache_check_ports
    fi
    # As root, --user root states the choice and silences the supervisord privilege warning
    if is_root; then
        exec supervisord -c /etc/supervisor/supervisord.conf --user root
    fi
    exec supervisord -c /etc/supervisor/supervisord.conf
}

# Runs the command given to the container as its main process.
flavor_exec() {
    exec "$@"
}
