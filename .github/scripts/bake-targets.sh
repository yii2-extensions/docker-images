#!/usr/bin/env bash
# shellcheck shell=bash
# Bake target helpers shared by bake-build.sh, bake-test.sh, bake-merge.sh and registry-cleanup.sh.
#
# Usage: source "$(dirname "${BASH_SOURCE[0]}")/bake-targets.sh"
#
# The image repository of a target comes from the bake file of the release being built, never from the workflow: since
# the flavors, every flavor is its own repository (ghcr.io/<owner>/apache, .../fpm, .../cli); a bake file from before
# the flavors has one repository, its IMAGE variable. A digest-* target names it in its output (`name=`), an image-*
# target in its tags.

# jq definition: `repository` of a target object of `docker buildx bake --print`. The output is an object in recent
# buildx versions and a `type=image,name=...` string in older ones.
# shellcheck disable=SC2016,SC2034 # a jq program, read by the scripts that source this file
readonly BAKE_JQ_REPOSITORY='
    def repository:
        ([(.output // [])[]
            | if type == "object" then .name else (split(",")[] | select(startswith("name=")) | .[5:]) end
            | select(. != null and . != "")] | first)
        // ((.tags // [])[0] // "" | sub(":[^:/]*$"; ""));
'

# Usage: bake_cache_repository <apache image repository>
# Prints the repository of the registry build cache: the `buildcache` package next to the image packages, one tag per
# PHP version and platform (`<php>-<arch>`). It is a package of its own so that the image packages list image tags only.
bake_cache_repository() {
    [[ "$1" == */* ]] || return 1
    printf '%s/buildcache\n' "${1%/*}"
}
