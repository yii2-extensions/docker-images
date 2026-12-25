#!/usr/bin/env bash
# Builds every bake target of one family for one PHP version on one platform in a single invocation: the images of
# every flavor, which share their extension stages, so those are built once.
#
# Usage: .github/scripts/bake-build.sh <build|digest>
#
# build   builds the images without attestations; with BAKE_LOAD=true it loads them into the local Docker image store
#         for bake-test.sh, otherwise only the build cache is kept.
# digest  pushes the images by digest with an SBOM and a SLSA provenance attestation (`mode=max`) each, and writes the
#         bake metadata file BAKE_METADATA_FILE. Each pushed digest is then an image index of the platform image and
#         its attestation manifest, which bake-merge.sh copies into the manifest list.
#
# The attestation options are set here, not in docker-bake.hcl, so a release rebuilt from an older tag, whose bake file
# predates them, is attested the same way. On GitHub Actions the provenance names the workflow run as its builder.
#
# Reproducible layers come from the release being built: its bake file passes SOURCE_DATE_EPOCH and its digest targets
# rewrite the file times to it, which only means something with the Dockerfile and rootfs.sh of that release. A bake
# file from before them builds and pushes as it always did.
#
# Every target is built into or pushed to the image repository its bake file names (bake-targets.sh): one per flavor
# since the flavors, IMAGE before. The registry build cache of the PHP version and platform lives in a package of its
# own, `buildcache` next to IMAGE (bake-targets.sh), so that the image packages list image tags only; it is written by
# the largest variant of IMAGE, whose stages hold every extension the flavors share: `dev`, or `full` in a bake file of
# a v2 release, which the weekly rebuild builds until a later release replaces it.
#
# Building and pushing are retried, so a transient network failure (PECL, Debian mirrors, registries) does not fail
# the job; BuildKit keeps the completed layers and runs a failed step again from a clean snapshot.
#
# Environment:
#   BAKE_PHP            PHP version, as in the PHP_VERSION build arg (for example `8.5`).
#   BAKE_PLATFORM       Target platform (for example `linux/arm64`).
#   BAKE_CACHE_WRITE    `true` to export the registry build cache of the largest variant of IMAGE (build mode only).
#   BAKE_CACHE_REPOSITORY
#                       Repository of the registry build cache, default `buildcache` next to IMAGE.
#   BAKE_LOAD           `true` to load the built images into the local Docker image store (build mode only).
#   BAKE_METADATA_FILE  Metadata file to write (digest only).
#   BAKE_ATTEMPTS       Attempts for the build or the push (digest), default 3.
#   BAKE_RETRY_DELAY    Seconds before the first retry, doubled for each further retry, default 30.
#   IMAGE               Repository of the apache images, whose largest variant writes the build cache; also the image
#                       repository of a bake file from before the flavors, which reads it.
#   NAMESPACE, VERSION, RELEASE, CREATED, REVISION, SOURCE_DATE_EPOCH are read by docker-bake.hcl itself.
set -euo pipefail

docker_bin="${DOCKER:-docker}"
mode="${1:-}"
attempts="${BAKE_ATTEMPTS:-3}"
retry_delay="${BAKE_RETRY_DELAY:-30}"

die() {
    printf '::error::%s\n' "$1" >&2
    exit 1
}

# shellcheck source=.github/scripts/bake-targets.sh
source "$(dirname "${BASH_SOURCE[0]}")/bake-targets.sh"

# Usage: bake_with_retry <description> <bake arguments...>
bake_with_retry() {
    local description="$1"
    shift
    local attempt delay="$retry_delay"
    for ((attempt = 1; ; attempt++)); do
        if "$docker_bin" "$@"; then
            return 0
        fi
        ((attempt < attempts)) || die "${description} failed after ${attempts} attempt(s)."
        printf '::warning::%s failed (attempt %d of %d); retrying in %ds.\n' \
            "$description" "$attempt" "$attempts" "$delay" >&2
        sleep "$delay"
        delay=$((delay * 2))
    done
}

# Usage: php_release <upstream image>
# Prints PHP_VERSION of the upstream image on BAKE_PLATFORM: the exact PHP release a build from it carries. The registry
# request is retried like the build.
php_release() {
    bake_with_retry "Reading ${1}" buildx imagetools inspect "$1" --format '{{json .Image}}' |
        jq -er --arg platform "$BAKE_PLATFORM" \
            '(.[$platform] // .).config.Env[] | select(startswith("PHP_VERSION=")) | .[12:]'
}

[[ "$mode" == build || "$mode" == digest ]] || die "Usage: $0 <build|digest>"
: "${BAKE_PHP:?BAKE_PHP is required}" "${BAKE_PLATFORM:?BAKE_PLATFORM is required}" "${IMAGE:?IMAGE is required}"
[[ "$attempts" =~ ^[1-9][0-9]*$ ]] || die "BAKE_ATTEMPTS must be a positive integer (got '${attempts}')."
[[ "$retry_delay" =~ ^[0-9]+$ ]] || die "BAKE_RETRY_DELAY must be a non-negative integer (got '${retry_delay}')."

arch="${BAKE_PLATFORM#*/}"
arch="${arch//\//-}"
cache_repository="${BAKE_CACHE_REPOSITORY:-$(bake_cache_repository "$IMAGE")}" ||
    die "Cannot derive the build cache repository from IMAGE '${IMAGE}'; set BAKE_CACHE_REPOSITORY."
cache_ref="${cache_repository}:${BAKE_PHP}-${arch}"

bake_group="$mode"
if [[ "$mode" == build ]]; then bake_group=image; fi
bake_json="$("$docker_bin" buildx bake --print "$bake_group")" || die "bake --print ${bake_group} failed."

mapfile -t targets < <(jq -r --arg php "$BAKE_PHP" \
    '.target | to_entries[] | select(.value.args.PHP_VERSION == $php) | .key' <<<"$bake_json" | sort)
[[ ${#targets[@]} -gt 0 ]] || die "No '${mode}' target for PHP ${BAKE_PHP}."

# The largest variant holds every extension stage: full where the bake file still has it (a v2 release), else dev. Its
# target of IMAGE first, another flavor's only when IMAGE has none.
cache_target="$(jq -r --arg php "$BAKE_PHP" --arg cache "$IMAGE" "${BAKE_JQ_REPOSITORY}"'
    [.target | to_entries[] | select(.value.args.PHP_VERSION == $php)] as $targets
    | [$targets[] | select(.value.args.BUILD_TYPE == "full")] as $full
    | (if $full != [] then $full else [$targets[] | select(.value.args.BUILD_TYPE == "dev")] end)
    | (map(select(.value | repository == $cache)) + .) | first | .key // empty
' <<<"$bake_json")"

args=(buildx bake)
for target in "${targets[@]}"; do
    args+=(--set "${target}.platform=${BAKE_PLATFORM}" --set "${target}.cache-from=type=registry,ref=${cache_ref}")
done

# Each target gets the PHP release of its upstream image for its io.github.yii2-extensions.php.release label, which
# labels.bats compares with the PHP of the built image. A Dockerfile from before the label does not read the argument.
declare -A releases=()
for target in "${targets[@]}"; do
    upstream="$(jq -r --arg t "$target" '.target[$t].args | select(.PHP_BASE_TAG != null)
        | if .PHP_UPSTREAM == "frankenphp" then "dunglas/frankenphp:\(.FRANKENPHP_VERSION)-php\(.PHP_BASE_TAG)-trixie"
        elif .PHP_UPSTREAM == "rapira" then "ghcr.io/rapira-rs/rapira:\(.RAPIRA_VERSION)-php\(.PHP_BASE_TAG)-trixie"
        else "php:\(.PHP_BASE_TAG)-fpm-trixie" end' <<<"$bake_json")"
    [[ -n "$upstream" ]] || continue
    if [[ -z "${releases[$upstream]:-}" ]]; then
        releases[$upstream]="$(php_release "$upstream")" || die "Cannot read the PHP release of ${upstream}."
    fi
    args+=(--set "${target}.args.PHP_RELEASE=${releases[$upstream]}")
done

printf 'bake %s on %s (cache %s): %s\n' "$mode" "$BAKE_PLATFORM" "$cache_ref" "${targets[*]}"

if [[ "$mode" == build ]]; then
    # Load the images when bake-test.sh tests them next; otherwise keep only the build cache. Loaded images get their
    # file times rewritten like the digest targets of the bake file, so the tests see the layers a release publishes.
    # Without SOURCE_DATE_EPOCH (a bake file from before it) the option changes nothing.
    output=type=cacheonly
    if [[ "${BAKE_LOAD:-false}" == true ]]; then
        output=type=docker,rewrite-timestamp=true
    fi
    # Attestations would need the containerd image store to be loaded, and these images are never published.
    build_args=("${args[@]}" --provenance=false --sbom=false)
    for target in "${targets[@]}"; do
        build_args+=(--set "${target}.output=${output}")
    done
    # Cache export is network I/O too, so it belongs to the retried build.
    if [[ "${BAKE_CACHE_WRITE:-false}" == true ]]; then
        if [[ -n "$cache_target" ]]; then
            build_args+=(--set "${cache_target}.cache-to=type=registry,ref=${cache_ref},mode=max,image-manifest=true,oci-mediatypes=true")
        else
            printf '::warning::No dev or full target for PHP %s; build cache is not exported.\n' "$BAKE_PHP"
        fi
    fi
    bake_with_retry "Build of PHP ${BAKE_PHP} on ${BAKE_PLATFORM}" "${build_args[@]}" "${targets[@]}"
    exit 0
fi

: "${BAKE_METADATA_FILE:?BAKE_METADATA_FILE is required in digest mode}"
mkdir -p "$(dirname "$BAKE_METADATA_FILE")"

# jq condition on `docker buildx bake --print`: target $t passes SOURCE_DATE_EPOCH and asks its image output to rewrite
# the file times to it (the output is an object in recent buildx versions, a CSV string in older ones).
# shellcheck disable=SC2016 # a jq program
readonly BAKE_JQ_REWRITES='
    .target[$t] | (.args.SOURCE_DATE_EPOCH // "") != "" and any((.output // [])[];
        if type == "object" then .["rewrite-timestamp"] == "true"
        else split(",") | index("rewrite-timestamp=true") != null end)
'
provenance=mode=max
if [[ -n "${GITHUB_RUN_ID:-}" ]]; then
    provenance+=",builder-id=${GITHUB_SERVER_URL}/${GITHUB_REPOSITORY}/actions/runs/${GITHUB_RUN_ID}/attempts/${GITHUB_RUN_ATTEMPT}"
fi
args+=("--provenance=${provenance}" --sbom=true --metadata-file "$BAKE_METADATA_FILE")
# Pushing by digest is safe to repeat; a repeated attempt records new attestations, so the metadata file names the
# index of the last attempt.
bake_with_retry "Push of PHP ${BAKE_PHP} on ${BAKE_PLATFORM}" "${args[@]}" "${targets[@]}"

for target in "${targets[@]}"; do
    digest="$(jq -r --arg t "$target" '.[$t]["containerimage.digest"] // empty' "$BAKE_METADATA_FILE")"
    [[ "$digest" == sha256:* ]] || die "No digest recorded for ${target}."
    media_type="$(jq -r --arg t "$target" '.[$t]["containerimage.descriptor"].mediaType // empty' "$BAKE_METADATA_FILE")"
    case "$media_type" in
        application/vnd.oci.image.index.v1+json | application/vnd.docker.distribution.manifest.list.v2+json) ;;
        *) die "${target}: pushed '${media_type:-unknown}', not an image index with attestations." ;;
    esac
    repository="$(jq -r --arg t "$target" "${BAKE_JQ_REPOSITORY}"' .target[$t] | repository' <<<"$bake_json")"
    printf '%s %s@%s\n' "$target" "$repository" "$digest"

    # BuildKit marks each layer whose file times it rewrote. When a rewrite fails it logs a warning in its own log and
    # pushes the layer as built: the image is correct, but that layer is not reproducible and uploads again next time.
    if jq -e --arg t "$target" "${BAKE_JQ_REWRITES}" <<<"$bake_json" >/dev/null; then
        index="$("$docker_bin" buildx imagetools inspect --raw "${repository}@${digest}")" ||
            die "${target}: cannot read ${repository}@${digest}."
        image="$(jq -r 'first(.manifests[] | select(.platform.os != "unknown") | .digest)' <<<"$index")"
        manifest="$("$docker_bin" buildx imagetools inspect --raw "${repository}@${image}")" ||
            die "${target}: cannot read ${repository}@${image}."
        kept="$(jq -r '[.layers | to_entries[] | select(.value.annotations["buildkit/rewritten-timestamp"] == null)
            | .key + 1] | join(" ")' <<<"$manifest")"
        if [[ -n "$kept" ]]; then
            printf '::warning::%s: BuildKit did not rewrite the file times of layer(s) %s, which upload again.\n' \
                "$target" "$kept"
        fi
    fi
done
