#!/bin/bash
# Install a build of one mail package beside the other from its published
# repository, connect them the way a mail server does, and send mail through
# both.
#
#   verify/together.sh <postfix|dovecot> /path/to/rpms <URL of the other's .repo>
#
# The first argument names the package the RPMs are. Postfix takes mail on
# port 25, and on 465 with SASL through Dovecot's auth socket. It delivers over
# LMTP to Dovecot, which indexes the mail with Flatcurve. Run as root in a
# clean container of the RPMs' Amazon Linux release.
#
# The same file is in postfix.AmazonLinux and dovecot.AmazonLinux.

set -eux -o pipefail

usage='usage: together.sh <postfix|dovecot> <directory of RPMs> <URL of the other .repo file>'
LOCAL=${1:?$usage}
RPMS=${2:?$usage}
REPO_URL=${3:?$usage}
HERE=$(cd "$(dirname "$0")" && pwd)

case $LOCAL in
postfix) OTHER=(dovecot dovecot-lmtpd dovecot-flatcurve) ;;
dovecot) OTHER=(postfix) ;;
*)
	echo "$usage"
	exit 1
	;;
esac

on_exit() {
	[ $? = 0 ] && return
	echo "=== mail log ==="
	cat /var/log/maillog || true
	echo "=== dovecot log ==="
	cat /var/log/dovecot.log || true
}
trap on_exit EXIT

# dovecot-flatcurve needs Xapian, which is in SPAL.
dnf -y install spal-release
# systemd: only for systemd-tmpfiles, which makes Postfix's queue tree.
dnf -y install shadow-utils openssl hostname findutils procps-ng python3 systemd
# WORKAROUND(post-restorecon): dovecot's %post fails without restorecon, and
# AL2027's dnf then cancels the install.
dnf -y install policycoreutils
# END WORKAROUND(post-restorecon)

curl -fsSL --retry 5 --retry-all-errors -o /etc/yum.repos.d/together.repo "$REPO_URL"
cat /etc/yum.repos.d/together.repo

mapfile -t local_rpms < <(find "$RPMS" -name "$LOCAL-*.rpm" \
	! -name '*-debuginfo-*' ! -name '*-debugsource-*' | sort)
[ "${#local_rpms[@]}" -gt 0 ] || {
	echo "no $LOCAL RPMs under $RPMS"
	exit 1
}
dnf -y install "${local_rpms[@]}" "${OTHER[@]}"
rpm -q postfix dovecot dovecot-lmtpd dovecot-flatcurve

# Postfix. The container has no systemd, so Postfix starts with postfix-script.
hostname together.example.com 2>/dev/null || :
grep -q together.example.com /etc/hosts ||
	echo "127.0.0.1 together.example.com together" >>/etc/hosts
if [ -e /usr/lib/tmpfiles.d/postfix.conf ]; then
	systemd-tmpfiles --create /usr/lib/tmpfiles.d/postfix.conf
fi
[ -e /etc/aliases ] || printf 'postmaster: root\n' >/etc/aliases
timeout 120 postalias /etc/aliases

# example.com is a virtual mailbox domain, delivered to Dovecot over LMTP.
# Postfix expands $myhostname, not the shell.
# shellcheck disable=SC2016
postconf -e \
	'myhostname = together.example.com' \
	'mydomain = example.com' \
	'inet_interfaces = 127.0.0.1' \
	'inet_protocols = ipv4' \
	'mydestination = $myhostname, localhost' \
	'mynetworks = 127.0.0.0/8' \
	'virtual_mailbox_domains = example.com' \
	'virtual_transport = lmtp:unix:private/dovecot-lmtp' \
	'smtpd_sasl_type = dovecot' \
	'smtpd_sasl_path = private/auth' \
	'smtpd_sender_login_maps = inline:{ test@example.com = test@example.com, other@example.com = other@example.com }' \
	'smtpd_tls_cert_file = /etc/pki/tls/certs/postfix.pem' \
	'smtpd_tls_key_file = /etc/pki/tls/private/postfix.key' \
	'smtpd_tls_security_level = may' \
	'maillog_file = /var/log/maillog'

# A bare container lacks what the default chroot needs.
sed -i -E 's/^([a-z]+ +(inet|unix|fifo|pass) +[ny-]+ +[ny-]+ +)y( +)/\1n\3/' /etc/postfix/master.cf

# Port 465: TLS from the first byte, SASL required, and a user may send only
# as the addresses smtpd_sender_login_maps gives them.
S=127.0.0.1:465/inet
postconf -M "$S=127.0.0.1:465 inet n - n - - smtpd"
postconf -P \
	"$S/syslog_name=postfix/submissions" \
	"$S/smtpd_tls_wrappermode=yes" \
	"$S/smtpd_tls_security_level=encrypt" \
	"$S/smtpd_sasl_auth_enable=yes" \
	"$S/smtpd_tls_auth_only=yes" \
	"$S/smtpd_relay_restrictions=permit_sasl_authenticated,reject" \
	"$S/smtpd_recipient_restrictions=permit_sasl_authenticated,reject" \
	"$S/smtpd_sender_restrictions=reject_authenticated_sender_login_mismatch,permit_sasl_authenticated,reject"
postconf -n
postfix set-permissions
postfix check

# Dovecot. Its sockets go in Postfix's private directory, owned by postfix.
getent passwd vmail >/dev/null || useradd -u 5000 -d /var/vmail -s /sbin/nologin -M vmail
install -d -o vmail -g vmail -m 0700 /var/vmail
{
	printf 'test@example.com:%s::::::\n' "$(doveadm pw -s SHA512-CRYPT -p testpass)"
	printf 'other@example.com:%s::::::\n' "$(doveadm pw -s SHA512-CRYPT -p otherpass)"
} >/etc/dovecot/users
chmod 0640 /etc/dovecot/users
chgrp dovecot /etc/dovecot/users

mv /etc/dovecot/conf.d /etc/dovecot/conf.d.packaged
version=$(rpm -q --qf '%{version}' dovecot)
cat >/etc/dovecot/dovecot.conf <<EOF
dovecot_config_version = $version
dovecot_storage_version = $version

protocols {
  lmtp = yes
}
listen = 127.0.0.1
ssl = no
log_path = /var/log/dovecot.log
postmaster_address = postmaster@example.com

mail_driver = maildir
mail_home = /var/vmail/%{user}
mail_path = ~/Maildir
mail_uid = vmail
mail_gid = vmail
first_valid_uid = 500

passdb users {
  driver = passwd-file
  passwd_file_path = /etc/dovecot/users
}
userdb users {
  driver = passwd-file
  passwd_file_path = /etc/dovecot/users
}

service auth {
  unix_listener /var/spool/postfix/private/auth {
    mode = 0660
    user = postfix
    group = postfix
  }
}
service lmtp {
  unix_listener /var/spool/postfix/private/dovecot-lmtp {
    mode = 0600
    user = postfix
    group = postfix
  }
}

mail_plugins {
  fts = yes
  fts_flatcurve = yes
}
fts flatcurve {
}
fts_search_read_fallback = no
language en {
  language_default = yes
  language_tokenizers {
    generic = yes
  }
}
EOF
doveconf -n

dovecot
postfix start
for port in 25 465; do
	for i in $(seq 1 30); do
		(exec 3<>/dev/tcp/127.0.0.1/$port) 2>/dev/null && break
		[ "$i" = 30 ] && {
			echo "postfix never listened on $port"
			exit 1
		}
		sleep 2
	done
done
for s in auth dovecot-lmtp; do
	for i in $(seq 1 30); do
		[ -S "/var/spool/postfix/private/$s" ] && break
		[ "$i" = 30 ] && {
			echo "dovecot never made /var/spool/postfix/private/$s"
			exit 1
		}
		sleep 1
	done
done

send() { python3 "$HERE/smtp-send.py" "$@"; }

wait_for() { # user marker
	local dir=/var/vmail/$1/Maildir
	for _ in $(seq 1 60); do
		grep -rqs "marker: $2" "$dir/new" "$dir/cur" && return 0
		sleep 1
	done
	echo "no message carrying 'marker: $2' reached $dir"
	postqueue -p
	return 1
}

# Port 25: Postfix accepts and hands the message to Dovecot over LMTP.
send --to other@example.com --marker togetherinbound
wait_for other@example.com togetherinbound

# Port 465: SASL through Dovecot's auth socket, then the same LMTP path.
send --port 465 --tls-wrapper --user test@example.com --password testpass \
	--sender test@example.com --to other@example.com --marker togethersubmit
wait_for other@example.com togethersubmit

# Dovecot refuses a wrong password, and Postfix passes the refusal on.
send --port 465 --tls-wrapper --user test@example.com --password wrong \
	--sender test@example.com --to other@example.com --marker togetherbadpass \
	--expect-code 535

# Postfix checks the login Dovecot vouched for against the sender address.
send --port 465 --tls-wrapper --user test@example.com --password testpass \
	--sender other@example.com --to other@example.com --marker togethermismatch \
	--expect-code 553

# The delivered mail is searchable through Flatcurve, and the index holds it.
hits=$(doveadm search -u other@example.com mailbox INBOX body togethersubmit | wc -l)
echo "SEARCH BODY togethersubmit: $hits"
[ "$hits" = 1 ] || {
	echo "expected one message to match"
	exit 1
}
stats=$(doveadm fts flatcurve stats -u other@example.com INBOX)
echo "$stats"
grep -qE 'messages=[1-9]' <<<"$stats" || {
	echo "the Flatcurve index holds no messages"
	exit 1
}

echo "Postfix and Dovecot work together"
