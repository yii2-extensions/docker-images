#!/bin/bash
#==============================================================================
# Flavor of the image: rapira, Rapira serving HTTP on port 8080, in classic,
# worker or dispatcher mode
#
# Constants of the flavor, fixed in the image so that no container variable
# can change them. The shared library (01-globals.sh to 50-hooks.sh) reads
# them; 30-rapira.sh holds the steps of this flavor.
#==============================================================================
# shellcheck disable=SC2034 # constants read by the other files of the library

readonly YII2_FLAVOR=rapira

# Application directory and public directory when APP_BASE_DIR and APP_PUBLIC_DIR are unset or empty
readonly APP_DEFAULT_BASE_DIR=/app
readonly APP_DEFAULT_PUBLIC_DIR=public

# Runtime state under /run/yii2 (20-runtime.sh): the PHP sessions of server.ini and the configuration file the
# entrypoint writes; PHP and the uploads of the dispatcher mode keep their temporary files in /tmp
readonly YII2_RUN_SUBDIRS=(sessions rapira)

# What the entrypoint logs about the running user, in root mode and otherwise
readonly YII2_ROOT_MODE_MESSAGE="initializing as root, Rapira runs as www-data"
readonly YII2_USER_MODE_MESSAGE="Rapira runs as this user"
