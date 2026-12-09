#!/bin/bash
# List the Postfix builds the policy calls for that gh-pages does not have yet.
#
#   build/watch.sh > candidates.json
#
# Prints a JSON list, one entry per build and architecture, and explains its
# choices on stderr. Needs curl, jq, and gh with GITHUB_REPOSITORY set.
#
# The policy (policy.json): the newest series_count Postfix release series that
# Fedora has a spec for, no older than oldest_series and not in exclude_series.
# Only the newest release of each series is built. The spec comes from the
# newest Fedora branch that carries the series.

set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
POLICY=${POLICY:-$HERE/../policy.json}
: "${GITHUB_REPOSITORY:?}"
# ftp.porcupine.org is the release origin; mirrors lag. Only the FTP tree
# answers a directory listing.
MIRRORS=${POSTFIX_MIRRORS:-ftp://ftp.porcupine.org/mirrors/postfix-release}
API=https://src.fedoraproject.org/api/0/rpms/postfix/git/branches
DISTGIT=https://src.fedoraproject.org/rpms/postfix/raw

log() { echo "$*" >&2; }
get() { curl -fsSL --retry 5 --retry-delay 5 --retry-all-errors "$@"; }
series() { printf '%s\n' "$1" | cut -d. -f1,2; }
# True when $1 >= $2, comparing as versions.
at_least() { [ "$(printf '%s\n%s\n' "$1" "$2" | sort -V | head -1)" = "$2" ]; }

OLDEST=$(jq -r .oldest_series "$POLICY")
COUNT=$(jq -r .series_count "$POLICY")
EXCLUDED=$(jq -r '.exclude_series[]' "$POLICY")

releases=''
for m in $MIRRORS; do
    listing=$(get "$m/official/" 2>/dev/null) || { log "$m: no listing"; continue; }
    releases=$(printf '%s\n' "$listing" \
        | grep -oE 'postfix-[0-9]+\.[0-9]+\.[0-9]+\.tar\.gz' \
        | sed -e 's/^postfix-//' -e 's/\.tar\.gz$//' | sort -V -u)
    [ -n "$releases" ] && { log "release list from $m"; break; }
done
[ -n "$releases" ] || { log "no source served a release listing"; exit 1; }

# The newest Fedora branch carrying each series, and its version-release.
branches=$(get "$API" | jq -r '.branches[]' | grep -E '^f[0-9]+$' | sed 's/^f//' | sort -rn | sed 's/^/f/')
declare -A spec_branch spec_version
for b in rawhide $branches; do
    spec=$(get "$DISTGIT/$b/f/postfix.spec" 2>/dev/null) || continue
    bv=$(printf '%s\n' "$spec" | sed -n 's/^Version:[[:space:]]*//p' | head -1)
    br=$(printf '%s\n' "$spec" | sed -n 's/^Release:[[:space:]]*\([0-9]\{1,\}\).*/\1/p' | head -1)
    [ -n "$bv" ] || continue
    s=$(series "$bv")
    log "Fedora $b: $bv-$br"
    if [ -z "${spec_branch[$s]:-}" ]; then
        spec_branch[$s]=$b
        spec_version[$s]=$bv-$br
    fi
    # Older branches only carry older series.
    at_least "$s" "$OLDEST" || break
done

selected=()
for s in $(printf '%s\n' "$releases" | cut -d. -f1,2 | sort -V -u -r); do
    at_least "$s" "$OLDEST" || continue
    if printf '%s\n' "$EXCLUDED" | grep -qx "$s"; then
        log "series $s: excluded by policy.json"
        continue
    fi
    if [ -z "${spec_branch[$s]:-}" ]; then
        log "series $s: released, but Fedora has no spec for it yet"
        continue
    fi
    if [ "${#selected[@]}" -ge "$COUNT" ]; then
        log "series $s: not built, policy builds the newest $COUNT series"
        continue
    fi
    selected+=("$s")
done
log "series to build: ${selected[*]:-none}"

candidates='[]'
for s in "${selected[@]}"; do
    v=$(printf '%s\n' "$releases" | grep "^$s\." | sort -V | tail -1)
    b=${spec_branch[$s]}
    # Fedora's release number when it packaged this exact version; 1 otherwise.
    sv=${spec_version[$s]}
    if [ "${sv%-*}" = "$v" ]; then r=${sv##*-}; else r=1; fi

    for d in $(jq -r '.distros | to_entries[] | select(.value.build) | .key' "$POLICY"); do
        # gh-pages itself, not the site: the site sits behind a CDN and lags.
        names=$(gh api "repos/$GITHUB_REPOSITORY/contents/$d/$s/x86_64?ref=gh-pages" \
                  --jq '.[].name' 2>/dev/null || true)
        if printf '%s\n' "$names" | grep -qE "^postfix-$v-$r(\.[^-]+)?\.x86_64\.rpm\$"; then
            log "$d: $v-$r already published"
            continue
        fi
        log "$d: BUILD $v-$r from Fedora $b"
        image=$(jq -r --arg d "$d" '.distros[$d].image' "$POLICY")
        candidates=$(printf '%s' "$candidates" | jq -c \
            --arg distro "$d" --arg image "$image" --arg version "$v" --arg release "$r" \
            --arg branch "$b" --arg series "$s" \
            '. + [{distro: $distro, image: $image, version: $version, release: $release, branch: $branch, series: $series}]')
    done
done

printf '%s' "$candidates" | jq -c --argjson runners "$(jq -c .runners "$POLICY")" '[ .[] as $c
    | ($runners | to_entries[])
    | $c + {arch: .key, runner: .value} ]'
