#!/bin/bash
set -euo pipefail

#==============================================================================
# Docker Entrypoint - Generic for all services
#==============================================================================

# Load common functionalities
for script in /usr/local/lib/yii2-docker/common/*.sh; do
    source "$script"
done

# Main execution
main() {
    # Docker and Compose remove an image variable passed without a value (-e VAR with VAR unset on the host), and
    # supervisord refuses its configuration when %(ENV_PHP_DISABLE_FUNCTIONS)s cannot be expanded. Restore the
    # Dockerfile default in that case; an explicitly empty value stays empty.
    export PHP_DISABLE_FUNCTIONS="${PHP_DISABLE_FUNCTIONS-exec,passthru,shell_exec,system,proc_open,popen}"
    # supervisord reads it for the stopwaitsecs of Apache (conf.d/apache2.conf), so it must always be set
    YII2_APACHE_STOPWAITSECS="$(apache_stop_wait_seconds)"
    export YII2_APACHE_STOPWAITSECS

    print_banner

    if is_root; then
        log INFO "Running as root (opt-in): initializing as root, Apache and PHP-FPM workers run as www-data"
    else
        log INFO "Running as $(current_user_label): the whole stack runs as this user"
    fi

    # Application paths (APP_BASE_DIR, APP_PUBLIC_DIR), runtime state for the running user, application directories
    app_resolve_paths
    runtime_prepare
    setup_directories

    # Apache ports, defines, SSL certificates and health endpoints
    local apache=false
    if [[ "${SERVICE_TYPE:-}" == "apache-fpm" ]] && command -v apache2 >/dev/null 2>&1; then
        apache=true
        apache_configure
    fi

    # Set final permissions
    if is_root && [[ -d "$APP_BASE_DIR" ]]; then
        log INFO "Setting final permissions..."
        fix_app_permissions
    fi

    # Wait for databases if configured
    wait_for_databases

    # Composer install
    composer_install

    # Run migrations
    yii_run_migrations

    # Startup hooks of derived images (/etc/entrypoint.d), with the command as arguments
    run_startup_hooks "$@"

    log SUCCESS "Container initialization complete!"
    log INFO "Starting services..."
    echo "" >&2

    # If no command specified, start supervisor
    if [[ $# -eq 0 ]]; then
        if [[ "$apache" == true ]]; then
            apache_check_ports
        fi
        # As root, --user root states the choice and silences the supervisord privilege warning
        if is_root; then
            exec supervisord -c /etc/supervisor/supervisord.conf --user root
        fi
        exec supervisord -c /etc/supervisor/supervisord.conf
    else
        exec "$@"
    fi
}

# Wait for databases (simplified)
wait_for_databases() {
    if [[ "${SKIP_DB_WAIT:-false}" == "true" ]]; then
        return 0
    fi

    # Auto-detect if we should wait based on environment
    local should_wait=false
    [[ "${WAIT_FOR_SERVICES:-false}" == "true" ]] && should_wait=true
    [[ "${YII_ENV:-}" == "test" ]] && should_wait=true

    if [[ "$should_wait" == "false" ]]; then
        return 0
    fi

    # Wait for configured databases
    local db_type
    for db_type in MYSQL PGSQL REDIS MONGODB MSSQL ORACLE; do
        local host_var="DB_${db_type}_HOST"
        local port_var="DB_${db_type}_PORT"

        if [[ -n "${!host_var:-}" ]]; then
            local default_port
            case $db_type in
            MYSQL) default_port=3306 ;;
            PGSQL) default_port=5432 ;;
            REDIS) default_port=6379 ;;
            MONGODB) default_port=27017 ;;
            MSSQL) default_port=1433 ;;
            ORACLE) default_port=1521 ;;
            esac

            if ! wait_for_service "${!host_var}" "${!port_var:-$default_port}" "$db_type"; then
                fail_or_continue FAIL_ON_SERVICE_TIMEOUT false "${db_type} is not reachable"
            fi
        fi
    done
}

# Execute main function
main "$@"
