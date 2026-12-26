#!/bin/zsh
# Xcode Cloud runs this right after it clones the repository.
#
# The exercise file and the routine file live on the website (fitness/v1 on bigdoodr.github.io)
# and the app downloads newer copies at launch through the FitnessData package. The copies
# bundled in the app are the offline fallback (first launch with no network, App Review).
# Refreshing them here means every Xcode Cloud build ships whatever the site has, so nobody
# has to copy the files into this repo by hand.
#
# If a download or its check fails, the copy already in the repo is kept and the build goes on:
# an older file is still a working one.

set -u

REPO_ROOT="${CI_PRIMARY_REPOSITORY_PATH:-$(cd "$(dirname "$0")/.." && pwd)}"

# The site takes several minutes to publish a merge, so a build started right after one can be
# served the previous file: never replace the repo's copy with an older revision.
is_older() {
    local new old
    new="$(plutil -extract revision raw -o - -- "$1" 2>/dev/null)" || return 1
    old="$(plutil -extract revision raw -o - -- "$2" 2>/dev/null)" || return 1
    [[ "$new" != "$old" && "$(printf '%s\n' "$new" "$old" | sort -V | head -n 1)" == "$new" ]]
}

refresh_fitness_file() {
    local name="$1" list="$2"
    local url="https://bigdoodr.github.io/fitness/v1/$name"
    local bundled="$REPO_ROOT/ExerciseTimer/fitness-$name"
    local download
    download="$(mktemp "${TMPDIR:-/tmp}/fitness-$name.XXXXXX")"
    if [[ ! -f "$bundled" ]]; then
        echo "warning: fitness-$name not refreshed: $bundled is missing."
    elif ! curl --fail --silent --show-error --location --retry 3 --max-time 60 --output "$download" "$url"; then
        echo "warning: fitness-$name not refreshed: download from $url failed. Keeping the copy in the repo."
    elif ! plutil -convert json -o /dev/null -- "$download" 2>/dev/null; then
        echo "warning: fitness-$name not refreshed: the download is not valid JSON. Keeping the copy in the repo."
    elif ! plutil -extract format json -o /dev/null -- "$download" 2>/dev/null \
        || ! plutil -extract "$list" json -o /dev/null -- "$download" 2>/dev/null; then
        echo "warning: fitness-$name not refreshed: the download has no \"format\" or \"$list\". Keeping the copy in the repo."
    elif is_older "$download" "$bundled"; then
        echo "warning: fitness-$name not refreshed: the site still serves an older revision than the repo has. Keeping the copy in the repo."
    elif cmp -s "$download" "$bundled"; then
        echo "fitness-$name: the repo copy already matches $url."
    else
        cp "$download" "$bundled"
        echo "fitness-$name: replaced the repo copy with $url for this build."
    fi
    rm -f "$download"
}

refresh_fitness_file exercises.json exercises
refresh_fitness_file routines.json routines
exit 0
