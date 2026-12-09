#!/bin/bash
# Make the AL2027 package signing key: a post-quantum OpenPGP v6 key
# (ML-DSA-65+Ed25519), protected by a random passphrase.
#
#   build/new-al2027-key.sh <output dir> "<user id>" <owner/repo>...
#
# Writes to <output dir>:
#   RPM-GPG-KEY-yasharf-al2027   public key; commit it at the root of each repo
#   al2027-signing-key.asc       secret key; goes into the AL2027_SIGNING_KEY secret
#   al2027-passphrase.txt        its passphrase; goes into AL2027_SIGNING_PASSPHRASE
#   al2027-revocation.asc        revocation certificate; keep it offline
# and prints the gh commands that set the secrets for each <owner/repo>. It
# sets nothing itself.
#
# Uses sq from $SQ if set. Otherwise fetches Fedora 44's sq, which runs on
# Amazon Linux 2027 and Fedora.

set -euo pipefail

usage='usage: new-al2027-key.sh <output dir> "<user id>" <owner/repo>...'
OUT=${1:?$usage}
USERID=${2:?$usage}
shift 2
[ $# -gt 0 ] || { echo "$usage"; exit 1; }

HERE=$(cd "$(dirname "$0")" && pwd)

[ ! -e "$OUT" ] || { echo "$OUT already exists; give a new directory"; exit 1; }
umask 077
mkdir -p "$OUT"
OUT=$(cd "$OUT" && pwd)

# WORKAROUND(sq-from-fedora): AL2027 has no sq package, so this fetches
# Fedora's. With a package, this becomes SQ=${SQ:-sq}.
if [ -z "${SQ:-}" ]; then
    SQ=$("$HERE/fetch-sq.sh" "$OUT/.sq")
fi
# END WORKAROUND(sq-from-fedora)
sq() { "$SQ" --home none --batch "$@"; }

head -c 32 /dev/urandom | base64 | tr -d '\n' > "$OUT/al2027-passphrase.txt"

sq key generate --profile rfc9580 --cipher-suite mldsa65-ed25519 --own-key \
    --new-password-file "$OUT/al2027-passphrase.txt" \
    --cannot-encrypt --cannot-authenticate --userid "$USERID" \
    --output "$OUT/al2027-signing-key.asc" --rev-cert "$OUT/al2027-revocation.asc"
sq key delete --cert-file "$OUT/al2027-signing-key.asc" --output "$OUT/RPM-GPG-KEY-yasharf-al2027"
chmod 0644 "$OUT/RPM-GPG-KEY-yasharf-al2027"
rm -rf "$OUT/.sq"    # WORKAROUND(sq-from-fedora)

if grep -q 'PRIVATE' "$OUT/RPM-GPG-KEY-yasharf-al2027"; then
    echo "the public key file holds secret key material; not using it"
    exit 1
fi

sq inspect "$OUT/RPM-GPG-KEY-yasharf-al2027"

cat <<EOF

Written to $OUT.

1. Commit $OUT/RPM-GPG-KEY-yasharf-al2027 at the root of each repo.

2. Set the secrets (run where gh is logged in):
EOF
for r in "$@"; do
    cat <<EOF
   gh secret set AL2027_SIGNING_KEY -R $r < "$OUT/al2027-signing-key.asc"
   gh secret set AL2027_SIGNING_PASSPHRASE -R $r < "$OUT/al2027-passphrase.txt"
EOF
done
cat <<EOF

3. Store the secret key, the passphrase and the revocation certificate
   somewhere safe and offline, then delete them from $OUT.
EOF
