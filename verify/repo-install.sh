#!/bin/bash
# Install Postfix from a dnf repository the way a consumer does, and check that
# what arrived is what the repository offered and is properly signed.
#
#   verify/repo-install.sh <distro> <series> [expected-version-release]
#
# Give the expected version when checking a repository that has just been
# published. Without it, stale metadata passes as readily as fresh metadata.
#
# The caller puts /etc/yum.repos.d/postfix-<distro>-<series>.repo in place, so
# it decides whether that points at a local copy or at the published site. Run
# as root on the Amazon Linux release the repository is for.

set -eux -o pipefail

usage='usage: repo-install.sh <distro> <series> [expected-version-release]'
DISTRO=${1:?$usage}
SERIES=${2:?$usage}
EXPECTED=${3:-}
ID=postfix-$DISTRO-$SERIES
REPO=/etc/yum.repos.d/$ID.repo
[ -s "$REPO" ] || { echo "$REPO is not in place"; exit 1; }

dnf -y install shadow-utils systemd

dnf -q repolist
dnf list --showduplicates postfix

# The newest postfix this repository offers. Installing anything else means
# dnf preferred the distribution's own package, which priority= prevents.
want=$(dnf -q repoquery --repo="$ID" --qf '%{version}-%{release}\n' postfix | sort -V | tail -1)
[ -n "$want" ] || { echo "the repository offers no postfix at all"; exit 1; }

PKGS="postfix postfix-pcre postfix-lmdb"
# shellcheck disable=SC2086
dnf -y install $PKGS
got=$(rpm -q --qf '%{version}-%{release}' postfix)
echo "repository offers $want, dnf installed $got"
[ "$want" = "$got" ]

if [ -n "$EXPECTED" ] && [ "${got%.amzn*}" != "$EXPECTED" ]; then
    echo "expected $EXPECTED to be the newest, but the repository served $got"
    exit 1
fi

# A host pointed at one series' repository stays on that series.
case "$got" in
    "$SERIES".*) echo "on series $SERIES, as asked for" ;;
    *) echo "asked for series $SERIES but got $got"; exit 1 ;;
esac

# dnf checked the signatures on install, against the key it imported from
# gpgkey=. This checks the repository's own copies against the published key,
# in an rpmdb holding no other key: each must fail before the key is imported,
# or the check would prove nothing, and pass after.
keyurl=$(sed -n 's/^gpgkey=//p' "$REPO" | head -1)
curl -fsSLo /tmp/key.asc "$keyurl"
mkdir -p /tmp/db
rpm --dbpath /tmp/db --initdb
for p in $PKGS; do
    nevra=$(rpm -q --qf '%{name}-%{version}-%{release}.%{arch}' "$p")
    url=$(dnf -q repoquery --repo="$ID" --location "$nevra" | tail -1)
    curl -fsSLo "/tmp/$p.rpm" "$url"
    if rpm --dbpath /tmp/db -K "/tmp/$p.rpm" 2>&1 | grep -q 'signatures OK'; then
        echo "$p verified with no key imported"
        exit 1
    fi
done
rpm --dbpath /tmp/db --import /tmp/key.asc
for p in $PKGS; do
    rpm --dbpath /tmp/db -K "/tmp/$p.rpm" | grep -q 'digests signatures OK' || {
        rpm --dbpath /tmp/db -Kv "/tmp/$p.rpm"
        echo "$p is not signed by the key at $keyurl"
        exit 1
    }
done

# The metadata signature, where the repository asks dnf to check it, against
# the key the repository publishes rather than the copy dnf already imported.
if grep -qx 'repo_gpgcheck=1' "$REPO"; then
    dnf -y install --allowerasing gnupg2
    export GNUPGHOME=/tmp/gnupg
    mkdir -p "$GNUPGHOME"
    chmod 700 "$GNUPGHOME"
    if gpg --batch --quiet --import /tmp/key.asc; then
        baseurl=$(sed -n 's/^baseurl=//p' "$REPO" | head -1)
        baseurl=${baseurl//\$basearch/$(rpm -E '%{_arch}')}
        baseurl=${baseurl%/}
        curl -fsSLo /tmp/repomd.xml "$baseurl/repodata/repomd.xml"
        curl -fsSLo /tmp/repomd.xml.asc "$baseurl/repodata/repomd.xml.asc"
        gpg --batch --verify /tmp/repomd.xml.asc /tmp/repomd.xml
    else
        # gpg can't read a post-quantum key. dnf checked the metadata against
        # it during the install above, and would have refused a bad signature.
        echo "gpg can't read $keyurl; relying on dnf's check of the metadata"
    fi
else
    echo "repo_gpgcheck is off for $DISTRO; the metadata signature is not checked"
fi

# The sendmail symlinks come from %post, not from the package, so a broken
# scriptlet shows up only here.
command -v sendmail mailq newaliases rmail

# Newer Fedora specs ship the queue tree as a tmpfiles.d config, which no
# container runs.
if [ -e /usr/lib/tmpfiles.d/postfix.conf ]; then
    systemd-tmpfiles --create /usr/lib/tmpfiles.d/postfix.conf
fi
postfix check
echo "installed $got from $ID"
