#!/usr/bin/env bats
# shellcheck disable=SC2016 # PHP code in single quotes, its variables are not shell variables
# The cli flavor: the PHP command line for console commands, queue workers and CI.
# README.md "Flavors" and "Quick start" (console commands and a queue worker); docs/configuration.md "Startup sequence",
# "Composer" and "Stopping"; docs/examples.md "Composer and console commands".

load helpers

# Every test of this file checks the command contract of the cli flavor.
setup() {
    only_for_flavors cli
}

# Usage: start_command <command> [argument...]
# Starts the image in the background with the command, as the host user with the fixture mounted at /app, and waits
# until PHP runs it: the command creates /tmp/started. Sets APP.
start_command() {
    local deadline=$((SECONDS + 30))
    prepare_app
    new_container
    APP="$CONTAINER"
    docker run --detach --pull never --name "$APP" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        --user "$HOST_USER" --volume "${APP_DIR}:/app:Z" "$IMAGE" "$@" >/dev/null
    until docker exec "$APP" test -e /tmp/started 2>/dev/null; do
        if ((SECONDS >= deadline)); then
            printf 'The command did not start within 30 seconds.\n' >&2
            return 1
        fi
        sleep 0.1
    done
}

@test "runs the command given to docker run in /app and exits with its exit status" {
    run -3 run_app -- php -r 'echo getcwd(), "\n"; exit(3);'

    assert_contains "$output" "/app"
}

@test "keeps standard output for the command, its own startup messages go to standard error" {
    prepare_app
    new_container

    run -0 --separate-stderr docker run --rm --pull never --name "$CONTAINER" \
        --label "image-contract.run=${CONTRACT_RUN_ID}" --user "$HOST_USER" --volume "${APP_DIR}:/app:Z" "$IMAGE" \
        php -r 'echo "only this";'

    assert_equal "only this" "$output" "Standard output"
    assert_contains "$stderr" "Container initialization complete"
}

@test "runs ./yii commands of the application as the container user" {
    run -0 run_app -- ./yii queue/info

    assert_contains "$output" "fixture yii queue/info (uid $(id -u))"
}

@test "starts the interactive PHP shell by default, which ends at once without a terminal" {
    assert_equal '["php","-a"]' "$(docker image inspect --format '{{json .Config.Cmd}}' "$IMAGE")"

    run -0 run_app

    assert_contains "$output" "Interactive shell"
}

@test "runs the command as www-data by default, as any --user UID:GID, and as root with --user root" {
    # The entrypoint logs to standard error, which Docker may deliver after the command's standard output: the user id
    # is the one line made of digits, wherever it comes
    run -0 run_container -- id -u
    assert_equal 33 "$(grep -E -x '[0-9]+' <<<"$output")"

    run -0 run_container --user "${OTHER_UID}:${OTHER_UID}" -- id -u
    assert_equal "$OTHER_UID" "$(grep -E -x '[0-9]+' <<<"$output")"

    run -0 run_container --user root -- id -u
    assert_equal 0 "$(grep -E -x '[0-9]+' <<<"$output")"
}

@test "creates runtime/, public/assets/ and public/uploads/ owned by the --user in a project bind-mounted at /app" {
    run -0 run_app -- true

    assert_owner "$(id -u)" "${APP_DIR}/runtime"
    assert_owner "$(id -u)" "${APP_DIR}/public/assets"
    assert_owner "$(id -u)" "${APP_DIR}/public/uploads"
}

@test "runs no composer install at startup in any variant unless SKIP_COMPOSER_INSTALL is false" {
    run -0 run_app -- true
    assert_missing "${APP_DIR}/vendor"
    assert_contains "$output" "default for the cli image"

    run -0 run_app SKIP_COMPOSER_INSTALL=false -- true
    assert_file "${APP_DIR}/vendor/autoload.php"
}

@test "keeps every PHP function available to commands, whatever PHP_DISABLE_FUNCTIONS says" {
    run -0 run_app PHP_DISABLE_FUNCTIONS=exec,shell_exec -- \
        php -r 'echo function_exists("exec") ? "available" : "disabled", PHP_EOL;'

    # A line of its own, wherever the entrypoint's log on standard error comes
    assert_equal available "$(grep -x -e available -e disabled <<<"$output")"
}

@test "runs the command under tini, the container's main process, and declares SIGTERM as its stop signal" {
    start_command php -r 'touch("/tmp/started"); sleep(30);'

    assert_equal tini "$(docker exec "$APP" cat /proc/1/comm)"
    assert_equal SIGTERM "$(docker image inspect --format '{{.Config.StopSignal}}' "$IMAGE")"
    assert_equal "" "$(docker image inspect --format '{{if .Config.Healthcheck}}{{json .Config.Healthcheck}}{{end}}' "$IMAGE")"
}

@test "ends a long-running command on docker stop at once, passing SIGTERM on to it" {
    # A command without a signal handler, which PHP would ignore as the main process of the container
    start_command php -r 'touch("/tmp/started"); while (true) { usleep(100000); }'

    local started=$SECONDS
    docker stop "$APP" >/dev/null

    assert_less_than "$((SECONDS - started))" 5 "Seconds docker stop took"
    assert_equal 143 "$(docker inspect --format '{{.State.ExitCode}}' "$APP")" "Exit code (128 + SIGTERM)"
}

@test "lets a command that handles SIGTERM, such as a queue worker, finish its work and exit with its own status" {
    start_command php -r '
        pcntl_async_signals(true);
        pcntl_signal(SIGTERM, function () { echo "finishing the current job\n"; exit(0); });
        touch("/tmp/started");
        while (true) { usleep(100000); }'

    docker stop "$APP" >/dev/null

    assert_equal 0 "$(docker inspect --format '{{.State.ExitCode}}' "$APP")" "Exit code after docker stop"
    assert_contains "$(container_stdout)" "finishing the current job"
}
