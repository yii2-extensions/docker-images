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
# Symbolic links are followed: /etc/entrypoint.d may link to another
# directory, and a hook may link to its file. Each name is resolved once, and
# the resolved file is what is checked and run, so a link that changes later
# cannot redirect it.
#
# In root mode the hooks run as root, so they run only from a directory that
# root owns and no other user can modify, nor any directory above it (no other
# user can add, remove or relink a hook there), and only when the resolved file
# and every directory above it pass the same check; anything else stops the
# startup. This is the rule for openssl.conf in 30-apache.sh.
#==============================================================================

readonly STARTUP_HOOKS_DIR=/etc/entrypoint.d

# Usage: run_startup_hooks [command [argument...]]
run_startup_hooks() {
    local dir entry hook status
    local -a entries=()

    # The directory the name resolves to; nothing to do when there is none.
    if ! dir="$(realpath -e -- "$STARTUP_HOOKS_DIR" 2>/dev/null)" || [[ ! -d "$dir" ]]; then
        return 0
    fi

    mapfile -d '' -t entries < <(find "$dir" -mindepth 1 -maxdepth 1 -name '*.sh' -print0 | sort -z -V)
    if [[ ${#entries[@]} -eq 0 ]]; then
        return 0
    fi

    if is_root && ! path_trusted_by_root "$dir"; then
        log ERROR "Startup hooks in ${STARTUP_HOOKS_DIR} are not run as root: ${dir} and every directory above it must belong to root and must not be writable by group or others"
        log INFO "Remedy: add the hooks to the image's own ${STARTUP_HOOKS_DIR} with COPY --chmod=0755 in the derived image, or run the container without --user root"
        exit 1
    fi

    for entry in "${entries[@]}"; do
        if ! hook="$(realpath -e -- "$entry" 2>/dev/null)" || [[ ! -f "$hook" ]]; then
            log WARNING "Skipping startup hook ${entry}: not a regular file"
            continue
        fi

        if is_root && ! path_trusted_by_root "$hook"; then
            log ERROR "Startup hook ${entry} is not run as root: ${hook}, the file it resolves to, and every directory above it must belong to root and must not be writable by group or others"
            log INFO "Remedy: COPY --chmod=0755 the hook into the derived image (copied files belong to root), or run the container without --user root"
            exit 1
        fi

        if [[ "$hook" == "$entry" ]]; then
            log INFO "Running startup hook ${entry}"
        else
            log INFO "Running startup hook ${entry} (${hook})"
        fi
        status=0
        bash -- "$hook" "$@" >&2 || status=$?
        if [[ $status -ne 0 ]]; then
            log ERROR "Startup hook ${entry} failed with exit code ${status}; exiting"
            exit 1
        fi
    done
}
