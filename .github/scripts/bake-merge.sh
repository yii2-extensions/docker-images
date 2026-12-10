#!/usr/bin/env bash
# Publishes multi-platform manifest lists from per-platform digests, tagging them with the tags of the `image-*` bake
# targets. Experimental PHP versions (PHP_BASE_TAG != PHP_VERSION) are never published.
#
# Only tested digests are published: every digest of a target must be among those that passed the contract tests
# (BAKE_TESTED_DIR, written by `bake-test.sh digest`), and the manifest list must reference exactly those digests,
# checked on the planned list before it is pushed and on the published list after.
#
# Usage: .github/scripts/bake-merge.sh
#
# Environment:
#   BAKE_DIGESTS_DIR  Directory with the bake metadata files written by `bake-build.sh digest`, one per platform.
#   BAKE_TESTED_DIR   Directory with the tested-digest files written by `bake-test.sh digest`, one per platform.
#   BAKE_PLATFORMS    Space-separated platforms every stable target must have (for example `linux/amd64 linux/arm64`).
#   BAKE_ROLLING      `false` publishes only the frozen tags (those that exist only because VERSION is set).
#   BAKE_DRY_RUN      `true` prints the manifest lists without pushing them.
#   IMAGE, VERSION are read by docker-bake.hcl itself.
set -euo pipefail

docker_bin="${DOCKER:-docker}"

die() {
    printf '::error::%s\n' "$1" >&2
    exit 1
}

: "${IMAGE:?IMAGE is required}" "${BAKE_DIGESTS_DIR:?BAKE_DIGESTS_DIR is required}"
: "${BAKE_TESTED_DIR:?BAKE_TESTED_DIR is required}"
: "${BAKE_PLATFORMS:?BAKE_PLATFORMS is required}"
read -r -a platforms <<<"$BAKE_PLATFORMS"
rolling="${BAKE_ROLLING:-true}"
dry_run="${BAKE_DRY_RUN:-false}"
version="${VERSION:-}"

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

# Usage: listed_digests <manifest list JSON>
# Prints the platform manifest digests of a manifest list, sorted and space-separated (attestations excluded).
listed_digests() {
    jq -r '[.manifests[]? | select(.platform.os != "unknown") | .digest] | sort | join(" ")' <<<"$1"
}

# Usage: listed_platforms <manifest list JSON>
# Prints the platforms of a manifest list, sorted and space-separated (attestations excluded).
listed_platforms() {
    jq -r '[.manifests[]?.platform | select(.os != "unknown") | "\(.os)/\(.architecture)"] | sort | join(" ")' <<<"$1"
}

digests_json="$(digests_by_target "${metadata_files[@]}")"
tested_json="$(digests_by_target "${tested_files[@]}")"

image_json="$(VERSION="$version" "$docker_bin" buildx bake --print image)" || die "bake --print image failed."
rolling_json="$(VERSION='' "$docker_bin" buildx bake --print image)" || die "bake --print image failed."

# One line per stable target: name<TAB>space-separated tags.
plan="$(jq -r --argjson rolling "$rolling_json" --arg frozen_only "$([[ "$rolling" == true ]] && echo false || echo true)" '
    .target | to_entries[]
    | select(.value.args.PHP_BASE_TAG == .value.args.PHP_VERSION)
    | .key as $name
    | (.value.tags // []) as $tags
    | (if $frozen_only == "true" then $tags - ($rolling.target[$name].tags // []) else $tags end) as $publish
    | "\($name)\t\($publish | join(" "))"
' <<<"$image_json" | sort)"
[[ -n "$plan" ]] || die "No stable image target to publish."

# First pass: validate every target before anything is pushed, so a missing digest never yields a partial release.
targets=()
tag_lines=()
digest_lines=()
while IFS=$'\t' read -r target tags; do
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

    targets+=("$target")
    tag_lines+=("$tags")
    digest_lines+=("${digests[*]}")
done <<<"$plan"

# Second pass: publish.
expected="$(printf '%s\n' "${platforms[@]}" | sort | paste -sd ' ')"
summary="## Published images"$'\n\n'"| Target | Tags | Digests |"$'\n'"| --- | --- | --- |"$'\n'

for i in "${!targets[@]}"; do
    read -r -a tag_list <<<"${tag_lines[$i]}"
    read -r -a digests <<<"${digest_lines[$i]}"

    args=(buildx imagetools create)
    for tag in "${tag_list[@]}"; do
        args+=(--tag "$tag")
    done
    for digest in "${digests[@]}"; do
        args+=("${IMAGE}@${digest}")
    done

    printf '%s -> %s\n' "${targets[$i]}" "${tag_list[*]}"

    # The manifest list as it would be pushed must reference exactly the tested digests.
    planned="$("$docker_bin" "${args[@]}" --dry-run)" || die "${targets[$i]}: cannot plan the manifest list."
    listed="$(listed_digests "$planned")"
    [[ "$listed" == "${digest_lines[$i]}" ]] ||
        die "${targets[$i]}: planned manifest list references '${listed}', tested '${digest_lines[$i]}'."

    if [[ "$dry_run" == true ]]; then
        printf '%s\n' "$planned"
    else
        "$docker_bin" "${args[@]}"
        published_list="$("$docker_bin" buildx imagetools inspect --raw "${tag_list[0]}")"
        published="$(listed_platforms "$published_list")"
        [[ "$published" == "$expected" ]] || die "${tag_list[0]}: platforms '${published}', expected '${expected}'."
        listed="$(listed_digests "$published_list")"
        [[ "$listed" == "${digest_lines[$i]}" ]] ||
            die "${tag_list[0]}: published manifest list references '${listed}', tested '${digest_lines[$i]}'."
    fi

    summary+="| \`${targets[$i]}\` | $(printf "\`%s\` " "${tag_list[@]}")| $(printf "\`%s\` " "${digests[@]}")|"$'\n'
done

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    {
        printf '%s\n' "$summary"
        printf "Version: \`%s\`, rolling tags: \`%s\`, platforms: \`%s\`.\n" "${version:-none}" "$rolling" "${platforms[*]}"
    } >>"$GITHUB_STEP_SUMMARY"
fi
