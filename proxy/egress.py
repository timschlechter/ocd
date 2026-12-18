"""mitmproxy addon for ocd: log every outgoing destination, read content only on request.

Log line on stdout: <time> TAB <client container> TAB <host:port>
OCD_INSPECT=1 decrypts TLS (service proxy-inspect); without it TLS passes through
untouched, so only the host name is visible here.
"""

import os
import socket
import time

INSPECT = os.environ.get("OCD_INSPECT") == "1"
names = {}


def client_name(ip):
    """Container name for an address on the Docker network (reverse DNS), else the address."""
    if ip not in names:
        try:
            names[ip] = socket.gethostbyaddr(ip)[0].split(".")[0]
        except OSError:
            return ip
    return names[ip]


def log(flow):
    stamp = time.strftime("%Y-%m-%dT%H:%M:%S")
    client = client_name(flow.client_conn.peername[0])
    print(f"{stamp}\t{client}\t{flow.request.host}:{flow.request.port}", flush=True)


def client_disconnected(client):
    # Docker reuses addresses: look the name up again for the next connection.
    names.pop(client.peername[0], None)


def http_connect(flow):
    log(flow)


def tls_clienthello(data):
    if not INSPECT:
        data.ignore_connection = True


def requestheaders(flow):
    if flow.request.scheme == "http":
        log(flow)
    if not INSPECT:
        flow.request.stream = True


def responseheaders(flow):
    # Without streaming, mitmproxy holds back a response until it is complete:
    # model output would arrive in one piece. What leaves (requests) is kept in full.
    kind = flow.response.headers.get("content-type", "")
    if not INSPECT or kind.startswith(("text/event-stream", "application/x-ndjson")):
        flow.response.stream = True
