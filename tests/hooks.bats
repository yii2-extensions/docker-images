#!/usr/bin/env bats
# shellcheck disable=SC2016 # hook code in single quotes, expanded by the hook inside the container
# Startup hooks: the *.sh files of /etc/entrypoint.d that derived images add.
# README.md "Extending the image" (startup hooks); docs/configuration.md "Startup hooks" and "Startup sequence".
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

@test "refuses to run as root a hook that does not belong to root, and names the remedy" {
    add_hook 10-host.sh 'echo "hook 10-host uid=$(id -u)" >>/tmp/hooks.log'

    run -1 run_container --user root --volume "${BATS_TEST_TMPDIR}/hooks:/etc/entrypoint.d:ro,Z" -- cat /tmp/hooks.log

    assert_contains "$output" "Startup hook /etc/entrypoint.d/10-host.sh is not run as root"
    assert_contains "$output" "Remedy:"
    assert_not_contains "$output" "hook 10-host"
}

@test "ships /etc/entrypoint.d empty and owned by root" {
    run -0 run_in_image find /etc/entrypoint.d -mindepth 1
    assert_equal "" "$output" "Files in /etc/entrypoint.d"

    run -0 run_in_image stat -c '%U %a' /etc/entrypoint.d
    assert_equal "root 755" "$output"
}
