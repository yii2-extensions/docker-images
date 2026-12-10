#!/bin/bash
#==============================================================================
# Flavor of the image: fpm, PHP-FPM alone, FastCGI on port 9000 for a web
# server in another container
#
# Constants of the flavor, fixed in the image so that no container variable
# can change them. The shared library (01-globals.sh to 50-hooks.sh) reads
# them; 30-fpm.sh holds the steps of this flavor.
#==============================================================================
# shellcheck disable=SC2034 # constants read by the other files of the library

readonly YII2_FLAVOR=fpm

# Application directory and public directory when APP_BASE_DIR and APP_PUBLIC_DIR are unset or empty
readonly APP_DEFAULT_BASE_DIR=/app
readonly APP_DEFAULT_PUBLIC_DIR=public

# Runtime state under /run/yii2 (20-runtime.sh): the sessions and temporary files of the PHP-FPM workers
readonly YII2_RUN_SUBDIRS=(sessions tmp)

# What the entrypoint logs about the running user, in root mode and otherwise
readonly YII2_ROOT_MODE_MESSAGE="initializing as root, PHP-FPM workers run as www-data"
readonly YII2_USER_MODE_MESSAGE="the whole stack runs as this user"
