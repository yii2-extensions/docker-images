#!/usr/bin/env bash
# Signs the published manifest lists by digest with cosign keyless signing, then verifies every signature against the
# certificate identity that README.md documents for users.
#
# Usage: .github/scripts/release-sign.sh
#
# The signing certificate comes from Sigstore's Fulcio for the GitHub Actions OIDC token of the running job (the job
# needs `id-token: write`); it names the workflow file and ref, for example
# `https://github.com/<owner>/<repository>/.github/workflows/release.yml@refs/tags/v2.6.0`. The signature is recorded
# in Sigstore's public transparency log and stored in the registry as an artifact referring to the signed digest, so
# the job also needs push access to the registry. Signing a digest the release has already signed adds a signature.
#
# Environment:
#   PUBLISHED          Space-separated `IMAGE@sha256:...` references to sign (the `published` output of bake-merge.sh).
#   GITHUB_REPOSITORY  `<owner>/<repository>`, part of the expected certificate identity (GitHub context).
#   COSIGN             cosign executable, default `cosign`.
set -euo pipefail

readonly OIDC_ISSUER='https://token.actions.githubusercontent.com'

cosign_bin="${COSIGN:-cosign}"

die() {
    printf '::error::%s\n' "$1" >&2
    exit 1
}

: "${PUBLISHED:?PUBLISHED is required}" "${GITHUB_REPOSITORY:?GITHUB_REPOSITORY is required}"

read -r -a listed <<<"$PUBLISHED"
[[ ${#listed[@]} -gt 0 ]] || die "Nothing to sign: PUBLISHED is empty."
mapfile -t references < <(printf '%s\n' "${listed[@]}" | sort -u)
for reference in "${references[@]}"; do
    [[ "$reference" =~ ^[a-z0-9][a-z0-9._/:-]*@sha256:[0-9a-f]{64}$ ]] || die "Not a digest reference: '${reference}'."
done

# The release workflow of this repository, run on `main` (weekly and manual rebuilds) or on a release tag.
repository_pattern="${GITHUB_REPOSITORY//./\\.}"
identity="^https://github\\.com/${repository_pattern}/\\.github/workflows/release\\.yml@refs/(heads/main|tags/v[0-9]+\\.[0-9]+\\.[0-9]+)$"

printf 'Signing %d manifest list(s).\n' "${#references[@]}"
"$cosign_bin" sign --yes "${references[@]}" || die "cosign sign failed."

summary="## Signed manifest lists"$'\n\n'"Certificate identity \`${identity}\`, issuer \`${OIDC_ISSUER}\`."$'\n\n'
for reference in "${references[@]}"; do
    "$cosign_bin" verify --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$OIDC_ISSUER" \
        "$reference" >/dev/null || die "${reference}: the signature does not verify with the documented identity."
    printf 'signed %s\n' "$reference"
    summary+="- \`${reference}\`"$'\n'
done

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n' "$summary" >>"$GITHUB_STEP_SUMMARY"
fi
