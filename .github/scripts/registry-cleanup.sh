#!/usr/bin/env bash
# Lists, and when allowed deletes, the container package versions that no live tag reaches and that are older than
# CLEANUP_MIN_AGE_DAYS, in every image repository the bake file names (bake-targets.sh): one package per flavor, so a
# new flavor is cleaned without editing the workflow, and in the `buildcache` package next to them. The `signatures`
# package, where the release workflow stores the cosign signatures, is not cleaned: its versions carry referrers
# fallback tags only and what they sign lives in other packages, so the signatures of removed digests stay there.
#
# Usage: .github/scripts/registry-cleanup.sh
#
# Kept, whatever their age (the versions a live tag reaches):
#   - every version that carries a tag other than a referrers fallback tag: rolling, frozen (-vX.Y.Z, kept for ever),
#     `latest` and the registry build cache (`<php>-<arch>` in the buildcache package);
#   - everything such a version references by digest, followed to any depth: the platform image and attestation
#     manifests of a manifest list, the entries of a nested index;
#   - the signatures stored next to a kept version (cosign without COSIGN_REPOSITORY): an artifact whose `subject` is
#     kept (cosign v3 bundles as OCI referrers), and the index under its referrers fallback tag `sha256-<hex>` (or the
#     cosign v2 `sha256-<hex>.sig`, `.att`, `.sbom`), which registries without the referrers API (GHCR) use, with what
#     that index references.
# Kept while young: every version updated within CLEANUP_MIN_AGE_DAYS, with everything it reaches the same way, so an
# older manifest that a younger list references stays with that list. The age covers a release being re-run: its lists
# are pushed by digest and tagged only after signing, and its artifacts live one day.
# Deleted: every other version: the previous digests of the rolling tags with their platform manifests, attestations and
# signatures, the per-platform indexes that CI pushes by digest before the merge (the published list copies their
# entries, not the indexes), and superseded build cache manifests.
#
# Fails closed: a package whose versions or manifests cannot all be read, or that has no live tag at all, is left
# untouched and the script exits with 1 at the end. A package the API does not find (not published yet, or not visible
# to the token: GitHub answers 404 to both) is reported with a warning.
#
# Environment:
#   CLEANUP_DRY_RUN       `false` deletes; anything else only lists (default `true`).
#   CLEANUP_MIN_AGE_DAYS  Days a version must be old, counted from its last update, before it may go (default 14).
#   CLEANUP_JOBS          Manifests read in parallel (default 8).
#   CLEANUP_SUMMARY_ROWS  Rows per package in the step summary, which GitHub caps at 1 MiB; the log lists every version
#                         (default 500).
#   CLEANUP_NOW           Current time as epoch seconds, for tests (default: now).
#   GITHUB_REF            Ref of the run; deletion runs from `refs/heads/main` only.
#   GITHUB_STEP_SUMMARY   Markdown summary file, when set.
#   RUNNER_TEMP           Directory for the manifests read (default: the system temporary directory).
#   GH, DOCKER            gh and docker executables (test doubles).
#   IMAGE, NAMESPACE      read by docker-bake.hcl itself.
set -euo pipefail

docker_bin="${DOCKER:-docker}"
gh_bin="${GH:-gh}"
dry_run=true
if [[ "${CLEANUP_DRY_RUN:-true}" == false ]]; then dry_run=false; fi
min_age_days="${CLEANUP_MIN_AGE_DAYS:-14}"
jobs="${CLEANUP_JOBS:-8}"
summary_rows="${CLEANUP_SUMMARY_ROWS:-500}"
now="${CLEANUP_NOW:-$(date +%s)}"

die() {
    printf '::error::%s\n' "$1" >&2
    exit 1
}

# shellcheck source=.github/scripts/bake-targets.sh
source "$(dirname "${BASH_SOURCE[0]}")/bake-targets.sh"

for setting in "CLEANUP_MIN_AGE_DAYS=${min_age_days}" "CLEANUP_JOBS=${jobs}" "CLEANUP_SUMMARY_ROWS=${summary_rows}" \
    "CLEANUP_NOW=${now}"; do
    [[ "${setting#*=}" =~ ^[0-9]+$ ]] || die "${setting%%=*} must be a whole number (got '${setting#*=}')."
done
((jobs > 0)) || die "CLEANUP_JOBS must be at least 1."
if [[ "$dry_run" == false && "${GITHUB_REF:-}" != refs/heads/main ]]; then
    die "Deletion runs from refs/heads/main only; this run is from '${GITHUB_REF:-unknown}'."
fi
cutoff=$((now - min_age_days * 86400))
work="$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/registry-cleanup.XXXXXX")"

readonly DIGEST='^sha256:[0-9a-f]{64}$'
# Tags under which registries without the referrers API keep the referrers of `sha256:<hex>` (OCI referrers tag schema;
# cosign v2 suffixes).
readonly FALLBACK_TAG='^sha256-([0-9a-f]{64})(\.(sig|att|sbom))?$'

bake_json="$("$docker_bin" buildx bake --print image)" || die "bake --print image failed."
mapfile -t repositories < <(jq -r "${BAKE_JQ_REPOSITORY}"'[.target[] | repository] | unique | .[]' <<<"$bake_json")
[[ ${#repositories[@]} -gt 0 ]] || die "The bake file names no image repository."
cache_repository="$(bake_cache_repository "${repositories[0]}")" ||
    die "Cannot derive the build cache repository from '${repositories[0]}'."
if [[ ! " ${repositories[*]} " == *" ${cache_repository} "* ]]; then repositories+=("$cache_repository"); fi

summary="## Registry cleanup ($([[ "$dry_run" == true ]] && echo 'dry run, nothing deleted' || echo 'deleting'))"$'\n\n'
summary+="Versions that no live tag reaches and last updated more than ${min_age_days} days ago."$'\n'
failed=()
# The summary is written however the script ends, so a failed deletion still shows what was listed.
write_summary() {
    if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then printf '%s\n' "$summary" >>"$GITHUB_STEP_SUMMARY"; fi
}
trap write_summary EXIT

# Usage: leave <message>; leaves the current package untouched, reported as an error.
leave() {
    printf '::error::%s: %s\n' "$repository" "$1" >&2
    summary+=$'\n'"### \`${repository}\`"$'\n\n'"Left untouched: $1"$'\n'
    failed+=("$repository")
}

# Usage: fetch <digest>; reads the manifest of <digest> in the current repository into manifests[<digest>], from the
# file the parallel read left or else from the registry, and fails unless it is a JSON object.
fetch() {
    [[ -z "${manifests[$1]+set}" ]] || return 0
    [[ "$1" =~ $DIGEST ]] || return 1
    local file="${dir}/${1#sha256:}.json"
    if ! jq -e 'type == "object"' "$file" >/dev/null 2>&1; then
        "$docker_bin" buildx imagetools inspect --raw "${repository}@$1" >"$file" 2>/dev/null || return 1
        jq -e 'type == "object"' "$file" >/dev/null 2>&1 || return 1
    fi
    manifests[$1]="$(<"$file")"
}

# Usage: references <digest>; prints the digests the fetched manifest of <digest> lists (`manifests` of an index) and
# fails when they are not well-formed digests.
references() {
    jq -r '
        (.manifests // []) | if type == "array" then .[] else error("manifests is not an array") end
        | .digest | if type == "string" and test("^sha256:[0-9a-f]{64}$") then . else error("bad digest") end
    ' <<<"${manifests[$1]}"
}

# Usage: reach <reason> <digest>...; records <reason> in keep[] for the given versions and every version they reach
# that has no reason yet: what they reference by digest, to any depth, and their referrers, under a referrers fallback
# tag or by `subject` (so every version is read).
reach() {
    local reason="$1" digest subject entry list head
    shift
    local -a queue=("$@") children
    while :; do
        # The loop bound is read again on every pass, so the children appended here are visited in this loop.
        for ((head = 0; head < ${#queue[@]}; head++)); do
            digest="${queue[head]}"
            [[ -z "${keep[$digest]:-}" ]] || continue
            keep[$digest]="$reason"
            if ! fetch "$digest" || ! list="$(references "$digest" 2>/dev/null)"; then
                printf '::error::%s: cannot read %s, which is kept (%s).\n' "$repository" "$digest" "$reason" >&2
                broken=true
                continue
            fi
            if [[ -n "$list" ]]; then
                mapfile -t children <<<"$list"
                queue+=("${children[@]}")
            fi
        done
        queue=()
        for entry in "${fallback_rows[@]}"; do
            read -r subject digest <<<"$entry"
            if [[ -n "${keep[$subject]:-}" && -z "${keep[$digest]:-}" ]]; then queue+=("$digest"); fi
        done
        for digest in "${!id_of[@]}"; do
            [[ -z "${keep[$digest]:-}" ]] || continue
            if ! fetch "$digest"; then
                printf '::error::%s: cannot read %s; it might refer to a kept version.\n' "$repository" "$digest" >&2
                broken=true
                keep[$digest]=unreadable
                continue
            fi
            if [[ -z "${subject_of[$digest]+set}" ]]; then
                subject_of[$digest]="$(jq -r '(.subject | objects | .digest // empty) // empty' <<<"${manifests[$digest]}")"
            fi
            subject="${subject_of[$digest]}"
            if [[ -n "$subject" && -n "${keep[$subject]:-}" ]]; then queue+=("$digest"); fi
        done
        ((${#queue[@]} > 0)) || break
    done
}

# Prints a short kind of a manifest for the summary.
kind_of() {
    jq -r '
        if (.manifests | type) == "array" then
            if any(.manifests[]; .annotations["vnd.docker.reference.type"] == "attestation-manifest") then "image index"
            else "index" end
        elif (.config.mediaType // "") == "application/vnd.buildkit.cacheconfig.v0" then "build cache"
        elif (.artifactType // "") | startswith("application/vnd.dev.sigstore") then "signature"
        elif any(.layers[]?; .mediaType == "application/vnd.in-toto+json") then "attestation"
        elif .subject != null then "referrer"
        else "image" end
    ' <<<"$1" 2>/dev/null || printf 'unknown'
}

for repository in "${repositories[@]}"; do
    rest="${repository#*/}"
    owner="${rest%%/*}"
    package="${rest#*/}"
    [[ -n "$owner" && -n "$package" && "$package" != "$rest" ]] || die "Cannot read owner and package from '${repository}'."
    printf '== %s (owner %s, package %s)\n' "$repository" "$owner" "$package"
    dir="${work}/${package//\//_}"
    mkdir -p "$dir"

    if ! owner_type="$("$gh_bin" api "/users/${owner}" --jq .type)"; then
        leave "cannot read the type of the owner ${owner}."
        continue
    fi
    scope=orgs
    if [[ "$owner_type" == User ]]; then scope=users; fi
    endpoint="/${scope}/${owner}/packages/container/${package//\//%2F}/versions"

    if ! versions="$("$gh_bin" api --paginate "${endpoint}?per_page=100" 2>"${dir}/gh.err")"; then
        if grep -q 'HTTP 404' "${dir}/gh.err"; then
            printf '::warning::%s: the API does not find this package: not published yet, or not visible to this token (GitHub answers 404 to both); nothing is cleaned there.\n' "$repository"
            summary+=$'\n'"### \`${repository}\`"$'\n\n'"Not found: not published yet, or not visible to this token."$'\n'
            continue
        fi
        cat "${dir}/gh.err" >&2
        leave "cannot list the package versions."
        continue
    fi
    # One line per version: id<TAB>digest<TAB>last update (epoch)<TAB>tags separated by spaces. Every page is an array.
    if ! table="$(jq -rs '
        add // [] | .[]
        | if (.id | type) == "number" and (.name | type) == "string" and (.name | test("^sha256:[0-9a-f]{64}$"))
            then . else error("unexpected version \(.id)") end
        | [
            (.id | tostring), .name,
            ([.created_at, .updated_at] | map(select(. != null)) | max | fromdateiso8601 | tostring),
            ((.metadata.container.tags // []) | join(" "))
        ]
        | join("\t")
    ' <<<"$versions")"; then
        leave "cannot read the answer of the package versions API."
        continue
    fi

    declare -A id_of=() updated_of=() tags_of=() keep=() manifests=() subject_of=()
    roots=()
    fallback_rows=()
    broken=false
    if [[ -n "$table" ]]; then
        while IFS=$'\t' read -r id digest updated tags; do
            id_of[$digest]="$id"
            updated_of[$digest]="$updated"
            tags_of[$digest]="$tags"
            for tag in $tags; do
                if [[ "$tag" =~ $FALLBACK_TAG ]]; then
                    fallback_rows+=("sha256:${BASH_REMATCH[1]} $digest")
                else
                    roots+=("$digest")
                fi
            done
        done <<<"$table"
    fi
    if [[ ${#roots[@]} -eq 0 ]]; then
        leave "no live tag; nothing is deleted there."
        unset id_of updated_of tags_of keep manifests subject_of
        continue
    fi

    # Every manifest is read once, in parallel; a read that fails here is tried again, alone, when it is needed.
    # shellcheck disable=SC2016 # expanded by the bash that xargs starts
    printf '%s\n' "${!id_of[@]}" | DOCKER_BIN="$docker_bin" REPOSITORY="$repository" DIR="$dir" \
        xargs -r -P "$jobs" -I '{}' bash -c '"$DOCKER_BIN" buildx imagetools inspect --raw "${REPOSITORY}@$1" \
            >"${DIR}/${1#sha256:}.json" 2>/dev/null || :' _ '{}' || :

    reach tag "${roots[@]}"
    young=()
    for digest in "${!id_of[@]}"; do
        if [[ -z "${keep[$digest]:-}" ]] && ((updated_of[$digest] > cutoff)); then young+=("$digest"); fi
    done
    if [[ ${#young[@]} -gt 0 ]]; then reach young "${young[@]}"; fi
    if [[ "$broken" == true ]]; then
        leave "some manifests cannot be read, see the errors above; nothing is deleted there."
        unset id_of updated_of tags_of keep manifests subject_of
        continue
    fi

    tagged=0
    kept_young=0
    candidates=()
    for digest in "${!id_of[@]}"; do
        case "${keep[$digest]:-}" in
            tag) tagged=$((tagged + 1)) ;;
            young) kept_young=$((kept_young + 1)) ;;
            *) candidates+=("$digest") ;;
        esac
    done
    # Parents (indexes, referrers) before what they reference, so nothing that remains points to a deleted version.
    mapfile -t candidates < <(for digest in "${candidates[@]}"; do
        printf '%s %s\n' "$(jq -r 'if (.manifests | type) == "array" or .subject != null then 0 else 1 end' \
            <<<"${manifests[$digest]}")" "$digest"
    done | sort | cut -d ' ' -f 2)

    printf '%s: %d versions, %d reached by a live tag, %d kept as recent, %d to delete\n' "$repository" \
        "${#id_of[@]}" "$tagged" "$kept_young" "${#candidates[@]}"
    summary+=$'\n'"### \`${repository}\`"$'\n\n'"${#id_of[@]} versions: ${tagged} reached by a live tag, ${kept_young}"
    summary+=" updated within ${min_age_days} days or reached by such a version, ${#candidates[@]} to delete."$'\n'
    if [[ ${#candidates[@]} -gt 0 ]]; then
        summary+=$'\n'"| Version | Digest | Kind | Last update | Tags |"$'\n'"| --- | --- | --- | --- | --- |"$'\n'
    fi
    rows=0
    for digest in "${candidates[@]}"; do
        kind="$(kind_of "${manifests[$digest]}")"
        when="$(date -u -d "@${updated_of[$digest]}" +%Y-%m-%d)"
        printf '  %s %s %s %s %s\n' "${id_of[$digest]}" "$digest" "$kind" "$when" "${tags_of[$digest]:-}"
        if ((rows < summary_rows)); then
            summary+="| ${id_of[$digest]} | \`${digest}\` | ${kind} | ${when} | ${tags_of[$digest]:-} |"$'\n'
        fi
        rows=$((rows + 1))
        if [[ "$dry_run" == false ]]; then
            "$gh_bin" api -X DELETE "${endpoint}/${id_of[$digest]}" >/dev/null ||
                die "${repository}: cannot delete version ${id_of[$digest]} (${digest})."
        fi
    done
    if ((rows > summary_rows)); then
        summary+=$'\n'"$((rows - summary_rows)) more in the log of this step."$'\n'
    fi
    unset id_of updated_of tags_of keep manifests subject_of
done

[[ ${#failed[@]} -eq 0 ]] || die "Left untouched, see the errors above: ${failed[*]}."
