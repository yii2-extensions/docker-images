#!/usr/bin/env bash
# Pushes multi-platform manifest lists from per-platform digests, by digest only, and hands them over with the tags of
# the `image-*` bake targets: the release workflow signs every list, then release-tag.sh moves the tags to the signed
# lists, so no tag ever points to an unsigned list. Experimental PHP versions (PHP_BASE_TAG != PHP_VERSION) are never
# published.
#
# Each per-platform digest is an image index pushed by `bake-build.sh digest`: one platform image and the attestation
# manifest (SBOM and SLSA provenance) that BuildKit attached to it. `imagetools create` copies the entries of those
# indexes into the manifest list, so the list carries the attestations of every platform.
#
# Only tested digests are published: every digest of a target must be among those that passed the contract tests
# (BAKE_TESTED_DIR, written by `bake-test.sh digest`), every tested index must hold one image of an expected platform
# with an SBOM and a provenance attestation of that image, and the manifest list must consist of exactly the entries of
# the tested indexes, checked on the planned list before it is pushed and on the list read back by digest after.
#
# Every list goes to the repository the bake file names for its target (bake-targets.sh), one per flavor since the
# flavors: the image-* target's tags and the digest-* target's output must name the same repository, and a list is
# made of the digests of its own digest-* target only, read from that repository, so the images of one flavor never
# end up in another flavor's list or repository.
#
# Usage: .github/scripts/bake-merge.sh
#
# Environment:
#   BAKE_DIGESTS_DIR  Directory with the bake metadata files written by `bake-build.sh digest`, one per platform.
#   BAKE_TESTED_DIR   Directory with the tested-digest files written by `bake-test.sh digest`, one per platform.
#   BAKE_PLATFORMS    Space-separated platforms every stable target must have (for example `linux/amd64 linux/arm64`).
#   BAKE_ROLLING      `false` hands over only the frozen tags (those that exist only because VERSION is set).
#   BAKE_DRY_RUN      `true` prints the manifest lists without pushing them.
#   BAKE_READ_ATTEMPTS
#                     Attempts to read back a manifest list this run has just pushed, default 4. GHCR has answered
#                     "not found" to a read right after a successful push by digest; the list appeared seconds later.
#   BAKE_READ_RETRY_DELAY
#                     Seconds before the first retry of that read, doubled for each further retry, default 2 (at most
#                     14 seconds in all with the defaults).
#   IMAGE, NAMESPACE, VERSION are read by docker-bake.hcl itself.
#
# Outputs (GITHUB_OUTPUT): `published`, a JSON array with one `{target, image, digest, tags}` object per manifest list
# pushed, written only when every list was pushed and read back (release-sign.sh and release-tag.sh read it).
set -euo pipefail

readonly SBOM_PREDICATE='https://spdx.dev/Document'
readonly PROVENANCE_PREDICATE_PREFIX='https://slsa.dev/provenance/'

docker_bin="${DOCKER:-docker}"

die() {
    printf '::error::%s\n' "$1" >&2
    exit 1
}

# shellcheck source=.github/scripts/bake-targets.sh
source "$(dirname "${BASH_SOURCE[0]}")/bake-targets.sh"

: "${BAKE_DIGESTS_DIR:?BAKE_DIGESTS_DIR is required}"
: "${BAKE_TESTED_DIR:?BAKE_TESTED_DIR is required}"
: "${BAKE_PLATFORMS:?BAKE_PLATFORMS is required}"
read -r -a platforms <<<"$BAKE_PLATFORMS"
rolling="${BAKE_ROLLING:-true}"
dry_run="${BAKE_DRY_RUN:-false}"
version="${VERSION:-}"
read_attempts="${BAKE_READ_ATTEMPTS:-4}"
read_retry_delay="${BAKE_READ_RETRY_DELAY:-2}"

# Decimal numbers only; a leading zero is dropped, so that arithmetic does not read `08` as an octal number.
if [[ ! "$read_attempts" =~ ^[0-9]+$ ]] || ((10#$read_attempts == 0)); then
    die "BAKE_READ_ATTEMPTS must be a positive integer (got '${read_attempts}')."
fi
[[ "$read_retry_delay" =~ ^[0-9]+$ ]] ||
    die "BAKE_READ_RETRY_DELAY must be a non-negative integer (got '${read_retry_delay}')."
read_attempts=$((10#$read_attempts))
read_retry_delay=$((10#$read_retry_delay))

if [[ "$rolling" != true && -z "$version" ]]; then
    die "BAKE_ROLLING=false requires VERSION, otherwise there is nothing to publish."
fi

shopt -s nullglob
metadata_files=("$BAKE_DIGESTS_DIR"/*.json)
[[ ${#metadata_files[@]} -gt 0 ]] || die "No metadata file in ${BAKE_DIGESTS_DIR}."

tested_files=("$BAKE_TESTED_DIR"/*.json)
[[ ${#tested_files[@]} -gt 0 ]] || die "No tested-digest file in ${BAKE_TESTED_DIR}; nothing passed the contract tests."

# Usage: digests_by_target <file>...
# Prints a JSON object mapping each target name to its digests, one per platform file.
digests_by_target() {
    jq -s '
        [.[] | to_entries[] | {key, digest: .value["containerimage.digest"]}]
        | group_by(.key) | map({key: .[0].key, value: [.[].digest]}) | from_entries
    ' "$@"
}

# Usage: raw_manifest <repository> <digest>
# Prints the manifest or index stored in the registry as repository@digest.
raw_manifest() {
    "$docker_bin" buildx imagetools inspect --raw "$1@$2"
}

# Usage: read_pushed_manifest <repository> <digest>
# Prints the manifest list this run has just pushed as repository@digest, reading it again after a short, growing delay
# while the registry does not show it yet (BAKE_READ_ATTEMPTS, BAKE_READ_RETRY_DELAY). Only this read retries: the
# per-platform indexes and attestation manifests were pushed by earlier jobs and tested since, so a failed read of
# one of those is a real fault.
read_pushed_manifest() {
    local attempt manifest delay="$read_retry_delay"
    for ((attempt = 1; ; attempt++)); do
        if manifest="$(raw_manifest "$1" "$2")"; then
            printf '%s\n' "$manifest"
            return 0
        fi
        ((attempt < read_attempts)) || return 1
        printf '::warning::Cannot read %s@%s right after pushing it (attempt %d of %d); retrying in %ds.\n' \
            "$1" "$2" "$attempt" "$read_attempts" "$delay" >&2
        sleep "$delay"
        delay=$((delay * 2))
    done
}

# Usage: entries <manifest list JSON>...
# Prints the descriptors of the given manifest lists or indexes together, sorted by digest, as canonical JSON.
entries() {
    printf '%s\n' "$@" | jq -cS -s '[.[].manifests // [] | .[]] | sort_by(.digest)'
}

# Usage: entry_digests <descriptors JSON>
# Prints the digests of a descriptor array, space-separated.
entry_digests() {
    jq -r '[.[].digest] | join(" ")' <<<"$1"
}

# Usage: check_tested_index <target> <repository> <digest> <index JSON>
# Checks that a tested per-platform digest is an index of one platform image and of attestation manifests of that
# image, with an SBOM and a provenance attestation among them. Prints "<os>/<arch> <image digest>".
check_tested_index() {
    local target="$1" repository="$2" digest="$3" index="$4" verdict attestation manifest attestations=''
    local -a fields

    verdict="$(jq -r '
        if (.manifests | type) != "array" then
            "error: it is a single image manifest, not an index with attestations"
        else
            [.manifests[] | select(.platform.os != "unknown")] as $images
            | [.manifests[] | select(.platform.os == "unknown")] as $attestations
            | if ($images | length) != 1 then
                "error: it holds \($images | length) platform images, expected 1"
            elif any($attestations[];
                .annotations["vnd.docker.reference.type"] != "attestation-manifest"
                or .annotations["vnd.docker.reference.digest"] != $images[0].digest) then
                "error: it holds an entry that is not an attestation manifest of its platform image"
            elif ($attestations | length) == 0 then
                "error: it holds no attestation manifest"
            else
                "ok \($images[0].platform.os)/\($images[0].platform.architecture) \($images[0].digest) "
                + ([$attestations[].digest] | join(" "))
            end
        end
    ' <<<"$index")" || die "${target}: tested digest ${digest} is not a valid manifest."
    [[ "$verdict" == ok\ * ]] || die "${target}: tested digest ${digest}: ${verdict#error: }."

    read -r -a fields <<<"${verdict#ok }"
    for attestation in "${fields[@]:2}"; do
        manifest="$(raw_manifest "$repository" "$attestation")" || die "${target}: cannot read ${repository}@${attestation}."
        attestations+="${manifest}"$'\n'
    done
    jq -e -s --arg predicate "$SBOM_PREDICATE" '
        any(.[].layers[]?.annotations["in-toto.io/predicate-type"]; . == $predicate)
    ' <<<"$attestations" >/dev/null ||
        die "${target}: tested digest ${digest} has no SBOM attestation (${SBOM_PREDICATE})."
    jq -e -s --arg prefix "$PROVENANCE_PREDICATE_PREFIX" '
        any(.[].layers[]?.annotations["in-toto.io/predicate-type"]; . != null and startswith($prefix))
    ' <<<"$attestations" >/dev/null ||
        die "${target}: tested digest ${digest} has no provenance attestation (${PROVENANCE_PREDICATE_PREFIX}*)."

    printf '%s %s\n' "${fields[0]}" "${fields[1]}"
}

digests_json="$(digests_by_target "${metadata_files[@]}")"
tested_json="$(digests_by_target "${tested_files[@]}")"

image_json="$(VERSION="$version" "$docker_bin" buildx bake --print image)" || die "bake --print image failed."
rolling_json="$(VERSION='' "$docker_bin" buildx bake --print image)" || die "bake --print image failed."
digest_json="$("$docker_bin" buildx bake --print digest)" || die "bake --print digest failed."

# One line per stable target: name<TAB>repository<TAB>space-separated tags. The repository of the image-* target, from
# its tags, must be the one its digest-* target pushed to.
plan="$(jq -r --argjson rolling "$rolling_json" --argjson digests "$digest_json" \
    --arg frozen_only "$([[ "$rolling" == true ]] && echo false || echo true)" "${BAKE_JQ_REPOSITORY}"'
    .target | to_entries[]
    | select(.value.args.PHP_BASE_TAG == .value.args.PHP_VERSION)
    | .key as $name
    | (.value | repository) as $repository
    | ($digests.target["digest-" + ($name | ltrimstr("image-"))] // {} | repository) as $pushed
    | if $repository == "" or $pushed != $repository then
        error("\($name) names the repository \($repository | tojson), its digest target \($pushed | tojson)")
    else . end
    | (.value.tags // []) as $tags
    | (if $frozen_only == "true" then $tags - ($rolling.target[$name].tags // []) else $tags end) as $publish
    | "\($name)\t\($repository)\t\($publish | join(" "))"
' <<<"$image_json" | sort)" || die "Cannot plan the manifest lists from the bake file."
[[ -n "$plan" ]] || die "No stable image target to publish."

expected_platforms="$(printf '%s\n' "${platforms[@]}" | sort | paste -sd ' ')"

# First pass: validate every target before anything is pushed, so a missing digest never yields a partial release.
targets=()
repositories=()
tag_lines=()
digest_lines=()
image_lines=()
entry_lines=()
while IFS=$'\t' read -r target repository tags; do
    [[ -n "$tags" ]] || die "No tag to publish for ${target}."
    digest_target="digest-${target#image-}"
    mapfile -t digests < <(jq -r --arg t "$digest_target" '.[$t] // [] | unique | .[]' <<<"$digests_json")

    if [[ ${#digests[@]} -ne ${#platforms[@]} ]]; then
        die "${digest_target}: expected ${#platforms[@]} platform digests (${platforms[*]}), found ${#digests[@]}."
    fi
    for digest in "${digests[@]}"; do
        [[ "$digest" =~ ^sha256:[0-9a-f]{64}$ ]] || die "${digest_target}: invalid digest '${digest}'."
    done
    mapfile -t tested < <(jq -r --arg t "$digest_target" '.[$t] // [] | unique | .[]' <<<"$tested_json")
    if [[ "${tested[*]}" != "${digests[*]}" ]]; then
        die "${digest_target}: digests to publish (${digests[*]}) differ from the tested digests (${tested[*]:-none})."
    fi

    # The tested indexes: one image per expected platform, each with its SBOM and provenance attestations.
    indexes=()
    images=()
    found_platforms=()
    for digest in "${digests[@]}"; do
        index="$(raw_manifest "$repository" "$digest")" || die "${digest_target}: cannot read ${repository}@${digest}."
        checked="$(check_tested_index "$digest_target" "$repository" "$digest" "$index")"
        indexes+=("$index")
        found_platforms+=("${checked%% *}")
        images+=("${checked#* }")
    done
    found="$(printf '%s\n' "${found_platforms[@]}" | sort | paste -sd ' ')"
    [[ "$found" == "$expected_platforms" ]] ||
        die "${digest_target}: tested images are for '${found}', expected '${expected_platforms}'."

    targets+=("$target")
    repositories+=("$repository")
    tag_lines+=("$tags")
    digest_lines+=("${digests[*]}")
    image_lines+=("${images[*]}")
    entry_lines+=("$(entries "${indexes[@]}")")
done <<<"$plan"

# Second pass: push every manifest list by digest only; no tag moves here.
summary="## Manifest lists pushed by digest"$'\n\n'"| Target | Manifest list | Tags to move after signing | Platform images |"$'\n'"| --- | --- | --- | --- |"$'\n'
handoff='[]'

for i in "${!targets[@]}"; do
    repository="${repositories[$i]}"
    read -r -a tag_list <<<"${tag_lines[$i]}"
    read -r -a digests <<<"${digest_lines[$i]}"
    read -r -a images <<<"${image_lines[$i]}"
    expected="${entry_lines[$i]}"

    sources=()
    for digest in "${digests[@]}"; do
        sources+=("${repository}@${digest}")
    done

    printf '%s -> %s\n' "${targets[$i]}" "${tag_list[*]}"

    # The manifest list as it would be pushed must hold exactly the entries of the tested indexes, attestations
    # included: an image or an attestation that was not tested is refused. Its content does not depend on the tag.
    planned="$("$docker_bin" buildx imagetools create --dry-run --tag "${tag_list[0]}" "${sources[@]}")" ||
        die "${targets[$i]}: cannot plan the manifest list."
    listed="$(entries "$planned")"
    if [[ "$listed" != "$expected" ]]; then
        die "${targets[$i]}: planned manifest list holds '$(entry_digests "$listed")', the tested indexes hold '$(entry_digests "$expected")' (equal digests mean changed platforms or annotations)."
    fi
    # The dry run prints the bytes it would push, followed by a newline.
    list_digest="sha256:$(printf '%s' "$planned" | sha256sum | cut -d ' ' -f 1)"

    if [[ "$dry_run" == true ]]; then
        printf '%s\n' "$planned"
        printf 'planned %s@%s\n' "$repository" "$list_digest"
        summary+="| \`${targets[$i]}\` | dry run \`${list_digest}\` | $(printf "\`%s\` " "${tag_list[@]}")| $(printf "\`%s\` " "${images[@]}")|"$'\n'
        continue
    fi

    # A reference by digest pushes the list without creating or moving a tag.
    "$docker_bin" buildx imagetools create --tag "${repository}@${list_digest}" "${sources[@]}" ||
        die "${targets[$i]}: cannot push the manifest list ${repository}@${list_digest}."

    # Read the list back by that digest: the content checked is the content that is signed and later tagged.
    published_list="$(read_pushed_manifest "$repository" "$list_digest")" ||
        die "${targets[$i]}: cannot read ${repository}@${list_digest}."
    if [[ "$(jq -cS . <<<"$published_list")" != "$(jq -cS . <<<"$planned")" ]]; then
        die "${targets[$i]}: manifest list ${repository}@${list_digest} differs from the planned one."
    fi

    handoff="$(jq -c --arg target "${targets[$i]}" --arg image "$repository" --arg digest "$list_digest" \
        --arg tags "${tag_lines[$i]}" '. + [{target: $target, image: $image, digest: $digest, tags: ($tags | split(" "))}]' \
        <<<"$handoff")"
    printf 'pushed %s@%s\n' "$repository" "$list_digest"
    summary+="| \`${targets[$i]}\` | \`${list_digest}\` | $(printf "\`%s\` " "${tag_list[@]}")| $(printf "\`%s\` " "${images[@]}")|"$'\n'
done

if [[ "$dry_run" != true ]]; then
    printf 'published=%s\n' "$handoff"
    if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
        printf 'published=%s\n' "$handoff" >>"$GITHUB_OUTPUT"
    fi
fi

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    {
        printf '%s\n' "$summary"
        printf "Version: \`%s\`, rolling tags: \`%s\`, platforms: \`%s\`.\n" "${version:-none}" "$rolling" "${platforms[*]}"
    } >>"$GITHUB_STEP_SUMMARY"
fi
