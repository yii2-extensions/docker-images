#!/usr/bin/env bats
# shellcheck disable=SC2016 # hook code in single quotes, expanded by the hook inside the container
# Startup hooks: the *.sh files of /etc/entrypoint.d that derived images add.
# docs/configuration.md "Startup hooks" and "Startup sequence"; docs/extensions.md "Startup steps of a derived image".
#
# Each hook of these tests appends a line to /tmp/hooks.log inside the container, and the command prints that file, so
# the output shows which hooks ran, in which order and as which user, before the command.

load helpers

# Usage: add_hook <file name> <bash code>
# Writes a startup hook into the hooks directory of the test (mounted at /etc/entrypoint.d), readable by every user.
add_hook() {
    local hooks="${BATS_TEST_TMPDIR}/hooks"
    mkdir -p "$hooks"
    printf '%s\n' "$2" >"${hooks}/$1"
    chmod a+rx "$hooks"
    chmod a+r "${hooks}/$1"
}

@test "runs the *.sh hooks of /etc/entrypoint.d in version order, as www-data or as the --user, before the command" {
    add_hook 10-third.sh 'echo "hook 10-third uid=$(id -u)" >>/tmp/hooks.log'
    add_hook 2-second.sh 'echo "hook 2-second uid=$(id -u)" >>/tmp/hooks.log'
    add_hook 1-first.sh 'echo "hook 1-first uid=$(id -u)" >>/tmp/hooks.log'
    add_hook notes.txt 'echo "hook notes.txt" >>/tmp/hooks.log'

    local user uid
    for user in "" "${OTHER_UID}:${OTHER_UID}"; do
        uid="${user%%:*}"
        run -0 run_container ${user:+--user "$user"} --volume "${BATS_TEST_TMPDIR}/hooks:/etc/entrypoint.d:ro,Z" \
            -- cat /tmp/hooks.log

        assert_equal "$(lines "hook 1-first uid=${uid:-33}" "hook 2-second uid=${uid:-33}" "hook 10-third uid=${uid:-33}")" \
            "$(grep '^hook ' <<<"$output")" "Hooks that ran as ${user:-www-data}"
    done
}

@test "passes the command of docker run to the hooks as arguments" {
    add_hook 10-arguments.sh 'echo "hook arguments: $*" >>/tmp/hooks.log'

    run -0 run_container --volume "${BATS_TEST_TMPDIR}/hooks:/etc/entrypoint.d:ro,Z" -- cat /tmp/hooks.log

    assert_contains "$output" "hook arguments: cat /tmp/hooks.log"
}

@test "stops the startup when a hook fails, and names the hook" {
    add_hook 10-fails.sh 'exit 3'

    run -1 run_container --volume "${BATS_TEST_TMPDIR}/hooks:/etc/entrypoint.d:ro,Z" -- echo command-ran

    assert_contains "$output" "Startup hook /etc/entrypoint.d/10-fails.sh failed with exit code 3"
    assert_not_contains "$output" "command-ran"
}

@test "runs the hooks of a derived image as root in root mode" {
    build_derived_image <<DOCKERFILE
FROM ${IMAGE}

COPY <<'HOOK' /etc/entrypoint.d/10-root.sh
echo "hook 10-root uid=\$(id -u)" >>/tmp/hooks.log
HOOK
DOCKERFILE

    IMAGE="$DERIVED_IMAGE" run -0 run_container --user root -- cat /tmp/hooks.log

    assert_contains "$output" "hook 10-root uid=0"
}

@test "follows a symlinked /etc/entrypoint.d and hooks that link to files of root, in each privilege mode" {
    build_derived_image <<DOCKERFILE
FROM ${IMAGE}

USER root
COPY <<'HOOK' /usr/local/share/app-hooks/10-file.sh
echo "hook 10-file uid=\$(id -u)" >>/tmp/hooks.log
HOOK
COPY <<'HOOK' /usr/local/share/app-hook-files/linked.sh
echo "hook 20-link uid=\$(id -u)" >>/tmp/hooks.log
HOOK
RUN ln -s /usr/local/share/app-hook-files/linked.sh /usr/local/share/app-hooks/20-link.sh \\
    && rmdir /etc/entrypoint.d && ln -s /usr/local/share/app-hooks /etc/entrypoint.d
USER www-data
DOCKERFILE

    # The image's own user www-data (no --user), any user id, and root
    local user uid
    for user in "" "${OTHER_UID}:${OTHER_UID}" root; do
        case "$user" in
            "") uid=33 ;;
            root) uid=0 ;;
            *) uid="${user%%:*}" ;;
        esac
        IMAGE="$DERIVED_IMAGE" run -0 run_container ${user:+--user "$user"} -- cat /tmp/hooks.log

        assert_equal "$(lines "hook 10-file uid=${uid}" "hook 20-link uid=${uid}")" "$(grep '^hook ' <<<"$output")" \
            "Hooks that ran as ${user:-www-data}"
    done
}

@test "refuses in root mode the hooks of a directory that root does not own, links to files of root included" {
    add_hook 10-host.sh 'echo "hook 10-host uid=$(id -u)" >>/tmp/hooks.log'
    local links="${BATS_TEST_TMPDIR}/links"
    mkdir -p "$links"
    chmod a+rx "$links"
    ln -s /usr/local/lib/yii2-docker/common/01-globals.sh "${links}/10-link.sh"

    local hooks
    for hooks in "${BATS_TEST_TMPDIR}/hooks" "$links"; do
        run -1 run_container --user root --volume "${hooks}:/etc/entrypoint.d:ro,Z" -- echo command-ran

        assert_contains "$output" "Startup hooks in /etc/entrypoint.d are not run as root"
        assert_contains "$output" "Remedy:"
        assert_not_contains "$output" "Running startup hook"
        assert_not_contains "$output" "command-ran"
    done
}

@test "runs a hook that links to a file another user can change, except in root mode" {
    build_derived_image <<DOCKERFILE
FROM ${IMAGE}

USER root
COPY --chown=www-data:www-data <<'HOOK' /var/www/hook-files/linked.sh
echo "hook 10-link uid=\$(id -u)" >>/tmp/hooks.log
HOOK
RUN ln -s /var/www/hook-files/linked.sh /etc/entrypoint.d/10-link.sh
USER www-data
DOCKERFILE

    IMAGE="$DERIVED_IMAGE" run -0 run_container -- cat /tmp/hooks.log
    assert_contains "$output" "hook 10-link uid=33"

    IMAGE="$DERIVED_IMAGE" run -1 run_container --user root -- cat /tmp/hooks.log
    assert_contains "$output" "Startup hook /etc/entrypoint.d/10-link.sh is not run as root: /var/www/hook-files/linked.sh"
    assert_contains "$output" "Remedy:"
    assert_not_contains "$output" "hook 10-link uid=0"
}

@test "ships /etc/entrypoint.d empty and owned by root" {
    run -0 run_in_image find /etc/entrypoint.d -mindepth 1
    assert_equal "" "$output" "Files in /etc/entrypoint.d"

    run -0 run_in_image stat -c '%U %a' /etc/entrypoint.d
    assert_equal "root 755" "$output"
}
