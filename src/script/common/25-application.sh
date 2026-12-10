#!/bin/bash
#==============================================================================
# Application directory (APP_BASE_DIR) and its public directory (APP_PUBLIC_DIR)
#
# APP_BASE_DIR is where the application lives: the startup steps create its
# writable directories, run Composer and the migrations there. APP_PUBLIC_DIR
# is the public directory relative to it: the document root of the apache
# flavor (see 30-apache.sh for APACHE_DOCUMENT_ROOT), the directory a web
# server in front of the fpm flavor serves. The defaults come from the flavor
# (05-flavor.sh): /var/www/app and web for apache, the paths of the earlier
# releases, /app and public for the other flavors.
#==============================================================================

readonly APP_PATH_CHARACTERS_RULE="must contain only letters, digits, dots, underscores, hyphens and slashes"

# Validates APP_BASE_DIR and APP_PUBLIC_DIR and exports them without trailing slashes. An unset or empty variable takes
# its default, so a variable removed from the container environment (-e VAR with VAR unset on the host) changes nothing.
app_resolve_paths() {
    local base="${APP_BASE_DIR:-$APP_DEFAULT_BASE_DIR}"
    local public="${APP_PUBLIC_DIR:-$APP_DEFAULT_PUBLIC_DIR}"

    while [[ "$base" == */ && "$base" != / ]]; do
        base="${base%/}"
    done
    while [[ "$public" == */ ]]; do
        public="${public%/}"
    done

    if [[ "$base" != /* || "$base" == / || "${base}/" == *//* || "${base}/" == */./* || "${base}/" == */../* ]]; then
        app_path_error APP_BASE_DIR "$base" "must be an absolute path other than /, without '.' or '..' segments" \
            "set APP_BASE_DIR to the absolute directory the application is mounted at, for example APP_BASE_DIR=/app"
    fi
    if ! app_path_has_safe_characters "$base"; then
        app_path_error APP_BASE_DIR "$base" "$APP_PATH_CHARACTERS_RULE" \
            "mount the application at a path made of those characters, for example /app, and set APP_BASE_DIR to it"
    fi

    # The apache flavor can also serve a directory outside the application
    local inside="set APP_PUBLIC_DIR to the public directory inside the application, for example APP_PUBLIC_DIR=public"
    if [[ "$YII2_FLAVOR" == apache ]]; then
        inside+="; serve a directory outside the application with APACHE_DOCUMENT_ROOT instead"
    fi
    if [[ "$public" == /* ]]; then
        app_path_error APP_PUBLIC_DIR "$public" "must be a path relative to APP_BASE_DIR" "$inside"
    fi
    if [[ -z "$public" || "/${public}/" == *//* || "/${public}/" == */./* || "/${public}/" == */../* ]]; then
        app_path_error APP_PUBLIC_DIR "$public" "must name a directory below APP_BASE_DIR, without '.' or '..' segments" \
            "$inside"
    fi
    if ! app_path_has_safe_characters "$public"; then
        app_path_error APP_PUBLIC_DIR "$public" "$APP_PATH_CHARACTERS_RULE" \
            "rename the public directory with those characters and set APP_PUBLIC_DIR to it"
    fi

    export APP_BASE_DIR="$base" APP_PUBLIC_DIR="$public"
    log DEBUG "Application directory ${APP_BASE_DIR}, public directory ${APP_PUBLIC_DIR}"
}

# Prints the public directory of the application: APP_PUBLIC_DIR under APP_BASE_DIR.
app_public_path() {
    printf '%s/%s' "$APP_BASE_DIR" "$APP_PUBLIC_DIR"
}

# Succeeds when the path uses only letters, digits, dots, underscores, hyphens and slashes. The values reach Apache
# directives (<Directory> treats * ? [ ] as wildcards, DocumentRoot is not quoted, ${...} is a variable), supervisord
# commands (split like a shell, % starts an expansion) and shell scripts, so anything else is refused, not escaped.
app_path_has_safe_characters() {
    [[ "$1" =~ ^[A-Za-z0-9._/-]+$ ]]
}

# Usage: app_path_error <variable> <value> <rule> <remedy>
app_path_error() {
    log ERROR "$1 $3 (got '$2')"
    log INFO "Remedy: $4"
    exit 1
}
