"""A milter for the tests: it adds X-Verify-Milter: seen to every message.

    test-milter.py --listen 127.0.0.1:8895

Speaks the milter protocol over TCP. It asks to see every stage
of the SMTP session and answers continue to each. A header in the delivered
message shows that Postfix and the milter spoke the whole way through.
"""
import argparse
import socketserver
import struct

SMFIF_ADDHDRS = 0x01
# Commands the MTA sends without waiting for a reply.
NO_REPLY = {b"D", b"A", b"K"}


class Handler(socketserver.BaseRequestHandler):
    def recv_exact(self, n):
        buf = b""
        while len(buf) < n:
            chunk = self.request.recv(n - len(buf))
            if not chunk:
                return None
            buf += chunk
        return buf

    def send(self, cmd, data=b""):
        self.request.sendall(struct.pack("!I", len(data) + 1) + cmd + data)

    def handle(self):
        while True:
            head = self.recv_exact(4)
            if head is None:
                return
            packet = self.recv_exact(struct.unpack("!I", head)[0])
            if not packet:
                return
            cmd, data = packet[:1], packet[1:]
            if cmd == b"O":
                version = min(6, struct.unpack("!I", data[:4])[0])
                # No protocol flags: send every stage, and wait for a reply
                # to each.
                self.send(b"O", struct.pack("!III", version, SMFIF_ADDHDRS, 0))
            elif cmd == b"Q":
                return
            elif cmd in NO_REPLY:
                continue
            elif cmd == b"E":
                self.send(b"h", b"X-Verify-Milter\0seen\0")
                self.send(b"c")
            else:
                self.send(b"c")


class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True


ap = argparse.ArgumentParser()
ap.add_argument("--listen", default="127.0.0.1:8895")
a = ap.parse_args()
host, port = a.listen.rsplit(":", 1)
print("listening on", a.listen, flush=True)
Server((host, int(port)), Handler).serve_forever()
