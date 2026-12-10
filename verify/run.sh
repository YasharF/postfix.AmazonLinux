#!/bin/bash
# Install the built Postfix RPMs in a clean Amazon Linux container and start
# Postfix for verify.yml to test, with the extra services in
# verify/master.cf.settings.
#
#   verify/run.sh /w/rpms
#
# Run as root. The container has no systemd, so Postfix starts with
# postfix-script instead of its unit. This returns once Postfix is up.

set -eux -o pipefail

RPMS=${1:?usage: run.sh <directory of RPMs>}
HERE=$(cd "$(dirname "$0")" && pwd)

# shadow-utils: without systemd-sysusers, %pre falls back to useradd.
# openssl: %post makes the self-signed certificate used for STARTTLS.
# systemd: only for systemd-tmpfiles. Nothing runs under systemd.
# The rest are for postfix-script and the checks below.
dnf -y install shadow-utils openssl hostname findutils diffutils procps-ng \
	python3 iproute systemd

# Install every subpackage, so the lookup table check finds a plugin that
# failed to build or link. Debug packages are filtered by file name, because
# dnf --exclude matches package names, not local files.
mapfile -t pkgs < <(find "$RPMS" -name 'postfix-*.rpm' \
	! -name '*-debuginfo-*' ! -name '*-debugsource-*' | sort)
[ "${#pkgs[@]}" -gt 0 ] || {
	echo "no RPMs found under $RPMS"
	exit 1
}
printf '%s\n' "${pkgs[@]}"
dnf -y install "${pkgs[@]}"

# sendmail and the other compatibility commands are alternatives links made in
# %post, not files in the package. rpm only warns when %post fails, so nothing
# else catches a broken alternatives call.
alternatives --display mta
command -v sendmail mailq newaliases rmail

# The users and groups %pre creates. If %pre quietly failed, the checks below
# would fail in confusing ways.
getent passwd postfix
getent group postdrop

# Postfix looks up the host name, so it must resolve. The container can't set
# its name, but an /etc/hosts entry is enough.
hostname postfix-verify.example.com 2>/dev/null || :
grep -q postfix-verify /etc/hosts || echo "127.0.0.1 postfix-verify.example.com postfix-verify" >>/etc/hosts

# postconf -e, not appending to main.cf: some of these settings exist already,
# and a second entry causes a warning on every postfix command.
mapfile -t settings < <(grep -vE '^[[:space:]]*(#|$)' "$HERE/main.cf.settings")
postconf -e "${settings[@]}"

# The default master.cf runs smtpd in a chroot, which lacks /etc/hosts and
# resolver config in a bare container.
sed -i -E 's/^([a-z]+ +(inet|unix|fifo|pass) +[ny-]+ +[ny-]+ +)y( +)/\1n\3/' /etc/postfix/master.cf

# The extra services, and the files their settings name.
while read -r opt arg; do
	postconf "$opt" "$arg"
done < <(grep -vE '^[[:space:]]*(#|$)' "$HERE/master.cf.settings")
install -m 0644 "$HERE/postscreen_access.cidr" "$HERE/subcleanup_header_checks" \
	"$HERE/smtp_header_checks" /etc/postfix/
install -D -m 0755 "$HERE/policy.py" /usr/local/libexec/verify-policy.py

# A certificate for SNI. The table's values are file names, and postmap -F
# stores each file's content.
install -d -m 0700 /etc/postfix/sni
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
	-nodes -days 1 -subj /CN=mail-sni.example.com \
	-keyout /etc/postfix/sni/key.pem -out /etc/postfix/sni/cert.pem
cat /etc/postfix/sni/key.pem /etc/postfix/sni/cert.pem >/etc/postfix/sni/mail-sni.pem
echo 'mail-sni.example.com /etc/postfix/sni/mail-sni.pem' >/etc/postfix/sni_chains
postmap -F "$(postconf -h default_database_type):/etc/postfix/sni_chains"

# Newer Fedora specs create the queue directories with tmpfiles.d. A host runs
# it at install and at boot, but a container doesn't, and Postfix won't start
# without the directories.
[ -d /var/spool/postfix ] &&
	echo "queue tree already present" ||
	echo "queue tree absent; creating it from the tmpfiles config"
if [ -e /usr/lib/tmpfiles.d/postfix.conf ]; then
	systemd-tmpfiles --create /usr/lib/tmpfiles.d/postfix.conf
fi
ls -la /var/spool/postfix

postconf -n

# /etc/aliases comes from the setup package, because the spec removes its own
# copy. postalias fails without it. The two test recipients must exist, so
# that a refusal comes from the restriction under test.
[ -e /etc/aliases ] || printf 'postmaster: root\n' >/etc/aliases
for a in strict policy-reject; do
	grep -q "^$a:" /etc/aliases || echo "$a: root" >>/etc/aliases
done

# postalias, not newaliases, which only reaches postalias through the
# alternatives links. The timeout stops a hang looking like a slow start.
timeout 120 postalias /etc/aliases

postfix set-permissions
postfix check
postfix start
# For information only. postfix start returns once master starts, which can be
# before master writes its pid file. The workflow's port 25 check is the test.
postfix status || true
