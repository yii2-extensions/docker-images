#!/bin/bash
#==============================================================================
# Steps of the cli flavor (05-flavor.sh): the command runs under tini
#
# The command, `php -a` by default (the image's CMD), runs as a child of tini,
# which becomes the container's main process: it passes SIGTERM, the image's
# stop signal, and every other signal on to the command, reaps the processes
# the command leaves behind, and exits with the command's status (128 plus the
# signal number when a signal ended it). A PHP command run directly as the
# main process would ignore SIGTERM unless it installs a handler, and docker
# stop would kill it after its grace period.
#==============================================================================

#------------------------------------------------------------------------------
# Entry points of the flavor, called by the entrypoint in this order
#------------------------------------------------------------------------------

# Prepares the environment before anything is logged: nothing for the command line.
flavor_environment() {
    :
}

# Configures the flavor after the application directories exist: nothing for the command line.
flavor_configure() {
    :
}

# Without a command, which only an empty CMD gives, starts the interactive PHP shell like the image's CMD.
flavor_start() {
    flavor_exec php -a
}

# Runs the command under tini; -s keeps it the reaper of orphans when the container runs another init (docker --init).
flavor_exec() {
    exec tini -s -- "$@"
}
