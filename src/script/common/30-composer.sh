#!/bin/bash
#==============================================================================
# Handle composer dependencies
#==============================================================================

composer_install() {
    # Explicit value wins; otherwise skip by default in prod builds (dependencies belong in the application image) and in
    # the cli flavor, whose command is the user's own and may be Composer itself
    local skip="${SKIP_COMPOSER_INSTALL:-}"
    local default_for="${BUILD_TYPE:-unknown} build"
    if [[ -z "$skip" ]]; then
        if [[ "$YII2_FLAVOR" == cli ]]; then
            skip=true
            default_for="the cli image"
        elif [[ "${BUILD_TYPE:-}" == "prod" ]]; then
            skip=true
        else
            skip=false
        fi
    fi

    if [[ "$skip" == "true" ]]; then
        log INFO "Skipping Composer install (SKIP_COMPOSER_INSTALL=${SKIP_COMPOSER_INSTALL:-unset, default for ${default_for}})"
        return 0
    fi

    local app="$APP_BASE_DIR"

    # Check for composer.json
    if [[ ! -f "${app}/composer.json" ]]; then
        log DEBUG "No composer.json found, skipping Composer"
        return 0
    fi

    # Skip if vendor exists and not forced
    if [[ -d "${app}/vendor" ]] && [[ "${FORCE_COMPOSER_INSTALL:-false}" != "true" ]]; then
        log INFO "Vendor directory exists, skipping Composer install"
        return 0
    fi

    log INFO "Installing Composer dependencies..."

    # Root: give www-data write access (opt-out; enabled by default). -P never follows links inside the application.
    # Other users cannot change ownership; they need write access to the application directory already.
    local home=/var/www
    if is_root; then
        if [[ "${FIX_PERMS:-true}" == "true" ]] && path_is_canonical "$app"; then
            chown -R -P www-data:www-data "$app"
            chmod -R g+rwX "$app"
        fi
    else
        if [[ ! -w "$app" ]] || [[ -d "${app}/vendor" && ! -w "${app}/vendor" ]]; then
            log ERROR "Composer cannot write to ${app} as $(current_user_label)"
            app_directory_remedy
            fail_or_continue FAIL_ON_COMPOSER_ERROR false "Composer install skipped"
            return 0
        fi
        # An arbitrary UID cannot write the image's Composer home; use a private one in the temporary directory
        if [[ ! -w /var/www/.composer || ! -w /var/www/.npm ]]; then
            home="${TMPDIR:-/tmp}/yii2-home-$(id -u)"
            mkdir -p "${home}/.composer/cache" "${home}/.npm"
            log DEBUG "Using Composer home ${home}/.composer"
        fi
    fi

    local -a flags=(--ansi --no-interaction --no-progress --optimize-autoloader --prefer-dist)
    if [[ "${YII_ENV:-}" == "prod" || "${BUILD_TYPE:-}" == "prod" ]]; then
        # Production: exclude dev dependencies
        log DEBUG "Using production flags for Composer"
        flags+=(--no-dev)
    else
        log DEBUG "Using development flags for Composer"
    fi

    local result=0
    (
        cd "$app" || exit 1
        run_as_app_user env \
            HOME="$home" \
            COMPOSER_HOME="${home}/.composer" \
            COMPOSER_CACHE_DIR="${home}/.composer/cache" \
            npm_config_cache="${home}/.npm" \
            composer install "${flags[@]}"
    ) || result=$?

    if [[ $result -ne 0 ]]; then
        fail_or_continue FAIL_ON_COMPOSER_ERROR false "Composer install failed with exit code ${result}"
        return 0
    fi

    log SUCCESS "Composer dependencies installed successfully"

    # Make yii executable if it exists
    if [[ -f "${app}/yii" && ! -L "${app}/yii" ]]; then
        chmod +x "${app}/yii" 2>/dev/null || true
        log DEBUG "Made yii executable"
    fi
}
