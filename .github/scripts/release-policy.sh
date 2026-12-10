#!/usr/bin/env bash
# shellcheck shell=bash
# Release signing policy shared by release-resolve.sh, release-sign.sh and release-tag.sh, so the ref a release may
# run from and the certificate identity its signatures are verified against cannot drift apart.
#
# Usage: source "$(dirname "${BASH_SOURCE[0]}")/release-policy.sh"
#
# A release runs from `main` (weekly and manual rebuilds) or from a `vX.Y.Z` tag (tag pushes). Keyless signing puts
# that ref into the certificate (`.../.github/workflows/release.yml@<ref>`), and README.md "Verify an image" documents
# the same pattern for users.

# Refs the release workflow may run from, as an RE2 and POSIX extended regular expression without anchors.
readonly RELEASE_REFS='refs/(heads/main|tags/v[0-9]+\.[0-9]+\.[0-9]+)'

# OIDC issuer of GitHub Actions tokens, as recorded in the signing certificate (used by the scripts sourcing this file).
# shellcheck disable=SC2034
readonly RELEASE_OIDC_ISSUER='https://token.actions.githubusercontent.com'

# Usage: release_ref_allowed <ref>
# Succeeds when the release workflow may run from the ref (for example `refs/heads/main`).
release_ref_allowed() {
    [[ "$1" =~ ^${RELEASE_REFS}$ ]]
}

# Usage: release_identity <owner/repository>
# Prints the anchored certificate identity regexp of the release workflow of the repository.
release_identity() {
    printf '^https://github\\.com/%s/\\.github/workflows/release\\.yml@%s$\n' "${1//./\\.}" "$RELEASE_REFS"
}

# Usage: release_published <JSON>
# Validates the `published` handoff of bake-merge.sh (a JSON array of `{target, image, digest, tags}`) and prints one
# line per manifest list: `<image>@<digest> <tag>...`. Every tag must belong to the image's repository. Fails with a
# message on standard error when the handoff is empty or malformed.
release_published() {
    jq -er '
        if type != "array" or length == 0 then error("no manifest list") else .[] end
        | .image as $image
        | if ($image | type) != "string" or ($image | test("^[a-z0-9][a-z0-9._/:-]*$") | not) then
            error("invalid image \($image | tojson)")
        elif (.digest | type) != "string" or (.digest | test("^sha256:[0-9a-f]{64}$") | not) then
            error("invalid digest \(.digest | tojson) for \($image)")
        elif (.tags | type) != "array" or (.tags | length) == 0 then
            error("no tag for \($image)@\(.digest)")
        elif any(.tags[]; type != "string" or (startswith($image + ":") | not)
                or ((.[($image | length) + 1:]) | test("^[A-Za-z0-9_][A-Za-z0-9._-]{0,127}$") | not)) then
            error("a tag of \($image)@\(.digest) is not a tag of \($image)")
        else
            "\($image)@\(.digest) \(.tags | join(" "))"
        end
    ' <<<"$1"
}
