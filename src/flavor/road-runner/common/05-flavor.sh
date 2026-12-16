#!/bin/bash
#==============================================================================
# Flavor of the image: road-runner, RoadRunner serving HTTP on port 8080
# through PHP worker processes
#
# Constants of the flavor, fixed in the image so that no container variable
# can change them. The shared library (01-globals.sh to 50-hooks.sh) reads
# them; 30-road-runner.sh holds the steps of this flavor.
#==============================================================================
# shellcheck disable=SC2034 # constants read by the other files of the library

readonly YII2_FLAVOR=road-runner

# Application directory and public directory when APP_BASE_DIR and APP_PUBLIC_DIR are unset or empty
readonly APP_DEFAULT_BASE_DIR=/app
readonly APP_DEFAULT_PUBLIC_DIR=public

# Runtime state under /run/yii2 (20-runtime.sh): the PHP sessions of server.ini; RoadRunner talks to its workers
# through pipes and the PHP workers keep their other state in /tmp
readonly YII2_RUN_SUBDIRS=(sessions)

# What the entrypoint logs about the running user, in root mode and otherwise
readonly YII2_ROOT_MODE_MESSAGE="initializing as root, RoadRunner and its PHP workers run as www-data"
readonly YII2_USER_MODE_MESSAGE="RoadRunner and its PHP workers run as this user"
