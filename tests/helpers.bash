# shellcheck shell=bash
#==============================================================================
# Shared mechanics of the image contract tests
#
# Every test file loads this file (`load helpers`). It starts containers from the image under test, waits until they
# are ready, sends requests and compares results, so that the tests themselves read as statements.
#
# Set by tests/run.sh:
#   IMAGE               image under test: a local tag, or a reference by digest (name@sha256:...)
#   IMAGE_FLAVOR        apache, fpm, cli, road-runner, frankenphp or rapira
#   IMAGE_VARIANT       prod or dev
#   IMAGE_PHP_VERSION   PHP version the image is built for, such as 8.5
#   CONTRACT_RUN_ID     unique id of the run, part of the name of every container and image the tests create
#   CONTRACT_BUILDER    Buildx builder with the docker driver, used to build derived images
#   CONTRACT_WEB_IMAGE  nginx image put in front of an fpm image, as the web server that talks FastCGI to it
#   CONTRACT_WEB_CONFIG path in that image of the server block it loads, tests/fpm/nginx.conf
#
# Arguments of the start and run helpers: NAME=value with an upper-case NAME is an environment variable of the
# container; anything else is passed to `docker run` as it is (for example `--user root`). Every container they start
# also gets COMPOSER_DISABLE_NETWORK=1: the fixture has no dependencies, so Composer never needs the network.
#
# An fpm image answers FastCGI only, so the start helpers put a web tier in front of it: an nginx container with
# tests/fpm/nginx.conf on a network of the test, serving the mounted application's public directory and passing the
# entry script to PHP-FPM. HTTP_URL then points to nginx; HTTPS_URL stays empty. A road-runner image serves HTTP on its
# port 8080 only, so HTTPS_URL stays empty too; its tests (road-runner.bats) give the application a RoadRunner worker.
# A frankenphp or rapira image serves HTTP on its port 8080 only as well, the fixture as it is in its classic mode.
#
# Containers are named image-contract-<run id>-<test number>-<n> and removed after each test, together with the
# networks and derived images the test created (see teardown). Nothing else on the Docker host is touched.
#==============================================================================

bats_require_minimum_version 1.5.0

# The application every test serves: tests/fixture, copied to APP_DIR once per test and mounted at APP_TARGET, the
# image's default application directory. A test that moves the application sets APP_TARGET for its start or run call
# (`APP_TARGET=/app start_app APP_BASE_DIR=/app`). The copy's public directory is APP_PUBLIC, the image's default
# APP_PUBLIC_DIR: the fixture's web/ for apache, renamed to public/ for the other flavors.
FIXTURE_DIR="${BATS_TEST_DIRNAME}/fixture"
APP_DIR="${BATS_TEST_TMPDIR-}/app"
if [[ "${IMAGE_FLAVOR-}" == apache ]]; then
    APP_TARGET=/var/www/app
    APP_PUBLIC=web
else
    APP_TARGET=/app
    APP_PUBLIC=public
fi

# The host user. A project mounted from the host belongs to it, as in the README quick start.
HOST_USER="$(id -u):$(id -g)"

# A user id that has no account in the image and is not the host user, so a file only the host user may read or write
# stays closed to it.
OTHER_UID=4242
if [[ "$(id -u)" == "$OTHER_UID" ]]; then
    OTHER_UID=4243
fi

# The image build_derived_image builds, one per test.
DERIVED_IMAGE="image-contract-${CONTRACT_RUN_ID-}-${BATS_SUITE_TEST_NUMBER-}-derived"

#------------------------------------------------------------------------------
# Containers
#------------------------------------------------------------------------------

# Usage: prepare_app
# Copies the fixture to APP_DIR, once per test, so a test can change the application before the container starts. Its
# public directory is APP_PUBLIC.
prepare_app() {
    if [[ ! -d "$APP_DIR" ]]; then
        cp -R "$FIXTURE_DIR" "$APP_DIR"
        if [[ "$APP_PUBLIC" != web ]]; then
            mv "${APP_DIR}/web" "${APP_DIR}/${APP_PUBLIC}"
        fi
        # readable by every user whatever the umask of the caller: a test may run the image as another user id.
        chmod -R a+rX "$APP_DIR"
    fi
}

# Usage: share_app
# Copies the fixture like prepare_app and makes the copy writable by every user, so the image can prepare it as its own
# user www-data, which is not the host user. What the container creates there belongs to www-data; teardown makes it
# removable by the host user again.
share_app() {
    prepare_app
    chmod -R a+rwX "$APP_DIR"
    touch "${BATS_TEST_TMPDIR}/shared-app"
}

# Usage: start_app [NAME=value | docker run option]...
# Starts the image the way the README quick start does: as the host user, with the fixture mounted at APP_TARGET from
# APP_DIR, and HTTP and HTTPS published on loopback (for an fpm image, its web tier serves the same mount). Waits until
# it is ready; sets APP, HTTP_URL and HTTPS_URL.
# Do not pass `--user root` here: use start_container, which mounts nothing, so no host file changes its owner.
start_app() {
    # An fpm image shares the mount with its web tier, so on SELinux hosts it needs the shared label
    local label=Z
    prepare_app
    if [[ "$IMAGE_FLAVOR" == fpm ]]; then
        label=z
    fi
    WEB_APP_MOUNT="${APP_DIR}:${APP_TARGET}" start_container --user "$HOST_USER" \
        --volume "${APP_DIR}:${APP_TARGET}:${label}" "$@"
}

# Usage: start_container [NAME=value | docker run option]...
# Starts the image as it is, with its own user and nothing mounted, and HTTP and HTTPS published on loopback. Waits
# until the container is ready and sets APP (its name), HTTP_URL and HTTPS_URL. The published container ports follow
# APACHE_HTTP_PORT and APACHE_HTTPS_PORT when they are among the arguments; a road-runner image publishes HTTP only,
# port 8080 or the port of ROADRUNNER_HTTP_ADDRESS, and so does a frankenphp or rapira image, port 8080 or
# FRANKENPHP_HTTP_PORT or RAPIRA_HTTP_PORT.
# An fpm image gets its web tier (start_web_tier) unless
# START_WEB_TIER=false; WEB_APP_MOUNT, set by start_app as host directory:container directory, is the application it
# serves.
start_container() {
    docker_options "$@"
    new_container
    APP="$CONTAINER"
    if [[ "$IMAGE_FLAVOR" == fpm ]]; then
        new_network
        docker run --detach --pull never --name "$APP" --label "image-contract.run=${CONTRACT_RUN_ID}" \
            --env COMPOSER_DISABLE_NETWORK=1 --network "$NETWORK" "${DOCKER_OPTIONS[@]}" "$IMAGE" >/dev/null
        wait_until_ready
        if [[ "${START_WEB_TIER:-true}" != false ]]; then
            start_web_tier
        fi
        return
    fi
    if [[ "$IMAGE_FLAVOR" =~ ^(road-runner|frankenphp|rapira)$ ]]; then
        docker run --detach --pull never --name "$APP" --label "image-contract.run=${CONTRACT_RUN_ID}" \
            --env COMPOSER_DISABLE_NETWORK=1 --publish "127.0.0.1::${CONTAINER_HTTP_PORT}" \
            "${DOCKER_OPTIONS[@]}" "$IMAGE" >/dev/null
        wait_until_ready
        HTTP_URL="http://$(docker port "$APP" "${CONTAINER_HTTP_PORT}/tcp" | head -n 1)"
        HTTPS_URL=""
        return
    fi
    docker run --detach --pull never --name "$APP" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        --env COMPOSER_DISABLE_NETWORK=1 \
        --publish "127.0.0.1::${CONTAINER_HTTP_PORT}" --publish "127.0.0.1::${CONTAINER_HTTPS_PORT}" \
        "${DOCKER_OPTIONS[@]}" "$IMAGE" >/dev/null
    wait_until_ready
    HTTP_URL="http://$(docker port "$APP" "${CONTAINER_HTTP_PORT}/tcp" | head -n 1)"
    HTTPS_URL="https://$(docker port "$APP" "${CONTAINER_HTTPS_PORT}/tcp" | head -n 1)"
}

# Starts the web tier of the fpm container APP on its network: nginx with tests/fpm/nginx.conf, the public directory of
# the application (CONTAINER_PUBLIC_DIR under the container directory of WEB_APP_MOUNT, mounted read-only at the same
# path) as its document root, and FastCGI to APP on port 9000. Publishes its port 8080 on loopback, waits until it
# answers and sets WEB (its name), HTTP_URL, and HTTPS_URL to nothing.
start_web_tier() {
    local source="${WEB_APP_MOUNT-}" target="${WEB_APP_MOUNT-}" deadline=$((SECONDS + 30))
    local -a mount=()
    source="${source%%:*}"
    target="${target#*:}"
    if [[ -z "${WEB_APP_MOUNT-}" ]]; then
        target="$APP_TARGET"
    else
        mount=(--volume "${source}:${target}:ro,z")
    fi
    sed -e "s|@DOCUMENT_ROOT@|${target}/${CONTAINER_PUBLIC_DIR}|" -e "s|@FASTCGI@|${APP}:9000|" \
        "${BATS_TEST_DIRNAME}/fpm/nginx.conf" >"${BATS_TEST_TMPDIR}/nginx-${APP}.conf"
    chmod a+r "${BATS_TEST_TMPDIR}/nginx-${APP}.conf"
    new_container
    WEB="$CONTAINER"
    docker run --detach --pull never --name "$WEB" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        --network "$NETWORK" --publish 127.0.0.1::8080 "${mount[@]}" \
        --volume "${BATS_TEST_TMPDIR}/nginx-${APP}.conf:${CONTRACT_WEB_CONFIG}:ro,z" \
        "$CONTRACT_WEB_IMAGE" >/dev/null
    HTTP_URL="http://$(docker port "$WEB" 8080/tcp | head -n 1)"
    HTTPS_URL=""
    until [[ "$(http_status /)" != 000 ]]; do
        if ((SECONDS >= deadline)); then
            printf 'The web tier %s did not answer within 30 seconds.\n' "$WEB" >&2
            return 1
        fi
        sleep 0.1
    done
}

# Usage: run_app [NAME=value | docker run option]... [-- command [argument...]]
# Runs the image in the foreground like `docker run IMAGE command`, as the host user with the fixture mounted at
# APP_TARGET from APP_DIR, so the entrypoint prepares the application first. Prints the output (standard output and
# standard error) and returns the exit status of the container. Without a command the image starts its stack, which
# suits a startup that must fail; it is stopped after 120 seconds otherwise. Use it with `run`.
run_app() {
    prepare_app
    run_container --user "$HOST_USER" --volume "${APP_DIR}:${APP_TARGET}:Z" "$@"
}

# Usage: run_container [NAME=value | docker run option]... [-- command [argument...]]
# Same as run_app for the image as it is, with its own user and nothing mounted.
run_container() {
    local -a arguments=() command=()
    while (($# > 0)); do
        if [[ "$1" == -- ]]; then
            shift
            command=("$@")
            break
        fi
        arguments+=("$1")
        shift
    done
    docker_options "${arguments[@]}"
    new_container
    timeout 120 docker run --pull never --name "$CONTAINER" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        --env COMPOSER_DISABLE_NETWORK=1 "${DOCKER_OPTIONS[@]}" "$IMAGE" "${command[@]}" 2>&1
}

# Usage: run_in_image command [argument...]
# Runs one command in a new container of the image as the image user, without the entrypoint. Prints its output and
# returns its exit status; Docker returns 127 when the command does not exist in the image.
run_in_image() {
    new_container
    docker run --pull never --name "$CONTAINER" --label "image-contract.run=${CONTRACT_RUN_ID}" \
        --entrypoint "$1" "$IMAGE" "${@:2}" 2>&1
}

# Usage: build_derived_image <Dockerfile on standard input>
# Builds DERIVED_IMAGE from the Dockerfile on standard input, without a build context. The builder uses the docker
# driver, so FROM finds the image under test in the local image store and never pulls it from a registry.
build_derived_image() {
    printf '%s\n' "$DERIVED_IMAGE" >>"${BATS_TEST_TMPDIR}/images"
    docker buildx build --builder "$CONTRACT_BUILDER" --load --provenance=false --progress=plain \
        --label "image-contract.run=${CONTRACT_RUN_ID}" --tag "$DERIVED_IMAGE" - 2>&1
}

# Usage: run_in_derived_image command [argument...]
# Same as run_in_image for the image that build_derived_image built.
run_in_derived_image() {
    IMAGE="$DERIVED_IMAGE" run_in_image "$@"
}

# Usage: make_certificate <directory> <host name>
# Writes a self-signed certificate for the host name (cert.pem) and its key (key.pem) into the directory, owned by
# the host user. The image's own openssl does the work, so the host needs none.
make_certificate() {
    mkdir -p "$1"
    new_container
    docker run --rm --pull never --name "$CONTAINER" --user "$HOST_USER" --volume "$1:/certificate:Z" \
        --entrypoint openssl "$IMAGE" req -x509 -newkey rsa:2048 -nodes -days 1 -subj "/CN=$2" \
        -addext "subjectAltName=DNS:$2" -keyout /certificate/key.pem -out /certificate/cert.pem 2>&1
    # the directory and the certificate are readable by every user whatever the umask; the key stays as openssl wrote it.
    chmod a+rx "$1"
    chmod a+r "$1/cert.pem"
}

# Waits until the healthcheck command of the image passes inside APP, up to 60 seconds. Fails when the container stops
# or is not ready in time; teardown then prints its log.
wait_until_ready() {
    local deadline=$((SECONDS + 60))
    while ((SECONDS < deadline)); do
        if docker exec "$APP" healthcheck >/dev/null 2>&1; then
            return 0
        fi
        if [[ "$(docker inspect --format '{{.State.Running}}' "$APP")" != true ]]; then
            printf 'Container %s stopped during startup.\n' "$APP" >&2
            return 1
        fi
        sleep 0.25
    done
    printf 'Container %s was not ready within 60 seconds.\n' "$APP" >&2
    return 1
}

# Usage: wait_for_docker_health <status> [seconds]
# Waits until Docker reports the health status (healthy, unhealthy) of APP, up to 90 seconds by default.
wait_for_docker_health() {
    local deadline=$((SECONDS + ${2:-90})) status=""
    while ((SECONDS < deadline)); do
        status="$(docker inspect --format '{{.State.Health.Status}}' "$APP")"
        if [[ "$status" == "$1" ]]; then
            return 0
        fi
        sleep 1
    done
    printf 'Docker health status of %s: expected %s, still %s.\n' "$APP" "$1" "$status" >&2
    return 1
}

# Prints how many milliseconds pass until Docker reports APP healthy, checking ten times a second for up to 60 seconds.
milliseconds_until_docker_healthy() {
    local started now
    started="$(date +%s%N)"
    while :; do
        if [[ "$(docker inspect --format '{{.State.Health.Status}}' "$APP")" == healthy ]]; then
            now="$(date +%s%N)"
            printf '%s\n' "$(((now - started) / 1000000))"
            return 0
        fi
        now="$(date +%s%N)"
        if ((now - started > 60000000000)); then
            printf 'Docker did not report %s healthy within 60 seconds.\n' "$APP" >&2
            return 1
        fi
        sleep 0.1
    done
}

# Usage: start_slow_request <seconds> [busy]
# Sends a request to APP for the fixture's web/slow.php in the background: it takes the given seconds, sleeping, or with
# `busy` computing, which a signal cannot cut short. Waits until PHP runs it (the marker file the fixture creates, up to
# 10 seconds) and fails when it does not start in time or has already ended. finish_slow_request collects the answer.
# The client waits up to 30 seconds, longer than the request and than a stop may take, so a request that ends without
# an answer was cut by the server, not by the client's own deadline.
start_slow_request() {
    local marker="slow-${CONTRACT_RUN_ID}-${BATS_SUITE_TEST_NUMBER}-${RANDOM}" query="seconds=$1" path=/slow.php
    local deadline=$((SECONDS + 10))
    if [[ "${2:-}" == busy ]]; then
        query+="&busy=1"
    fi
    # The web tier of an fpm image, the Caddyfile of a frankenphp image and Rapira execute the entry script only, which
    # runs slow.php for /slow; the RoadRunner worker of a road-runner image answers /slow itself
    if [[ "$IMAGE_FLAVOR" =~ ^(fpm|road-runner|frankenphp|rapira)$ ]]; then
        path=/slow
    fi
    http_get "${path}?${query}&marker=${marker}" --max-time 30 >"${BATS_TEST_TMPDIR}/request-body" 2>/dev/null &
    SLOW_REQUEST=$!
    until docker exec "$APP" test -e "/tmp/${marker}.started" 2>/dev/null; do
        if ((SECONDS >= deadline)); then
            printf 'The slow request did not start within 10 seconds.\n' >&2
            return 1
        fi
        sleep 0.1
    done
    if ! kill -0 "$SLOW_REQUEST" 2>/dev/null; then
        printf 'The slow request ended before the test could act on it.\n' >&2
        return 1
    fi
}

# Usage: finish_slow_request
# Waits for the request of start_slow_request and sets REQUEST_BODY to the whole answer it received, empty when the
# connection closed without one, and REQUEST_STATUS to the exit status of curl (52 when the server closed the
# connection without an answer, 56 when it was reset, 28 when the client's own deadline ended it).
# shellcheck disable=SC2034 # the tests read the variables it sets
finish_slow_request() {
    REQUEST_STATUS=0
    wait "$SLOW_REQUEST" || REQUEST_STATUS=$?
    REQUEST_BODY="$(<"${BATS_TEST_TMPDIR}/request-body")"
}

# Usage: stop_during_slow_request <seconds> [busy]
# Starts a slow request (start_slow_request) and stops APP with docker stop while PHP runs it. Sets STOP_SECONDS (how
# long docker stop took), STOP_EXIT_CODE (the exit code of the container) and REQUEST_BODY (finish_slow_request).
# shellcheck disable=SC2034 # the tests read the variables it sets
stop_during_slow_request() {
    local started
    start_slow_request "$@"
    started=$SECONDS
    docker stop "$APP" >/dev/null
    STOP_SECONDS=$((SECONDS - started))
    finish_slow_request
    STOP_EXIT_CODE="$(docker inspect --format '{{.State.ExitCode}}' "$APP")"
}

# Usage: image_label <key>
# Prints the value of one label of the image under test, or nothing when the image does not have it.
image_label() {
    docker image inspect --format "{{index .Config.Labels \"$1\"}}" "$IMAGE"
}

# Prints "<program> <uid>" for each Apache, PHP-FPM and supervisord process of APP, one line per distinct pair, sorted.
# Processes that Docker starts for the healthcheck or `docker exec` are left out.
stack_users() {
    docker top "$APP" -o pid,uid,comm | awk 'NR > 1 && $3 ~ /^(apache2|php-fpm|supervisord)$/ { print $3, $2 }' |
        sort -u
}

# Prints what APP wrote to standard output.
container_stdout() {
    docker logs "$APP" 2>/dev/null
}

# Prints what APP wrote to standard error.
container_stderr() {
    { docker logs "$APP" >/dev/null; } 2>&1
}

# Usage: wait_for_access_log <url path>
# Waits up to 10 seconds for the access log line (a JSON object on standard output) of a request to the path, and
# prints it.
wait_for_access_log() {
    local deadline=$((SECONDS + 10)) line=""
    while ((SECONDS < deadline)); do
        line="$(container_stdout | grep -F "\"url\":\"$1\"" | grep '^{' | tail -n 1 || true)"
        if [[ -n "$line" ]]; then
            printf '%s\n' "$line"
            return 0
        fi
        sleep 0.25
    done
    printf 'No access log line for %s on standard output.\n' "$1" >&2
    return 1
}

# Usage: wait_for_stderr <text>
# Waits up to 10 seconds until APP wrote the text to standard error.
wait_for_stderr() {
    local deadline=$((SECONDS + 10))
    until container_stderr | grep -qF -- "$1"; do
        if ((SECONDS >= deadline)); then
            printf 'Not on standard error within 10 seconds: %s\n' "$1" >&2
            return 1
        fi
        sleep 0.25
    done
}

#------------------------------------------------------------------------------
# HTTP requests to APP (paths are relative to HTTP_URL or HTTPS_URL; a full URL is used as it is)
#------------------------------------------------------------------------------

# Usage: http_get <path> [curl option...]
# Prints the body of an HTTP request; fails when the connection fails.
http_get() {
    curl --silent --show-error --max-time 10 "${@:2}" "$(url "$HTTP_URL" "$1")"
}

# Usage: https_get <path> [curl option...]
# Prints the body of an HTTPS request, accepting the self-signed certificate the image generates.
https_get() {
    curl --silent --show-error --max-time 10 --insecure "${@:2}" "$(url "$HTTPS_URL" "$1")"
}

# Usage: http_status <path> [curl option...]
# Prints the status code of an HTTP request, or 000 when nothing answers.
http_status() {
    curl --silent --output /dev/null --write-out '%{http_code}' --max-time 10 "${@:2}" "$(url "$HTTP_URL" "$1")" ||
        true
}

# Usage: https_status <path> [curl option...]
# Prints the status code of an HTTPS request, or 000 when nothing answers.
https_status() {
    http_status "$(url "$HTTPS_URL" "$1")" --insecure "${@:2}"
}

# Usage: http_headers <path> [curl option...]
# Prints the response headers of an HTTP request, one per line.
http_headers() {
    curl --silent --show-error --max-time 10 --dump-header - --output /dev/null "${@:2}" "$(url "$HTTP_URL" "$1")" |
        tr -d '\r'
}

# Usage: https_headers <path> [curl option...]
# Prints the response headers of an HTTPS request, one per line.
https_headers() {
    http_headers "$(url "$HTTPS_URL" "$1")" --insecure "${@:2}"
}

# Usage: header_values <header name> <headers>
# Prints the values of one header from http_headers output, one per line; header names are case-insensitive.
header_values() {
    awk -v name="${1,,}:" 'index(tolower($0), name) == 1 { sub(/^[^:]*:[ \t]*/, ""); print }' <<<"$2"
}

# Usage: http_redirect <path> <host name>
# Prints the status code and the redirect target of an HTTP request sent for the host name.
http_redirect() {
    curl --silent --output /dev/null --write-out '%{http_code} %{redirect_url}' --max-time 10 --header "Host: $2" \
        "$(url "$HTTP_URL" "$1")"
}

# Usage: redirect_target <path> [curl option...]
# Prints the status code and the redirect target (the Location header, resolved against the request URL) of a request;
# a path is relative to HTTP_URL, a full URL such as "${HTTPS_URL}/path" is used as it is.
redirect_target() {
    curl --silent --insecure --output /dev/null --write-out '%{http_code} %{redirect_url}' --max-time 10 "${@:2}" \
        "$(url "$HTTP_URL" "$1")"
}

# Usage: https_get_verified <path> <host name> <certificate file>
# Prints the body of an HTTPS request to the host name that trusts only the given certificate, so it succeeds only
# when the container presents that certificate.
https_get_verified() {
    local port="${HTTPS_URL##*:}"
    curl --silent --show-error --max-time 10 --cacert "$3" --resolve "$2:${port}:127.0.0.1" "https://$2:${port}$1"
}

url() {
    if [[ "$2" == /* ]]; then
        printf '%s%s' "$1" "$2"
    else
        printf '%s' "$2"
    fi
}

#------------------------------------------------------------------------------
# Assertions: each prints what it expected and what it got, and fails the test
#------------------------------------------------------------------------------

# Usage: assert_equal <expected> <actual> [<what>]
assert_equal() {
    if [[ "$1" != "$2" ]]; then
        printf '%s\n  expected: %s\n  actual:   %s\n' "${3:-Values differ}" "$1" "$2" >&2
        return 1
    fi
}

# Usage: assert_contains <text> <expected part>
assert_contains() {
    if [[ "$1" != *"$2"* ]]; then
        printf 'Expected to find: %s\n  in: %s\n' "$2" "$1" >&2
        return 1
    fi
}

# Usage: assert_not_contains <text> <unexpected part>
assert_not_contains() {
    if [[ "$1" == *"$2"* ]]; then
        printf 'Did not expect to find: %s\n  in: %s\n' "$2" "$1" >&2
        return 1
    fi
}

# Usage: assert_json <document> <jq condition>
# Succeeds when the input is exactly one JSON document and the jq condition is true for it. An empty answer fails:
# without `--slurp`, jq 1.6 exits with 0 on empty input and never evaluates the condition.
assert_json() {
    if ! jq --exit-status --slurp "length == 1 and (.[0] | (${2}))" >/dev/null 2>&1 <<<"$1"; then
        printf 'JSON condition not met: %s\n  document: %s\n' "$2" "$1" >&2
        return 1
    fi
}

# Usage: assert_less_than <value> <limit> [<what>]
assert_less_than() {
    if ! (($1 < $2)); then
        printf '%s: expected less than %s, got %s\n' "${3:-Value}" "$2" "$1" >&2
        return 1
    fi
}

# Usage: assert_owner <uid> <path>
assert_owner() {
    assert_equal "$1" "$(stat -c %u "$2")" "Owner (uid) of ${2#"${APP_DIR}/"}"
}

# Usage: assert_directory <path>
assert_directory() {
    if [[ ! -d "$1" ]]; then
        printf 'Expected a directory: %s\n' "$1" >&2
        return 1
    fi
}

# Usage: assert_file <path>
assert_file() {
    if [[ ! -f "$1" ]]; then
        printf 'Expected a file: %s\n' "$1" >&2
        return 1
    fi
}

# Usage: assert_missing <path>
assert_missing() {
    if [[ -e "$1" ]]; then
        printf 'Expected nothing at: %s\n' "$1" >&2
        return 1
    fi
}

#------------------------------------------------------------------------------
# Test selection
#------------------------------------------------------------------------------

# Usage: only_for_variants <variant>...
# Skips the test unless the image is one of the variants.
only_for_variants() {
    local variant variants="$*"
    for variant in "$@"; do
        if [[ "$IMAGE_VARIANT" == "$variant" ]]; then
            return 0
        fi
    done
    skip "applies to ${variants// / and } only"
}

# Usage: only_with_xdebug
# Skips the test unless the image loads Xdebug: dev, with xdebug in PHP_EXTENSIONS_DEV (default xdebug).
only_with_xdebug() {
    only_for_variants dev
    if [[ ! " ${PHP_EXTENSIONS_DEV-xdebug} " =~ [[:space:]]xdebug[[:space:]-] ]]; then
        skip "applies to images with Xdebug only"
    fi
}

# Usage: only_for_flavors <flavor>...
# Skips the test unless the image is one of the flavors.
only_for_flavors() {
    local flavor flavors="$*"
    for flavor in "$@"; do
        if [[ "$IMAGE_FLAVOR" == "$flavor" ]]; then
            return 0
        fi
    done
    skip "applies to the ${flavors// / and } flavor${2:+s} only"
}

#------------------------------------------------------------------------------
# Internals
#------------------------------------------------------------------------------

# Usage: lines <line>...
# Prints its arguments one per line, to compare with multi-line output.
lines() {
    printf '%s\n' "$@"
}

# Sets DOCKER_OPTIONS from start/run arguments, CONTAINER_HTTP_PORT and CONTAINER_HTTPS_PORT from the port variables
# among them, and CONTAINER_PUBLIC_DIR from APP_PUBLIC_DIR (the web tier of an fpm image serves it).
docker_options() {
    local argument
    DOCKER_OPTIONS=()
    CONTAINER_HTTP_PORT=80
    CONTAINER_HTTPS_PORT=443
    if [[ "$IMAGE_FLAVOR" =~ ^(road-runner|frankenphp|rapira)$ ]]; then
        CONTAINER_HTTP_PORT=8080
    fi
    CONTAINER_PUBLIC_DIR="$APP_PUBLIC"
    for argument in "$@"; do
        if [[ "$argument" =~ ^[A-Z][A-Z0-9_]*= ]]; then
            DOCKER_OPTIONS+=(--env "$argument")
            case "$argument" in
                APACHE_HTTP_PORT=*) CONTAINER_HTTP_PORT="${argument#*=}" ;;
                APACHE_HTTPS_PORT=*) CONTAINER_HTTPS_PORT="${argument#*=}" ;;
                ROADRUNNER_HTTP_ADDRESS=*:*) CONTAINER_HTTP_PORT="${argument##*:}" ;;
                FRANKENPHP_HTTP_PORT=?* | RAPIRA_HTTP_PORT=?*) CONTAINER_HTTP_PORT="${argument#*=}" ;;
                APP_PUBLIC_DIR=?*) CONTAINER_PUBLIC_DIR="${argument#*=}" ;;
            esac
        else
            DOCKER_OPTIONS+=("$argument")
        fi
    done
}

# Sets CONTAINER to a new container name and records it for teardown. The record also numbers the names, because
# `run` calls helpers in a subshell, where a counter variable would not survive.
new_container() {
    local record="${BATS_TEST_TMPDIR}/containers" count=0
    if [[ -f "$record" ]]; then
        count="$(wc -l <"$record")"
    fi
    CONTAINER="image-contract-${CONTRACT_RUN_ID}-${BATS_SUITE_TEST_NUMBER}-$((count + 1))"
    printf '%s\n' "$CONTAINER" >>"$record"
}

# Sets NETWORK to the network of the test, created on first use and recorded for teardown.
new_network() {
    NETWORK="image-contract-${CONTRACT_RUN_ID}-${BATS_SUITE_TEST_NUMBER}-network"
    if ! docker network inspect "$NETWORK" >/dev/null 2>&1; then
        docker network create --label "image-contract.run=${CONTRACT_RUN_ID}" "$NETWORK" >/dev/null
        printf '%s\n' "$NETWORK" >>"${BATS_TEST_TMPDIR}/networks"
    fi
}

# Runs after every test: when the test failed, prints the last log lines of each container it started; then removes
# those containers, the networks and the derived images the test created, and makes the files that www-data created in
# a shared application (share_app) removable by the host user again.
teardown() {
    local name
    if [[ -f "${BATS_TEST_TMPDIR}/containers" ]]; then
        while IFS= read -r name; do
            if [[ -z "${BATS_TEST_COMPLETED:-}" ]] && docker container inspect "$name" >/dev/null 2>&1; then
                printf -- '--- last 40 log lines of %s ---\n' "$name"
                docker logs --tail 40 "$name" 2>&1 || true
            fi
            docker rm --force "$name" >/dev/null 2>&1 || true
        done <"${BATS_TEST_TMPDIR}/containers"
    fi
    if [[ -f "${BATS_TEST_TMPDIR}/networks" ]]; then
        while IFS= read -r name; do
            docker network rm "$name" >/dev/null 2>&1 || true
        done <"${BATS_TEST_TMPDIR}/networks"
    fi
    if [[ -f "${BATS_TEST_TMPDIR}/shared-app" ]]; then
        docker run --rm --pull never --name "image-contract-${CONTRACT_RUN_ID}-${BATS_SUITE_TEST_NUMBER}-release" \
            --label "image-contract.run=${CONTRACT_RUN_ID}" --user root --entrypoint chmod \
            --volume "${APP_DIR}:/release:Z" "$IMAGE" -R a+rwX /release >/dev/null 2>&1 || true
    fi
    if [[ -f "${BATS_TEST_TMPDIR}/images" ]]; then
        while IFS= read -r name; do
            docker image rm --force "$name" >/dev/null 2>&1 || true
        done <"${BATS_TEST_TMPDIR}/images"
    fi
}
