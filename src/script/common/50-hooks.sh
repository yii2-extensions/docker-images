#!/bin/bash
#==============================================================================
# Startup hooks of derived images
#
# Every *.sh file in /etc/entrypoint.d runs after the image's own startup
# steps and before the services or the command start, in version order of the
# names (sort -V: 9-a.sh before 10-b.sh), also for a one-off command, like
# those steps. A hook is executed, not sourced: a separate bash process with
# the exported environment and the command as arguments (none when the stack
# starts), running as the container user, with its standard output sent to
# standard error so a one-off command's output stays its own. It cannot change
# the entrypoint or the environment of the services. A hook that exits with a
# non-zero status stops the startup.
#
# In root mode the hooks run as root, so only a hook that root owns and no
# other user can modify, nor any directory above it, is run; anything else
# stops the startup (the same rule as for openssl.conf in 30-apache.sh).
#==============================================================================

readonly STARTUP_HOOKS_DIR=/etc/entrypoint.d

# Usage: run_startup_hooks [command [argument...]]
run_startup_hooks() {
    local hook status
    local -a hooks=()

    if [[ ! -d "$STARTUP_HOOKS_DIR" ]]; then
        return 0
    fi

    mapfile -d '' -t hooks < <(find "$STARTUP_HOOKS_DIR" -mindepth 1 -maxdepth 1 -name '*.sh' -print0 | sort -z -V)
    for hook in "${hooks[@]}"; do
        if [[ ! -f "$hook" ]]; then
            log WARNING "Skipping startup hook ${hook}: not a regular file"
            continue
        fi

        if is_root && ! path_trusted_by_root "$hook"; then
            log ERROR "Startup hook ${hook} is not run as root: the file and every directory above it must belong to root and must not be writable by group or others"
            log INFO "Remedy: COPY --chmod=0755 the hook into the derived image (copied files belong to root), or run the container without --user root"
            exit 1
        fi

        log INFO "Running startup hook ${hook}"
        status=0
        bash -- "$hook" "$@" >&2 || status=$?
        if [[ $status -ne 0 ]]; then
            log ERROR "Startup hook ${hook} failed with exit code ${status}; exiting"
            exit 1
        fi
    done
}
