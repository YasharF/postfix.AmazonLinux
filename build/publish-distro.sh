#!/bin/bash
# Add one distribution's verified RPMs to the dnf repositories in a gh-pages
# checkout, sign them, and install from the result before anything is pushed.
#
#   build/publish-distro.sh <distro> <incoming dir> <site dir> <build run id>
#
# <incoming dir> holds <series>/<arch>/*.rpm. Runs on the GitHub runner, which
# has docker. The distribution's signing key comes from the environment, as
# <DISTRO>_SIGNING_KEY and <DISTRO>_SIGNING_PASSPHRASE (AL2027_SIGNING_KEY, ...).
#
# On success it commits to the site checkout, and prints one JSON line per
# series and architecture it changed, for the check after the upload. It
# commits nothing when nothing was new. On failure it leaves the checkout
# dirty; the caller resets it.

set -euo pipefail

SRC=$(cd "$(dirname "$0")/.." && pwd)
usage='usage: publish-distro.sh <distro> <incoming dir> <site dir> <build run id>'
DISTRO=${1:?$usage}
IN=$(cd "${2:?$usage}" && pwd)
SITE=$(cd "${3:?$usage}" && pwd)
RUN_ID=${4:?$usage}

POLICY=$SRC/policy.json
pol() { jq -r --arg d "$DISTRO" "$1" "$POLICY"; }
PKG=$(jq -r .package "$POLICY")
TITLE=$(jq -r .title "$POLICY")
IMAGE=$(pol '.distros[$d].image')
SIGNER=$(pol '.distros[$d].signer')
REPO_GPGCHECK=$(pol '.distros[$d].repo_gpgcheck')
AL=${DISTRO#al}
KEYFILE=RPM-GPG-KEY-yasharf-$DISTRO

: "${GITHUB_REPOSITORY:?}"
OWNER=${GITHUB_REPOSITORY%%/*}
REPO_NAME=${GITHUB_REPOSITORY#*/}
SITE_URL=https://${OWNER,,}.github.io/$REPO_NAME

log() { echo "$*" >&2; }

[ "$IMAGE" != null ] || { log "$DISTRO is not in policy.json"; exit 1; }
[ -s "$SRC/$KEYFILE" ] || { log "$KEYFILE is not committed; $DISTRO can't be published"; exit 1; }
up=${DISTRO^^}
key_var=${up}_SIGNING_KEY
pass_var=${up}_SIGNING_PASSPHRASE
[ -n "${!key_var:-}" ] || { log "the $key_var secret is not set; $DISTRO is never published unsigned"; exit 1; }
[ -n "${!pass_var:-}" ] || { log "the $pass_var secret is not set"; exit 1; }
export SIGNING_KEY=${!key_var}
export SIGNING_PASSPHRASE=${!pass_var}

# Signed in the distribution's own container, before anything reaches the
# site. -e with no value keeps the key off the command line.
docker run --rm -v "$SRC:/src:ro" -v "$IN:/in" \
    -e SIGNING_KEY -e SIGNING_PASSPHRASE \
    "$IMAGE" /src/build/sign.sh "$SIGNER" "/src/$KEYFILE" rpms /in >&2
sudo chown -R "$(id -u):$(id -g)" "$IN"

# Never replace a published file. Rebuilding a release gives the same file
# name, and hosts may already have that copy.
new=0
touched=()
for sdir in "$IN"/*/; do
    series=$(basename "$sdir")
    for adir in "$sdir"*/; do
        arch=$(basename "$adir")
        dest=$SITE/$DISTRO/$series/$arch
        mkdir -p "$dest"
        for f in "$adir"*.rpm; do
            base=$(basename "$f")
            if [ -e "$dest/$base" ]; then
                log "already published: $DISTRO/$series/$arch/$base"
                continue
            fi
            cp "$f" "$dest/$base"
            new=$((new + 1))
            case " ${touched[*]} " in
                *" $series/$arch "*) ;;
                *) touched+=("$series/$arch") ;;
            esac
        done
    done
done
log "$DISTRO: added $new package(s)"
[ "$new" -gt 0 ] || exit 0

cp "$SRC/$KEYFILE" "$SITE/$KEYFILE"
touch "$SITE/.nojekyll"

# One .repo per series, so a host is never moved onto a new series.
for d in "$SITE/$DISTRO"/*/; do
    series=$(basename "$d")
    sed -e "s|@PKG@|$PKG|g" -e "s|@TITLE@|$TITLE|g" -e "s|@DISTRO@|$DISTRO|g" \
        -e "s|@AL@|$AL|g" -e "s|@SERIES@|$series|g" -e "s|@URL@|$SITE_URL|g" \
        -e "s|@REPO_GPGCHECK@|$REPO_GPGCHECK|g" \
        "$SRC/repo.in" > "$SITE/$PKG-$DISTRO-$series.repo"
done

# createrepo_c from the distribution itself. --update reuses the metadata of
# packages already there.
trees=()
for t in "${touched[@]}"; do trees+=("$DISTRO/$t"); done
docker run --rm -v "$SITE:/site" -w /site "$IMAGE" \
    bash -c 'dnf -y -q install createrepo_c && for t in "$@"; do createrepo_c --update "$t"; done' \
    _ "${trees[@]}" >&2
sudo chown -R "$(id -u):$(id -g)" "$SITE"

# repomd.xml is what repo_gpgcheck checks. Signed even where the .repo file
# turns repo_gpgcheck off, so turning it on later needs no re-publish.
mds=()
for t in "${trees[@]}"; do mds+=("/site/$t/repodata/repomd.xml"); done
docker run --rm -v "$SRC:/src:ro" -v "$SITE:/site" \
    -e SIGNING_KEY -e SIGNING_PASSPHRASE \
    "$IMAGE" /src/build/sign.sh "$SIGNER" "/src/$KEYFILE" repomd "${mds[@]}" >&2
sudo chown -R "$(id -u):$(id -g)" "$SITE"

# The newest base package in a tree, as version-release.
newest() {
    find "$SITE/$DISTRO/$1" -maxdepth 1 -name "$PKG-[0-9]*.rpm" -printf '%f\n' \
        | sed -E "s/^$PKG-([0-9][^-]*-[^-]+)\.[^.]+\.rpm$/\1/" \
        | sed -E 's/\.(amzn[0-9]+)$//' | sort -V | tail -1
}

# Install from the assembled site over HTTP, the way a consumer would. A
# failure here uploads nothing. The runner can only run its own architecture,
# so this covers x86_64; the check after the upload covers both.
python3 -m http.server 8000 --bind 127.0.0.1 --directory "$SITE" >/dev/null 2>&1 &
server=$!
trap 'kill $server 2>/dev/null || true' EXIT
for _ in $(seq 1 20); do
    curl -fsS -o /dev/null http://127.0.0.1:8000/ && break
    sleep 1
done
checked=''
for t in "${touched[@]}"; do
    series=${t%%/*}
    case " $checked " in *" $series "*) continue ;; esac
    checked="$checked $series"
    [ -d "$SITE/$DISTRO/$series/x86_64" ] || continue
    sed -e "s|$SITE_URL|http://127.0.0.1:8000|g" "$SITE/$PKG-$DISTRO-$series.repo" > "$IN/check.repo"
    docker run --rm --network host -v "$SRC:/src:ro" -v "$IN:/in:ro" "$IMAGE" \
        bash -euc "cp /in/check.repo /etc/yum.repos.d/$PKG-$DISTRO-$series.repo &&
                   /src/verify/repo-install.sh $DISTRO $series $(newest "$series/x86_64")" >&2
done

git -C "$SITE" add -A
git -C "$SITE" -c user.name='github-actions[bot]' \
    -c user.email='41898282+github-actions[bot]@users.noreply.github.com' \
    commit -q -m "Publish $DISTRO RPMs from build $RUN_ID"

for t in "${touched[@]}"; do
    series=${t%%/*}
    arch=${t##*/}
    case $arch in
        x86_64)  runner=ubuntu-24.04 ;;
        aarch64) runner=ubuntu-24.04-arm ;;
        *) log "no runner for $arch"; exit 1 ;;
    esac
    jq -c -n --arg distro "$DISTRO" --arg image "$IMAGE" --arg series "$series" \
        --arg arch "$arch" --arg runner "$runner" --arg version "$(newest "$t")" \
        '{distro: $distro, image: $image, series: $series, arch: $arch, runner: $runner, version: $version}'
done
