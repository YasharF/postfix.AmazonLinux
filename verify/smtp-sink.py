#!/usr/bin/env python3
"""A small SMTP server that accepts every message and saves it to a directory.

    smtp-sink.py --dir /var/tmp/sink --listen 127.0.0.1:2529 \
        [--listen 127.0.0.1:2530:tls --cert cert.pem --key key.pem]

Each message is saved as one file. The envelope comes first, as X-Sink-
headers, with X-Sink-TLS saying whether the session used TLS. A listener
ending in :tls speaks TLS from the first byte. For tests only: it accepts any
sender and recipient.

The same file is in postfix.AmazonLinux and dovecot.AmazonLinux.
"""
import argparse
import os
import socketserver
import ssl
import sys
import threading
import uuid


class Handler(socketserver.StreamRequestHandler):
    def reply(self, *lines):
        for i, line in enumerate(lines):
            sep = " " if i == len(lines) - 1 else "-"
            self.wfile.write(("%s%s%s\r\n" % (line[:3], sep, line[4:])).encode())
        self.wfile.flush()

    def read_data(self):
        data = bytearray()
        while True:
            line = self.rfile.readline()
            if not line or line in (b".\r\n", b".\n"):
                return bytes(data)
            if line.startswith(b".."):
                line = line[1:]
            data += line

    def save(self, sender, rcpts, data):
        tls = "yes" if isinstance(self.connection, ssl.SSLSocket) else "no"
        head = "X-Sink-Mail-From: %s\r\nX-Sink-Rcpt-To: %s\r\nX-Sink-TLS: %s\r\n" % (
            sender, ", ".join(rcpts), tls)
        path = os.path.join(self.server.outdir, uuid.uuid4().hex + ".eml")
        with open(path, "wb") as f:
            f.write(head.encode() + data)
        print("saved", path, "from", sender, "to", ", ".join(rcpts), flush=True)

    def handle(self):
        self.reply("220 sink.example.net ESMTP test sink")
        sender, rcpts = None, []
        while True:
            raw = self.rfile.readline()
            if not raw:
                return
            line = raw.decode("utf-8", "replace").rstrip("\r\n")
            verb = line.split(" ", 1)[0].upper()
            arg = line.split(":", 1)[1].strip() if ":" in line else ""
            if verb == "EHLO":
                self.reply("250 sink.example.net", "250 8BITMIME")
            elif verb == "HELO":
                self.reply("250 sink.example.net")
            elif verb == "MAIL":
                sender, rcpts = arg, []
                self.reply("250 2.1.0 Ok")
            elif verb == "RCPT":
                rcpts.append(arg)
                self.reply("250 2.1.5 Ok")
            elif verb == "DATA":
                if not rcpts:
                    self.reply("503 5.5.1 Error: need RCPT command")
                    continue
                self.reply("354 End data with <CR><LF>.<CR><LF>")
                self.save(sender, rcpts, self.read_data())
                sender, rcpts = None, []
                self.reply("250 2.0.0 Ok: saved")
            elif verb == "RSET":
                sender, rcpts = None, []
                self.reply("250 2.0.0 Ok")
            elif verb == "NOOP":
                self.reply("250 2.0.0 Ok")
            elif verb == "QUIT":
                self.reply("221 2.0.0 Bye")
                return
            else:
                self.reply("502 5.5.2 Error: command not recognized")


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(self, addr, ctx, outdir):
        self.ctx = ctx
        self.outdir = outdir
        super().__init__(addr, Handler)

    # A failed TLS handshake raises here, and the server drops that one
    # connection and goes on.
    def get_request(self):
        sock, addr = self.socket.accept()
        if self.ctx:
            sock = self.ctx.wrap_socket(sock, server_side=True)
        return sock, addr


ap = argparse.ArgumentParser()
ap.add_argument("--dir", required=True)
ap.add_argument("--listen", action="append", required=True, help="host:port, or host:port:tls")
ap.add_argument("--cert")
ap.add_argument("--key")
a = ap.parse_args()
os.makedirs(a.dir, exist_ok=True)

servers = []
for spec in a.listen:
    host, port, *mode = spec.split(":")
    ctx = None
    if mode == ["tls"]:
        if not (a.cert and a.key):
            sys.exit("a :tls listener needs --cert and --key")
        ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        ctx.load_cert_chain(a.cert, a.key)
    servers.append(Server((host, int(port)), ctx, a.dir))
    print("listening on", spec, flush=True)

for s in servers[1:]:
    threading.Thread(target=s.serve_forever, daemon=True).start()
servers[0].serve_forever()
