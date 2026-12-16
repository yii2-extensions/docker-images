#!/bin/bash
set -euo pipefail

#==============================================================================
# Docker Entrypoint - shared by every flavor
#
# The library (common/*.sh) holds the shared startup steps and, in
# 05-flavor.sh and 30-<flavor>.sh, the constants and entry points of the
# image's flavor: flavor_environment, flavor_configure, flavor_start (the
# image's own process when no command is given) and flavor_exec (a command).
#==============================================================================

# Steps a flavor may leave out; its 30-<flavor>.sh, loaded below, defines the ones it has
flavor_environment() { :; }
flavor_configure() { :; }

# Load common functionalities
for script in /usr/local/lib/yii2-docker/common/*.sh; do
    source "$script"
done

# Main execution
main() {
    flavor_environment

    print_banner

    if is_root; then
        log INFO "Running as root (opt-in): ${YII2_ROOT_MODE_MESSAGE}"
    else
        log INFO "Running as $(current_user_label): ${YII2_USER_MODE_MESSAGE}"
    fi

    # Application paths (APP_BASE_DIR, APP_PUBLIC_DIR), runtime state for the running user, application directories
    app_resolve_paths
    runtime_prepare
    php_error_reporting_resolve
    setup_directories

    # Configuration of the flavor: Apache ports, defines, SSL certificates and health endpoints, or PHP-FPM settings
    flavor_configure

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

    # Without a command, start the flavor's own process (supervisord, PHP-FPM)
    if [[ $# -eq 0 ]]; then
        flavor_start
    else
        flavor_exec "$@"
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
