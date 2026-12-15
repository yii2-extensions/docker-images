#!/usr/bin/env bash
# Runs the public image contract tests (tests/run.sh) against every image of one PHP version on this runner, the images
# of every flavor; each run gets the flavor, PHP version and variant of its bake target, which the tests also compare
# with the image's labels.
#
# Usage: .github/scripts/bake-test.sh <build|digest>
#
# build   tests the images that `bake-build.sh build` loaded into the local Docker image store (BAKE_LOAD=true), by
#         their first tag.
# digest  pulls every image that `bake-build.sh digest` pushed, by the digest recorded in BAKE_METADATA_FILE from the
#         repository the bake file names for it (bake-targets.sh), and tests it by that digest. Once tested, the pulled
#         image is removed again to keep the runner's disk free. When every image passed, writes BAKE_TESTED_FILE with
#         the same shape as the metadata file, so bake-merge.sh can refuse to publish a digest that was not tested. The
#         digest is that of an image index holding one platform image and its attestations; Docker pulls and runs that
#         platform image, the one the published manifest list references.
#
# Every variant is tested even when an earlier one fails; the script fails when any did. Tests are never retried.
#
# Environment:
#   BAKE_PHP                 PHP version, as in the PHP_VERSION build arg (for example `8.5`).
#   BAKE_TESTS_DIR           Directory of the suite (holding run.sh), default `tests`.
#   BAKE_FALLBACK_TESTS_DIR  Suite to use when BAKE_TESTS_DIR has none, for releases older than the public suite.
#   BAKE_METADATA_FILE       Metadata file written by `bake-build.sh digest` (digest only).
#   BAKE_TESTED_FILE         File to write with the tested digests (digest only).
#   BATS                     bats executable, passed on to tests/run.sh.
#   IMAGE, NAMESPACE, VERSION are read by docker-bake.hcl itself.
set -euo pipefail

docker_bin="${DOCKER:-docker}"
mode="${1:-}"

die() {
    printf '::error::%s\n' "$1" >&2
    exit 1
}

# shellcheck source=.github/scripts/bake-targets.sh
source "$(dirname "${BASH_SOURCE[0]}")/bake-targets.sh"

[[ "$mode" == build || "$mode" == digest ]] || die "Usage: $0 <build|digest>"
: "${BAKE_PHP:?BAKE_PHP is required}"
if [[ "$mode" == digest ]]; then
    : "${BAKE_METADATA_FILE:?BAKE_METADATA_FILE is required in digest mode}"
    : "${BAKE_TESTED_FILE:?BAKE_TESTED_FILE is required in digest mode}"
    [[ -r "$BAKE_METADATA_FILE" ]] || die "Metadata file ${BAKE_METADATA_FILE} not readable."
fi

tests_dir="${BAKE_TESTS_DIR:-tests}"
if [[ ! -f "${tests_dir}/run.sh" && -n "${BAKE_FALLBACK_TESTS_DIR:-}" ]]; then
    printf '::warning::%s has no run.sh (a release older than the public suite); testing with %s.\n' \
        "$tests_dir" "$BAKE_FALLBACK_TESTS_DIR"
    tests_dir="$BAKE_FALLBACK_TESTS_DIR"
fi
[[ -f "${tests_dir}/run.sh" ]] || die "No test suite: ${tests_dir}/run.sh does not exist."

bake_json="$("$docker_bin" buildx bake --print image)" || die "bake --print image failed."

# One line per image target of this PHP version: name<TAB>variant<TAB>first tag<TAB>repository<TAB>flavor. The flavor is
# the Dockerfile target, which a bake file from before the flavors names `final` (the apache image).
mapfile -t plan < <(jq -r --arg php "$BAKE_PHP" "${BAKE_JQ_REPOSITORY}"'
    .target | to_entries[] | select(.value.args.PHP_VERSION == $php)
    | "\(.key)\t\(.value.args.BUILD_TYPE)\t\(.value.tags[0])\t\(.value | repository)"
        + "\t\(.value.target // "final" | if . == "final" then "apache" else . end)"
' <<<"$bake_json" | sort)
[[ ${#plan[@]} -gt 0 ]] || die "No image target for PHP ${BAKE_PHP}."

failed=()
tested='{}'
for entry in "${plan[@]}"; do
    IFS=$'\t' read -r target variant tag repository flavor <<<"$entry"
    digest_target="digest-${target#image-}"

    reference="$tag"
    if [[ "$mode" == digest ]]; then
        digest="$(jq -r --arg t "$digest_target" '.[$t]["containerimage.digest"] // empty' "$BAKE_METADATA_FILE")"
        [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || die "${digest_target}: no digest in ${BAKE_METADATA_FILE}."
        reference="${repository}@${digest}"
        "$docker_bin" pull --quiet "$reference" >/dev/null || die "Cannot pull ${reference}."
    fi

    # The flavor, PHP version and variant come from the bake target, so the tests check the image's labels against
    # them; builds with their own extension lists (per-version args in docker-bake.hcl) are checked against those lists,
    # passed under their names in the bake file being built (PHP_EXTENSIONS_PROD, _DEV and _FULL in a v2 release).
    env_args=(IMAGE_FLAVOR="$flavor" IMAGE_PHP_VERSION="$BAKE_PHP" IMAGE_VARIANT="$variant")
    mapfile -t lists < <(jq -r --arg t "$target" \
        '.target[$t].args | to_entries[] | select(.key | startswith("PHP_EXTENSIONS")) | "\(.key)=\(.value)"' \
        <<<"$bake_json")
    env_args+=("${lists[@]}")

    printf '::group::Contract tests of %s (%s)\n' "$target" "$reference"
    status=0
    env "${env_args[@]}" bash "${tests_dir}/run.sh" "$reference" --timing || status=$?
    printf '::endgroup::\n'

    if [[ $status -ne 0 ]]; then
        printf '::error::Contract tests failed for %s (%s); the failing tests are listed as "not ok" in its group.\n' \
            "$target" "$reference" >&2
        failed+=("$target")
    elif [[ "$mode" == digest ]]; then
        tested="$(jq --arg t "$digest_target" --arg d "$digest" '. + {($t): {"containerimage.digest": $d}}' <<<"$tested")"
    fi
    # A pulled image is not needed after its tests; the platform image of an index pulled by digest has no other name
    if [[ "$mode" == digest ]]; then
        "$docker_bin" image rm "$reference" >/dev/null 2>&1 || true
    fi
done

[[ ${#failed[@]} -eq 0 ]] || die "Contract tests failed for: ${failed[*]}."

if [[ "$mode" == digest ]]; then
    mkdir -p "$(dirname "$BAKE_TESTED_FILE")"
    printf '%s\n' "$tested" >"$BAKE_TESTED_FILE"
    jq -r 'to_entries[] | "tested \(.key) \(.value["containerimage.digest"])"' "$BAKE_TESTED_FILE"
fi
