#!/bin/bash
#==============================================================================
# composer, npm and npx (links in /usr/local/sbin, first in PATH): a user that
# cannot write its home gets the private home /run/yii2/home/<uid>, which also
# holds its Composer home when it cannot write COMPOSER_HOME either
#==============================================================================

if [[ ! -w "${HOME:-}" ]]; then
    home="/run/yii2/home/$(id -u)"
    mkdir -m 1777 /run/yii2/home 2>/dev/null
    mkdir -m 0700 "$home" 2>/dev/null
    # Any user can create a directory in /run/yii2/home: only the caller's own is used
    if [[ -L "$home" || (-e "$home" && ! -O "$home") ]]; then
        echo "${0##*/}: ${home} belongs to another user" >&2
        exit 1
    fi
    # A read-only /run/yii2 leaves it missing: the tool then runs with the home it has
    if [[ -d "$home" ]]; then
        export HOME="$home"
    fi
fi

if [[ -w "${HOME:-}" && -e "${COMPOSER_HOME:-}" && ! -w "$COMPOSER_HOME" ]]; then
    export COMPOSER_HOME="${HOME}/.composer"
fi

exec "/usr/local/bin/${0##*/}" "$@"
