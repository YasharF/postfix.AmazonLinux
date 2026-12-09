#!/bin/bash
# Sign published artifacts with a distribution's package signing key.
#
#   build/sign.sh <gpg|sq> <public key file> rpms <dir>        sign every *.rpm under <dir>, in place
#   build/sign.sh <gpg|sq> <public key file> repomd <file>...  write a detached <file>.asc beside each
#
# Run as root in a container of the distribution the packages are for, so the
# signatures are written by the same rpm that checks them.
#
# gpg makes classic signatures, which AL2023's rpm can check. sq makes the
# post-quantum (OpenPGP v6) signatures AL2027 uses; gpg can't read those keys.
#
# The key comes from the environment, never the command line:
#   SIGNING_KEY         ASCII-armored secret key
#   SIGNING_PASSPHRASE  its passphrase

# No -x. It would print the passphrase.
set -eu -o pipefail

usage='usage: sign.sh <gpg|sq> <public key file> rpms <dir> | sign.sh <gpg|sq> <public key file> repomd <file>...'
SIGNER=${1:?$usage}
PUBKEY=${2:?$usage}
MODE=${3:?$usage}
shift 3
[ $# -gt 0 ] || { echo "$usage"; exit 1; }

HERE=$(cd "$(dirname "$0")" && pwd)

: "${SIGNING_KEY:?the signing key is not in the environment}"
: "${SIGNING_PASSPHRASE:?the signing key passphrase is not in the environment}"
[ -s "$PUBKEY" ] || { echo "$PUBKEY is missing; the signing key has not been set up"; exit 1; }

dnf -y install findutils
if [ "$MODE" = rpms ]; then
    dnf -y install rpm-sign
fi

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
umask 077

PASS=$WORK/passphrase
printf '%s' "$SIGNING_PASSPHRASE" > "$PASS"

files=()
if [ "$MODE" = rpms ]; then
    mapfile -t files < <(find "$1" -name '*.rpm' | sort)
    [ ${#files[@]} -gt 0 ] || { echo "no RPMs under $1"; exit 1; }
fi

case $SIGNER in
gpg)
    # The image ships gnupg2-minimal, which conflicts with gnupg2 and has no
    # gpg-agent for gpg --import.
    dnf -y install --allowerasing gnupg2
    export GNUPGHOME=$WORK/gnupg
    mkdir -p "$GNUPGHOME"

    # The fingerprint to require comes from the committed public key, so a
    # swapped or stale secret fails here rather than at a consumer.
    gpg --batch --quiet --import "$PUBKEY"
    FPR=$(gpg --batch --list-keys --with-colons | awk -F: '/^fpr/{print $10; exit}')
    [ -n "$FPR" ] || { echo "$PUBKEY holds no key"; exit 1; }
    printf '%s\n' "$SIGNING_KEY" | gpg --batch --quiet --import
    gpg --batch --list-secret-keys --with-colons | awk -F: '/^fpr/{print $10}' | grep -qx "$FPR" || {
        echo "the secret key in the environment is not $FPR, which is the key $PUBKEY holds"
        exit 1
    }
    ;;
sq)
    # WORKAROUND(sq-from-fedora): AL2027 has no sq package, so this fetches
    # Fedora's. With a package, these two lines become `dnf -y install
    # sequoia-sq` and SQ=sq.
    dnf -y install cpio openssl-libs sqlite-libs
    SQ=$("$HERE/fetch-sq.sh" "$WORK/sq")
    # END WORKAROUND(sq-from-fedora)
    sq() { "$SQ" --home none --batch "$@"; }
    fingerprint() { sq inspect "$1" 2>/dev/null | sed -n 's/^ *Fingerprint: //p' | head -1; }

    printf '%s\n' "$SIGNING_KEY" > "$WORK/key.asc"
    FPR=$(fingerprint "$PUBKEY")
    [ -n "$FPR" ] || { echo "$PUBKEY holds no key"; exit 1; }
    [ "$(fingerprint "$WORK/key.asc")" = "$FPR" ] || {
        echo "the secret key in the environment is not $FPR, which is the key $PUBKEY holds"
        exit 1
    }
    ;;
*)
    echo "$usage"
    exit 1
    ;;
esac

case $MODE in
rpms)
    if [ "$SIGNER" = gpg ]; then
        # The whole command is defined: rpm's default leaves no hook for the
        # loopback arguments.
        rpmsign \
            --define "_gpg_name $FPR" \
            --define "__gpg_sign_cmd %{__gpg} gpg --batch --no-verbose --no-armor --pinentry-mode loopback --passphrase-file $PASS --no-secmem-warning -u \"%{_gpg_name}\" -sbo %{__signature_filename} --digest-algo sha256 %{__plaintext_filename}" \
            --addsign "${files[@]}"
    else
        # rpm's own sq command looks the signer up in a key store. This one
        # signs straight from the key file instead.
        cat > "$WORK/sign.macros" <<EOF
%_openpgp_sign sq
%_openpgp_sign_id $FPR
%__sq_sign_cmd() %{shescape:$SQ} --home none --batch --password-file %{shescape:$PASS} sign --signer-file %{shescape:$WORK/key.asc} --binary --signature-file %{shescape:%{2}} -- %{shescape:%{1}}
EOF
        rpmsign --load "$WORK/sign.macros" --rpmv6 --addsign "${files[@]}"
    fi

    # An rpmdb holding only this key. A package that fails without it and
    # passes with it is signed by this key and no other.
    db=$WORK/rpmdb
    mkdir -p "$db"
    rpm --dbpath "$db" --initdb
    for f in "${files[@]}"; do
        if rpm --dbpath "$db" -K "$f" 2>&1 | grep -q 'signatures OK'; then
            echo "$f verifies with no key imported"
            exit 1
        fi
    done
    rpm --dbpath "$db" --import "$PUBKEY"
    for f in "${files[@]}"; do
        out=$(rpm --dbpath "$db" -K "$f" 2>&1) || true
        case $out in
            *"digests signatures OK"*) ;;
            *) echo "$out"; echo "$f is not signed by $FPR"; exit 1 ;;
        esac
    done
    echo "signed and verified ${#files[@]} package(s) with $FPR"
    ;;
repomd)
    for f in "$@"; do
        if [ "$SIGNER" = gpg ]; then
            gpg --batch --yes --pinentry-mode loopback --passphrase-file "$PASS" \
                --local-user "$FPR" --digest-algo sha256 \
                --detach-sign --armor --output "$f.asc" "$f"
            gpg --batch --verify "$f.asc" "$f"
        else
            rm -f "$f.asc"
            sq --password-file "$PASS" sign --signer-file "$WORK/key.asc" \
                --signature-file "$f.asc" "$f"
            sq verify --signer-file "$PUBKEY" --signature-file "$f.asc" "$f"
        fi
        chmod 0644 "$f.asc"
        echo "signed $f"
    done
    ;;
*)
    echo "$usage"
    exit 1
    ;;
esac
