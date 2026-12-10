"""A DNS server for one test DNSBL zone, on UDP port 53.

    dnsbl-zone.py --zone dnsbl.test --listed 127.0.0.4 [--listen 127.0.0.1]

An A query for a listed address in the zone, such as 4.0.0.127.dnsbl.test,
gets 127.0.0.2, the usual "listed" answer. Every other name gets NXDOMAIN, so
no other lookup waits for a timeout.
"""
import argparse
import socket
import struct

QR, AA, RD, RA = 0x8000, 0x0400, 0x0100, 0x0080
NXDOMAIN = 3
TYPE_A = 1


def question_end(msg):
    """The offset just past the question's name, type and class."""
    off = 12
    while msg[off]:
        off += 1 + msg[off]
    return off + 5


def qname(msg):
    labels, off = [], 12
    while msg[off]:
        labels.append(msg[off + 1:off + 1 + msg[off]].decode("ascii", "replace"))
        off += 1 + msg[off]
    return ".".join(labels).lower()


def answer(query, listed):
    qid, flags, qdcount = struct.unpack("!HHH", query[:6])
    if qdcount != 1:
        return None
    end = question_end(query)
    question = query[12:end]
    name = qname(query)
    qtype = struct.unpack("!H", query[end - 4:end - 2])[0]
    base = QR | AA | RA | (flags & RD)
    if name in listed:
        if qtype != TYPE_A:
            return struct.pack("!HHHHHH", qid, base, 1, 0, 0, 0) + question
        rr = b"\xc0\x0c" + struct.pack("!HHIH", TYPE_A, 1, 60, 4) + socket.inet_aton("127.0.0.2")
        return struct.pack("!HHHHHH", qid, base, 1, 1, 0, 0) + question + rr
    return struct.pack("!HHHHHH", qid, base | NXDOMAIN, 1, 0, 0, 0) + question


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--zone", required=True)
    ap.add_argument("--listed", action="append", required=True)
    ap.add_argument("--listen", default="127.0.0.1")
    a = ap.parse_args()
    listed = {".".join(reversed(ip.split("."))) + "." + a.zone.lower() for ip in a.listed}
    print("listing", ", ".join(sorted(listed)), flush=True)

    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.bind((a.listen, 53))
    while True:
        query, peer = sock.recvfrom(512)
        try:
            reply = answer(query, listed)
        except (IndexError, struct.error):
            continue
        if reply:
            print(qname(query), "->", "listed" if qname(query) in listed else "NXDOMAIN", flush=True)
            sock.sendto(reply, peer)


if __name__ == "__main__":
    main()
