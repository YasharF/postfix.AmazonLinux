"""A Postfix policy service for the tests, started by spawn.

Refuses the recipient policy-reject@example.com, and leaves every other
request to the restrictions after it. Reads requests on stdin and answers on
stdout, until Postfix closes the connection.
"""
import sys

attrs = {}
while True:
    line = sys.stdin.readline()
    if not line:
        break
    line = line.rstrip("\n")
    if line:
        name, _, value = line.partition("=")
        attrs[name] = value
        continue
    if attrs.get("recipient", "").lower() == "policy-reject@example.com":
        action = "REJECT verify policy refused this recipient"
    else:
        action = "DUNNO"
    sys.stdout.write("action=%s\n\n" % action)
    sys.stdout.flush()
    attrs = {}
