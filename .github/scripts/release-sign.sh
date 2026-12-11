#!/usr/bin/env bash
# Signs the manifest lists that bake-merge.sh pushed by digest, with cosign keyless signing, then verifies every
# signature against the certificate identity of release-policy.sh, which README.md documents for users. No tag points
# to these lists yet: release-tag.sh moves the tags once the signatures verify.
#
# Usage: .github/scripts/release-sign.sh
#
# The signing certificate comes from Sigstore's Fulcio for the GitHub Actions OIDC token of the running job (the job
# needs `id-token: write`); it names the workflow file and ref, for example
# `https://github.com/<owner>/<repository>/.github/workflows/release.yml@refs/tags/v2.6.0`. The signature is recorded
# in Sigstore's public transparency log and stored in the registry as an artifact referring to the signed digest, in
# the `signatures` package next to the image packages (release-policy.sh; COSIGN_REPOSITORY is set here, whatever the
# caller exports), so the job also needs push access to the registry. Signing a digest again (a re-run) adds a
# signature.
#
# Environment:
#   PUBLISHED          JSON handoff of bake-merge.sh (`published` output): the manifest lists to sign.
#   GITHUB_REPOSITORY  `<owner>/<repository>`, part of the expected certificate identity (GitHub context).
#   COSIGN             cosign executable, default `cosign`.
set -euo pipefail

cosign_bin="${COSIGN:-cosign}"

die() {
    printf '::error::%s\n' "$1" >&2
    exit 1
}

# shellcheck source=.github/scripts/release-policy.sh
source "$(dirname "${BASH_SOURCE[0]}")/release-policy.sh"

: "${PUBLISHED:?PUBLISHED is required}" "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"

lists="$(release_published "$PUBLISHED")" || die "Invalid PUBLISHED handoff; nothing was signed."
mapfile -t references < <(cut -d ' ' -f 1 <<<"$lists" | sort -u)
identity="$(release_identity "$GITHUB_REPOSITORY")"
COSIGN_REPOSITORY="$(release_signature_repository "${references[@]}")" ||
    die "The manifest lists do not share one namespace; nothing was signed."
export COSIGN_REPOSITORY

printf 'Signing %d manifest list(s); signatures go to %s.\n' "${#references[@]}" "$COSIGN_REPOSITORY"
"$cosign_bin" sign --yes "${references[@]}" || die "cosign sign failed."

summary="## Signed manifest lists"$'\n\n'"Certificate identity \`${identity}\`, issuer \`${RELEASE_OIDC_ISSUER}\`,"
summary+=" signatures in \`${COSIGN_REPOSITORY}\`."$'\n\n'
for reference in "${references[@]}"; do
    "$cosign_bin" verify --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$RELEASE_OIDC_ISSUER" \
        "$reference" >/dev/null || die "${reference}: the signature does not verify with the documented identity."
    printf 'signed %s\n' "$reference"
    summary+="- \`${reference}\`"$'\n'
done

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n' "$summary" >>"$GITHUB_STEP_SUMMARY"
fi
