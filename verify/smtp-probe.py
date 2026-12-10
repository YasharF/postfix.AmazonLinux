"""SMTP sessions that smtplib can't produce, each with the outcome it expects.

    smtp-probe.py ehlo --absent CHUNKING VRFY
    smtp-probe.py vrfy
    smtp-probe.py bare-lf --to root@example.com
    smtp-probe.py pregreet --port 2525 --source 127.0.0.5 --to root@example.com

ehlo: none of the keywords is in the EHLO reply. vrfy: VRFY is refused.
bare-lf: a message with a bare newline gets an error reply. pregreet: a
client that talks before the greeting ends has its recipient refused with an
error reply. A dropped connection fails both. Prints the
session, and exits 0 when the outcome is the expected one.
"""
import argparse
import socket
import sys


class Session:
    def __init__(self, host, port, source):
        self.sock = socket.create_connection(
            (host, port), timeout=30, source_address=(source, 0) if source else None)
        self.file = self.sock.makefile("rb")

    def send(self, data):
        print("SEND:", data.decode().rstrip("\r\n").replace("\n", "\\n"))
        self.sock.sendall(data)

    def reply(self):
        """The reply's code and lines, or (None, []) if the server closed."""
        lines = []
        while True:
            raw = self.file.readline()
            if not raw:
                print("RECV: <connection closed>")
                return None, lines
            line = raw.decode("utf-8", "replace").rstrip("\r\n")
            print("RECV:", line)
            lines.append(line)
            if len(line) < 4 or line[3] != "-":
                return int(line[:3]), lines

    def command(self, line):
        self.send(line.encode() + b"\r\n")
        return self.reply()


def fail(why):
    print("FAIL:", why)
    sys.exit(1)


def ehlo(a):
    s = Session(a.host, a.port, a.source)
    s.reply()
    code, lines = s.command("EHLO probe.example.com")
    if code != 250:
        fail("EHLO was refused")
    keywords = {l[4:].split()[0].upper() for l in lines[1:] if len(l) > 4}
    found = keywords & {k.upper() for k in a.absent}
    if found:
        fail("EHLO offers " + " ".join(sorted(found)))
    s.command("QUIT")


def vrfy(a):
    s = Session(a.host, a.port, a.source)
    s.reply()
    s.command("EHLO probe.example.com")
    code, _ = s.command("VRFY root")
    if code is None or code < 500:
        fail("VRFY was not refused")
    s.command("QUIT")


def bare_lf(a):
    s = Session(a.host, a.port, a.source)
    s.reply()
    s.command("EHLO probe.example.com")
    s.command("MAIL FROM:<verify@example.com>")
    s.command("RCPT TO:<%s>" % a.to)
    code, _ = s.command("DATA")
    if code != 354:
        fail("DATA was not accepted, so the test never sent the message")
    s.send(b"Subject: bare newline\r\n\r\nfirst line\nsecond line\r\n.\r\n")
    code, _ = s.reply()
    if code is None:
        fail("the server dropped the connection without a reply")
    if code < 400:
        fail("a message with a bare newline was accepted")


def pregreet(a):
    s = Session(a.host, a.port, a.source)
    # Talk before the greeting ends. postscreen sends the first line of a
    # multi-line greeting, then waits to see whether the client talks. Once
    # it has, its dummy engine may answer the EHLO without ending the
    # greeting, so the first reply can hold both.
    s.send(b"EHLO probe.example.com\r\n")
    code, _ = s.reply()
    if code == 220:
        s.reply()
    s.command("MAIL FROM:<verify@example.com>")
    code, _ = s.command("RCPT TO:<%s>" % a.to)
    if code is None:
        fail("the server dropped the connection without a reply")
    if code < 400:
        fail("postscreen accepted a recipient from a client that talked first")
    s.command("QUIT")


ap = argparse.ArgumentParser()
ap.add_argument("--host", default="127.0.0.1")
ap.add_argument("--port", type=int, default=25)
ap.add_argument("--source")
sub = ap.add_subparsers(dest="probe", required=True)
sub.add_parser("ehlo").add_argument("--absent", nargs="+", required=True)
sub.add_parser("vrfy")
sub.add_parser("bare-lf").add_argument("--to", required=True)
sub.add_parser("pregreet").add_argument("--to", required=True)
a = ap.parse_args()
{"ehlo": ehlo, "vrfy": vrfy, "bare-lf": bare_lf, "pregreet": pregreet}[a.probe](a)
print("as expected")
