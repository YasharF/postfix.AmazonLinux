#!/bin/bash
# Compare the distributions in policy.json with Amazon Linux's release dates,
# and say when the build policy calls for an operator to change policy.json.
#
#   build/policy-check.sh
#
# The policy: a new Amazon Linux release is built for once it is released, and
# the one before it keeps being built for at least a year after that. This
# only reports; changing policy.json is left to the operator. Prints Markdown
# for the job summary, and ::warning:: lines GitHub shows on the run.
#
# Never fails the run: a broken date source must not stop the builds.

set -uo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
POLICY=${POLICY:-$HERE/../policy.json}
API=https://endoflife.date/api/v1/products/amazon-linux
TODAY=$(date -u +%F)
# YYYYMMDD, so dates compare as numbers.
num() { echo "${1//-/}"; }

warn() { echo "::warning::$*"; echo "- **$***"; }

echo "### Amazon Linux build policy"
echo

if ! data=$(curl -fsSL --retry 3 --retry-delay 5 "$API" 2>/dev/null); then
    warn "could not read Amazon Linux release dates from $API"
    exit 0
fi

# Releases named by year (2023, 2027, ...) with a release date.
releases=$(printf '%s' "$data" | jq -r '.result.releases[]
    | select(.name | test("^20[0-9]{2}$")) | select(.releaseDate != null)
    | "\(.name) \(.releaseDate) \(.eolFrom // "-")"' | sort)
newest=$(printf '%s\n' "$releases" | sort -k2 | tail -1)
newest_name=${newest%% *}
newest_date=$(printf '%s\n' "$newest" | awk '{print $2}')

echo "| Distribution | Released | Supported until | Built here | Note |"
echo "|---|---|---|---|---|"
notes=()
for d in $(jq -r '.distros | keys[]' "$POLICY"); do
    cycle=$(jq -r --arg d "$d" '.distros[$d].eol_cycle' "$POLICY")
    build=$(jq -r --arg d "$d" '.distros[$d].build' "$POLICY")
    line=$(printf '%s\n' "$releases" | awk -v c="$cycle" '$1 == c')
    released=$(printf '%s\n' "$line" | awk '{print $2}')
    eol=$(printf '%s\n' "$line" | awk '{print $3}')
    note=''
    if [ -z "$released" ]; then
        released='not yet (preview)'
        eol='-'
    elif [ "$build" = true ] && [ "$cycle" != "$newest_name" ]; then
        until=$(date -u -d "$newest_date + 1 year" +%F)
        if [ "$(num "$TODAY")" -gt "$(num "$until")" ]; then
            note="Amazon Linux $newest_name was released on $newest_date. The policy allows dropping $d since $until: set build to false in policy.json when ready"
            notes+=("$note")
        else
            note="built until at least $until"
        fi
    fi
    if [ "$build" = true ] && [ "$eol" != '-' ] && [ "$(num "$TODAY")" -gt "$(num "$eol")" ]; then
        note="$d reached end of support on $eol: set build to false in policy.json"
        notes+=("$note")
    fi
    echo "| $d | $released | $eol | $build | $note |"
done
echo

for c in $(printf '%s\n' "$releases" | awk '{print $1}'); do
    [ "$c" -ge 2023 ] || continue
    if ! jq -e --arg c "$c" '[.distros[].eol_cycle] | index($c)' "$POLICY" >/dev/null; then
        notes+=("Amazon Linux $c was released on $(printf '%s\n' "$releases" | awk -v c="$c" '$1 == c {print $2}') and is not in policy.json")
    fi
done

for n in "${notes[@]}"; do
    warn "$n"
done
[ ${#notes[@]} -gt 0 ] || echo "Nothing for the operator to change."
exit 0
