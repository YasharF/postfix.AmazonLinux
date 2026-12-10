#!/usr/bin/env python3
"""Send one message over SMTP and report whether it was accepted.

    smtp-send.py --to root@example.com --marker plain-smtp [--starttls]

Exits non-zero if the connection, the handshake, or the message is refused.
With --expect-code, a refusal with that code is the pass and acceptance is the
failure. A code such as 4xx matches any code in its class. The body carries
the marker the delivery checks grep for.

The same file is in postfix.AmazonLinux and dovecot.AmazonLinux.
"""
import argparse
import smtplib
import ssl
import sys
from email.message import EmailMessage

ap = argparse.ArgumentParser()
ap.add_argument("--host", default="127.0.0.1")
ap.add_argument("--port", type=int, default=25)
ap.add_argument("--source", help="local address to connect from")
ap.add_argument("--sender", default="verify@example.com")
ap.add_argument("--to", required=True)
ap.add_argument("--marker", required=True)
ap.add_argument("--header", action="append", default=[], help="an extra header, as 'Name: value'")
ap.add_argument("--starttls", action="store_true")
ap.add_argument("--tls-wrapper", action="store_true", help="TLS from the first byte, as on port 465")
ap.add_argument("--user")
ap.add_argument("--password", default="")
ap.add_argument("--timeout", type=float, default=30)
ap.add_argument("--expect-code", help="pass only if refused with this code, such as 554 or 5xx")
a = ap.parse_args()

msg = EmailMessage()
msg["From"] = a.sender
msg["To"] = a.to
msg["Subject"] = "verify %s" % a.marker
for h in a.header:
    name, _, value = h.partition(":")
    msg[name.strip()] = value.strip()
msg.set_content("marker: %s\n" % a.marker)

# The servers use self-signed certificates. This checks that the TLS handshake
# completes, not that the certificate is trusted.
ctx = ssl.create_default_context()
ctx.check_hostname = False
ctx.verify_mode = ssl.CERT_NONE


def refusal_code(e):
    if isinstance(e, smtplib.SMTPRecipientsRefused):
        return next(iter(e.recipients.values()))[0]
    if isinstance(e, smtplib.SMTPResponseException):
        return e.smtp_code
    return None


def code_matches(code, want):
    if code is None:
        return False
    if want.endswith("xx"):
        return str(code)[0] == want[0]
    return str(code) == want


source = (a.source, 0) if a.source else None
try:
    if a.tls_wrapper:
        s = smtplib.SMTP_SSL(a.host, a.port, timeout=a.timeout, source_address=source, context=ctx)
    else:
        s = smtplib.SMTP(a.host, a.port, timeout=a.timeout, source_address=source)
    with s:
        s.ehlo("verify.example.com")
        if a.starttls:
            if not s.has_extn("starttls"):
                print("the server did not advertise STARTTLS", file=sys.stderr)
                sys.exit(1)
            s.starttls(context=ctx)
            s.ehlo("verify.example.com")
        if a.starttls or a.tls_wrapper:
            print("negotiated:", s.sock.version(), s.sock.cipher()[0])
        if a.user:
            s.login(a.user, a.password)
        s.send_message(msg)
except (smtplib.SMTPException, OSError) as e:
    code = refusal_code(e)
    print("refused:", repr(e))
    if a.expect_code and code_matches(code, a.expect_code):
        print("refused with %s, as expected" % code)
        sys.exit(0)
    sys.exit(1)

if a.expect_code:
    print("accepted, but expected a refusal with %s" % a.expect_code)
    sys.exit(1)
print("accepted:", a.marker)
