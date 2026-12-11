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
# caller exports), so the job also needs push access to the registry.
#
# Each list is signed by its own cosign call, tried again after a failure: one refused write to the transparency log
# or to the registry then costs one list a retry, not the whole job. A list whose signature already verifies is not
# signed again, so a job run again goes on where the earlier one stopped and adds no second signature.
#
# Environment:
#   PUBLISHED          JSON handoff of bake-merge.sh (`published` output): the manifest lists to sign.
#   GITHUB_REPOSITORY  `<owner>/<repository>`, part of the expected certificate identity (GitHub context).
#   COSIGN             cosign executable, default `cosign`.
#   RELEASE_SIGN_ATTEMPTS     Attempts to sign one list, default 4.
#   RELEASE_SIGN_RETRY_DELAY  Seconds before the first retry, doubled for each further retry, default 10.
set -euo pipefail

cosign_bin="${COSIGN:-cosign}"
attempts="${RELEASE_SIGN_ATTEMPTS:-4}"
retry_delay="${RELEASE_SIGN_RETRY_DELAY:-10}"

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

[[ "$attempts" =~ ^[1-9][0-9]*$ ]] || die "RELEASE_SIGN_ATTEMPTS must be a positive integer (got '${attempts}')."
[[ "$retry_delay" =~ ^[0-9]+$ ]] ||
    die "RELEASE_SIGN_RETRY_DELAY must be a non-negative integer (got '${retry_delay}')."

# Usage: verified <reference>; succeeds when the list carries a signature of the documented identity.
verified() {
    "$cosign_bin" verify --certificate-identity-regexp "$identity" --certificate-oidc-issuer "$RELEASE_OIDC_ISSUER" \
        "$1" >/dev/null 2>&1
}

# Usage: sign <reference>; signs one list, trying again after a failure, and fails once the attempts are used up.
sign() {
    local reference="$1" attempt delay="$retry_delay"
    for ((attempt = 1; ; attempt++)); do
        if "$cosign_bin" sign --yes "$reference"; then
            return 0
        fi
        ((attempt < attempts)) || return 1
        printf '::warning::Signing %s failed (attempt %d of %d); retrying in %ds.\n' "$reference" "$attempt" \
            "$attempts" "$delay"
        sleep "$delay"
        delay=$((delay * 2))
    done
}

printf 'Signing %d manifest list(s); signatures go to %s.\n' "${#references[@]}" "$COSIGN_REPOSITORY"

summary="## Signed manifest lists"$'\n\n'"Certificate identity \`${identity}\`, issuer \`${RELEASE_OIDC_ISSUER}\`,"
summary+=" signatures in \`${COSIGN_REPOSITORY}\`."$'\n\n'
for reference in "${references[@]}"; do
    if verified "$reference"; then
        printf 'already signed %s\n' "$reference"
        summary+="- \`${reference}\` (signed by an earlier run)"$'\n'
        continue
    fi
    sign "$reference" ||
        die "${reference}: cosign sign failed after ${attempts} attempt(s); the lists after it are not signed."
    verified "$reference" || die "${reference}: the signature does not verify with the documented identity."
    printf 'signed %s\n' "$reference"
    summary+="- \`${reference}\`"$'\n'
done

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    printf '%s\n' "$summary" >>"$GITHUB_STEP_SUMMARY"
fi
