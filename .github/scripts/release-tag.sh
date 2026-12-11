#!/usr/bin/env bash
# Moves the release tags to the manifest lists that bake-merge.sh pushed by digest, once every list's signature
# verifies against the certificate identity of release-policy.sh. A tag therefore never points to an unsigned list.
#
# Usage: .github/scripts/release-tag.sh
#
# Every signature is verified before the first tag moves, in the `signatures` package where release-sign.sh stored it
# (release-policy.sh; COSIGN_REPOSITORY is set here, whatever the caller exports), first with the credentials of the
# job and then without any, as a user verifies: GHCR creates a package private, so the first release that creates the
# `signatures` package stops here until a maintainer makes it public and runs this job again. Without that check the
# tags would move to lists that nobody outside can verify. The check covers the signature package only: for a digest,
# cosign does not read the image package, which a maintainer makes public when a flavor is first published.
#
# A tag is set with `imagetools create` from the list's digest, which copies the list unchanged: the planned list must
# have that same digest before it is pushed, and every tag must point to it after. Running it again (a re-run) sets the
# tags to the same digests.
#
# Environment:
#   PUBLISHED          JSON handoff of bake-merge.sh (`published` output): the manifest lists and their tags.
#   GITHUB_REPOSITORY  `<owner>/<repository>`, part of the expected certificate identity (GitHub context).
#   COSIGN             cosign executable, default `cosign`.
set -euo pipefail

docker_bin="${DOCKER:-docker}"
cosign_bin="${COSIGN:-cosign}"

die() {
    printf '::error::%s\n' "$1" >&2
    exit 1
}

# shellcheck source=.github/scripts/release-policy.sh
source "$(dirname "${BASH_SOURCE[0]}")/release-policy.sh"

: "${PUBLISHED:?PUBLISHED is required}" "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"

lists="$(release_published "$PUBLISHED")" || die "Invalid PUBLISHED handoff; no tag was moved."
mapfile -t entries <<<"$lists"
identity="$(release_identity "$GITHUB_REPOSITORY")"

# First pass: every list must carry a valid signature before any tag moves, and a user without credentials must be
# able to verify it.
mapfile -t references < <(cut -d ' ' -f 1 <<<"$lists" | sort -u)
COSIGN_REPOSITORY="$(release_signature_repository "${references[@]}")" ||
    die "The manifest lists do not share one namespace; no tag was moved."
export COSIGN_REPOSITORY
anonymous="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/release-tag.XXXXXX")"
trap 'rm -rf "$anonymous"' EXIT
for reference in "${references[@]}"; do
    "$cosign_bin" verify --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$RELEASE_OIDC_ISSUER" \
        "$reference" >/dev/null || die "${reference} has no valid signature; no tag was moved."
    # An empty Docker configuration and no token: the registry sees an anonymous client.
    env -u GITHUB_TOKEN -u GH_TOKEN DOCKER_CONFIG="$anonymous" "$cosign_bin" verify \
        --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$RELEASE_OIDC_ISSUER" \
        "$reference" >/dev/null || {
        message="${reference}: the signature verifies with the credentials of the job but not without any."
        die "${message} Make the package ${COSIGN_REPOSITORY} public, then run this job again; no tag was moved."
    }
done

# Second pass: move the tags.
summary="## Published tags"$'\n\n'"| Manifest list | Tags |"$'\n'"| --- | --- |"$'\n'
for entry in "${entries[@]}"; do
    read -r reference tags <<<"$entry"
    read -r -a tag_list <<<"$tags"
    digest="${reference##*@}"

    args=(buildx imagetools create)
    for tag in "${tag_list[@]}"; do
        args+=(--tag "$tag")
    done
    args+=("$reference")

    # The tag must receive the signed list itself, not a new list built from it.
    planned="$("$docker_bin" "${args[@]}" --dry-run)" || die "${reference}: cannot plan the tags."
    planned_digest="sha256:$(printf '%s' "$planned" | sha256sum | cut -d ' ' -f 1)"
    [[ "$planned_digest" == "$digest" ]] ||
        die "${reference}: tagging would publish ${planned_digest} instead; no tag of this list was moved."

    "$docker_bin" "${args[@]}" || die "${reference}: cannot move the tags ${tag_list[*]}."
    for tag in "${tag_list[@]}"; do
        tag_digest="$("$docker_bin" buildx imagetools inspect --format '{{.Manifest.Digest}}' "$tag")" ||
            die "${tag}: cannot read the tag back."
        [[ "$tag_digest" == "$digest" ]] || die "${tag}: points to '${tag_digest}', expected ${digest}."
    done

    printf 'tagged %s -> %s\n' "$reference" "${tag_list[*]}"
    summary+="| \`${reference}\` | $(printf "\`%s\` " "${tag_list[@]}")|"$'\n'
done

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n' "$summary" >>"$GITHUB_STEP_SUMMARY"
fi
