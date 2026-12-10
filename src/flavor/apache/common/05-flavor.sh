#!/bin/bash
#==============================================================================
# Flavor of the image: apache, Apache with HTTP/2 in front of PHP-FPM, both
# under supervisord
#
# Constants of the flavor, fixed in the image so that no container variable
# can change them. The shared library (01-globals.sh to 50-hooks.sh) reads
# them; 30-apache.sh holds the steps of this flavor.
#==============================================================================
# shellcheck disable=SC2034 # constants read by the other files of the library

readonly YII2_FLAVOR=apache

# Application directory and public directory when APP_BASE_DIR and APP_PUBLIC_DIR are unset or empty: the paths of the
# releases before those variables existed
readonly APP_DEFAULT_BASE_DIR=/var/www/app
readonly APP_DEFAULT_PUBLIC_DIR=web

# Runtime state under /run/yii2 (20-runtime.sh): Apache, the PHP-FPM socket, supervisord and the generated certificates,
# then the sessions and temporary files of the PHP-FPM workers
readonly YII2_RUN_SUBDIRS=(apache php supervisor ssl sessions tmp)

# What the entrypoint logs about the running user, in root mode and otherwise
readonly YII2_ROOT_MODE_MESSAGE="initializing as root, Apache and PHP-FPM workers run as www-data"
readonly YII2_USER_MODE_MESSAGE="the whole stack runs as this user"
