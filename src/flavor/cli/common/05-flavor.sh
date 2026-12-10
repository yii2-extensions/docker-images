#!/bin/bash
#==============================================================================
# Flavor of the image: cli, the PHP command line for console commands, queue
# workers and CI
#
# Constants of the flavor, fixed in the image so that no container variable
# can change them. The shared library (01-globals.sh to 50-hooks.sh) reads
# them; 30-cli.sh holds the steps of this flavor.
#==============================================================================
# shellcheck disable=SC2034 # constants read by the other files of the library

readonly YII2_FLAVOR=cli

# Application directory and public directory when APP_BASE_DIR and APP_PUBLIC_DIR are unset or empty
readonly APP_DEFAULT_BASE_DIR=/app
readonly APP_DEFAULT_PUBLIC_DIR=public

# Runtime state under /run/yii2 (20-runtime.sh): none, the PHP command line keeps its state in /tmp
readonly YII2_RUN_SUBDIRS=()

# What the entrypoint logs about the running user, in root mode and otherwise
readonly YII2_ROOT_MODE_MESSAGE="initializing and running the command as root"
readonly YII2_USER_MODE_MESSAGE="the command runs as this user"
