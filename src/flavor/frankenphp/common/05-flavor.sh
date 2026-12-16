#!/bin/bash
#==============================================================================
# Flavor of the image: frankenphp, FrankenPHP serving HTTP on port 8080, in
# classic or worker mode
#
# Constants of the flavor, fixed in the image so that no container variable
# can change them. The shared library (01-globals.sh to 50-hooks.sh) reads
# them; 30-frankenphp.sh holds the steps of this flavor.
#==============================================================================
# shellcheck disable=SC2034 # constants read by the other files of the library

readonly YII2_FLAVOR=frankenphp

# Application directory and public directory when APP_BASE_DIR and APP_PUBLIC_DIR are unset or empty
readonly APP_DEFAULT_BASE_DIR=/app
readonly APP_DEFAULT_PUBLIC_DIR=public

# Runtime state under /run/yii2 (20-runtime.sh): the PHP sessions of server.ini; FrankenPHP keeps its state
# (XDG_CONFIG_HOME, XDG_DATA_HOME) and PHP its temporary files in /tmp
readonly YII2_RUN_SUBDIRS=(sessions)

# What the entrypoint logs about the running user, in root mode and otherwise
readonly YII2_ROOT_MODE_MESSAGE="initializing as root, FrankenPHP runs as www-data"
readonly YII2_USER_MODE_MESSAGE="FrankenPHP runs as this user"
