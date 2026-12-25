#!/usr/bin/env bash
#==============================================================================
# Runs the image contract tests (tests/*.bats) against one local image.
#
# Usage: bash tests/run.sh IMAGE [bats option...] [test file...]
#
#   bash tests/run.sh ghcr.io/yii2-extensions/apache:8.5-debian-dev
#   bash tests/run.sh ghcr.io/yii2-extensions/apache:8.5-debian-dev --filter 'HTTP/2' tests/serving.bats
#
# Requirements: Bash, Docker with a local rootful Linux daemon without user-namespace remapping, curl with HTTP/2 and
# Brotli support, jq, and bats-core 1.5 or newer. The image must already exist locally; nothing is pushed or published,
# and the only image pulled is the web server the tests of an fpm image put in front of it (CONTRACT_WEB_IMAGE), when
# it is not local yet.
# The tests of a road-runner image install the Composer packages of their worker from Packagist once per run, and
# extending.bats builds an extension, so both need network access. The tests of a frankenphp or rapira image need no
# package.
# The tests run as the calling user, which must not be root, because they compare the owners of the files a container
# creates in a bind mount with that user.
#
# Environment (all optional):
#   BATS                     bats executable (default: bats on PATH)
#   IMAGE_FLAVOR             apache, fpm, cli, road-runner, frankenphp or rapira (default: its
#                            io.github.yii2-extensions.flavor label, or apache for images built before that label,
#                            which are all apache images); when set, labels.bats checks the label against it, as CI
#                            does with the flavor of each bake target
#   IMAGE_PHP_VERSION        PHP version the image must run (default: its io.github.yii2-extensions.php.version label,
#                            or php.version for images built before that label)
#   IMAGE_VARIANT            prod or dev (default: its io.github.yii2-extensions.build.type label, or build.type)
#   PHP_EXTENSIONS           extension lists of every variant and of dev only, for a build that differs from the
#   PHP_EXTENSIONS_DEV       documented ones (as in docker-bake.hcl); php.bats checks these instead
#   CONTRACT_BUILDER         Buildx builder with the docker driver for derived images (default: the builder of the
#                            current Docker context)
#   CONTRACT_WEB_IMAGE       nginx image of the web tier in front of an fpm image (default: the digest-pinned
#                            nginx/nginx-unprivileged image below)
#   CONTRACT_WEB_CONFIG      path in that image of the server block it loads (default:
#                            /etc/nginx/conf.d/default.conf; /etc/angie/http.d/default.conf for an Angie image)
#   CONTRACT_OPTIONAL_EXTENSIONS
#                            extensions extending.bats installs in a derived image instead of tidy and yaml
#
# Every container, network and derived image the tests create is named image-contract-<run id>-... and removed after
# its test; an interrupted run is cleaned up on exit by the same run id.
#==============================================================================
set -euo pipefail

tests_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

die() {
    printf 'tests/run.sh: %s\n' "$1" >&2
    exit 2
}

# Usage: label <key>...
# Prints the first non-empty value among the labels of IMAGE, so an older image without the namespaced key still works.
label() {
    local key value
    for key in "$@"; do
        value="$(docker image inspect --format "{{index .Config.Labels \"${key}\"}}" "$IMAGE")"
        if [[ -n "$value" ]]; then
            printf '%s' "$value"
            return 0
        fi
    done
}

[[ $# -ge 1 && "$1" != -* ]] || die "Usage: bash tests/run.sh IMAGE [bats option...] [test file...]"
IMAGE="$1"
shift

bats_bin="${BATS:-bats}"
for command in docker curl jq "$bats_bin"; do
    command -v "$command" >/dev/null || die "Missing command: ${command}."
done
[[ "$(id -u)" -ne 0 ]] || die "Run as a non-root user: the tests compare file owners with the calling user."

# The tests of the web flavors ask for HTTP/2 and for Brotli answers, which curl must be able to read.
curl_features="$(curl --version)"
for feature in HTTP2 brotli; do
    grep -qw -- "$feature" <<<"$curl_features" ||
        die "curl lacks ${feature} support (see the Features line of curl --version), which the tests need."
done

# File owners in a bind mount must match the host user, which rootless Docker and user-namespace remapping change.
while IFS= read -r option; do
    case "${option%%,*}" in
        name=rootless | name=userns) die "Rootless Docker and user-namespace remapping are not supported." ;;
    esac
done < <(docker info --format '{{range .SecurityOptions}}{{println .}}{{end}}')
endpoint="${DOCKER_HOST:-$(docker context inspect --format '{{.Endpoints.docker.Host}}')}"
[[ "$endpoint" == unix://* ]] || die "Use a local Docker daemon (unix socket); the tests bind-mount local files."

docker image inspect "$IMAGE" >/dev/null 2>&1 || die "Image ${IMAGE} not found locally; build or pull it first."

# Images of the releases before the flavors have no flavor label: they are all apache images.
IMAGE_FLAVOR="${IMAGE_FLAVOR:-$(label io.github.yii2-extensions.flavor)}"
IMAGE_FLAVOR="${IMAGE_FLAVOR:-apache}"
IMAGE_VARIANT="${IMAGE_VARIANT:-$(label io.github.yii2-extensions.build.type build.type)}"
IMAGE_PHP_VERSION="${IMAGE_PHP_VERSION:-$(label io.github.yii2-extensions.php.version php.version)}"
[[ "$IMAGE_FLAVOR" =~ ^(apache|fpm|cli|road-runner|frankenphp|rapira)$ ]] || die "Unknown flavor '${IMAGE_FLAVOR}'; set IMAGE_FLAVOR."
[[ "$IMAGE_VARIANT" =~ ^(prod|dev)$ ]] || die "Unknown variant '${IMAGE_VARIANT}'; set IMAGE_VARIANT."
[[ "$IMAGE_PHP_VERSION" =~ ^[0-9]+\.[0-9]+$ ]] || die "Unknown PHP version '${IMAGE_PHP_VERSION}'; set IMAGE_PHP_VERSION."

# The web server in front of an fpm image, as the nginx layer of yii2-framework/starter-runtime uses it. Bump the tag and
# the digest by hand (docker buildx imagetools inspect nginx/nginx-unprivileged:1.30-alpine).
CONTRACT_WEB_IMAGE="${CONTRACT_WEB_IMAGE:-nginx/nginx-unprivileged:1.30-alpine@sha256:46616058d7d2fc49ef4c690a474cff668ad5a97e161e1e76b71d66a764c24330}"
CONTRACT_WEB_CONFIG="${CONTRACT_WEB_CONFIG:-/etc/nginx/conf.d/default.conf}"
if [[ "$IMAGE_FLAVOR" == fpm ]] && ! docker image inspect "$CONTRACT_WEB_IMAGE" >/dev/null 2>&1; then
    printf 'Pulling the web server of the fpm tests: %s\n' "$CONTRACT_WEB_IMAGE"
    docker pull --quiet "$CONTRACT_WEB_IMAGE" >/dev/null || die "Cannot pull ${CONTRACT_WEB_IMAGE}; pull it or set CONTRACT_WEB_IMAGE."
fi

CONTRACT_BUILDER="${CONTRACT_BUILDER:-$(docker context show)}"
builder_details="$(docker buildx inspect "$CONTRACT_BUILDER" 2>/dev/null || true)"
[[ "$builder_details" =~ (^|$'\n')Driver:[[:space:]]+docker($'\n'|$) ]] ||
    die "Builder '${CONTRACT_BUILDER}' must use the docker driver; set CONTRACT_BUILDER."

CONTRACT_RUN_ID="$(date +%s)$$"
export IMAGE IMAGE_FLAVOR IMAGE_VARIANT IMAGE_PHP_VERSION CONTRACT_BUILDER CONTRACT_RUN_ID CONTRACT_WEB_IMAGE
export CONTRACT_WEB_CONFIG

# Safety net for an interrupted run: removes what is still labeled with this run id.
cleanup() {
    local status=$?
    local -a leftovers
    mapfile -t leftovers < <(docker ps --all --quiet --filter "label=image-contract.run=${CONTRACT_RUN_ID}")
    if [[ ${#leftovers[@]} -gt 0 ]]; then
        docker rm --force "${leftovers[@]}" >/dev/null || true
    fi
    mapfile -t leftovers < <(docker network ls --quiet --filter "label=image-contract.run=${CONTRACT_RUN_ID}")
    if [[ ${#leftovers[@]} -gt 0 ]]; then
        docker network rm "${leftovers[@]}" >/dev/null || true
    fi
    mapfile -t leftovers < <(docker image ls --quiet --filter "label=image-contract.run=${CONTRACT_RUN_ID}" | sort -u)
    if [[ ${#leftovers[@]} -gt 0 ]]; then
        docker image rm --force "${leftovers[@]}" >/dev/null || true
    fi
    exit "$status"
}
trap cleanup EXIT

# Without test files among the arguments, run every file of the suite.
run_all=true
for argument in "$@"; do
    if [[ "$argument" == *.bats ]]; then
        run_all=false
    fi
done
files=()
if [[ "$run_all" == true ]]; then
    files=("$tests_dir"/*.bats)
fi

printf 'Image under test: %s\n' "$IMAGE"
docker image inspect --format '  id {{.Id}}, platform {{.Os}}/{{.Architecture}}, user {{.Config.User}}' "$IMAGE"
printf '  flavor %s, variant %s, PHP %s, run id %s\n' "$IMAGE_FLAVOR" "$IMAGE_VARIANT" "$IMAGE_PHP_VERSION" "$CONTRACT_RUN_ID"

"$bats_bin" "$@" "${files[@]}"
