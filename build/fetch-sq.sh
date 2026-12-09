#!/bin/bash
# WORKAROUND(sq-from-fedora): this whole file. See WORKAROUNDS.md.
#
# Fetch Sequoia's sq, which can make post-quantum OpenPGP signatures, and print
# the path to the binary.
#
#   SQ=$(build/fetch-sq.sh <dir>)
#
# Amazon Linux 2027 has no sq package, so this unpacks Fedora 44's build
# without installing it. The package is pinned by its SHA-256, so a changed
# file is refused. It needs only glibc, libgcc, openssl-libs and sqlite-libs
# at run time, all of which Amazon Linux 2027 ships.

set -euo pipefail

DIR=${1:?usage: fetch-sq.sh <dir>}

NVR=1.5.1-1.fc44
KOJI=https://kojipkgs.fedoraproject.org/packages/rust-sequoia-sq/${NVR%%-*}/${NVR#*-}

case $(uname -m) in
x86_64)  SHA256=a94d8ae19b100fa123bfccfb8d21c461822fbe4b9b78f568ce8cba058224693d ;;
aarch64) SHA256=aec950920b55d545619ba808530cd4f1fd5deb93008394302c10825542d81c7e ;;
*) echo "no pinned sq package for $(uname -m)" >&2; exit 1 ;;
esac

ARCH=$(uname -m)
RPM=sequoia-sq-$NVR.$ARCH.rpm

mkdir -p "$DIR/root"
curl -fsSL --retry 5 --retry-delay 5 --retry-all-errors -o "$DIR/$RPM" "$KOJI/$ARCH/$RPM"
echo "$SHA256  $DIR/$RPM" | sha256sum -c --quiet - >&2
(cd "$DIR/root" && rpm2cpio "../$RPM" | cpio -idm --quiet ./usr/bin/sq)

SQ=$DIR/root/usr/bin/sq
"$SQ" version >&2
echo "$SQ"
