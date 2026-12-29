#!/usr/bin/env python3
"""Synthetic write/read exercise for a dedicated test project. Each pass retains one receipt."""
import base64
import http.client
import json
import os
import secrets
import socket
import sys


def request(path, method, resource, body=None):
    with socket.socket(socket.AF_UNIX) as sock:
        sock.settimeout(18)
        sock.connect(str(path))
        data = json.dumps(body).encode() if body else b""
        sock.sendall((f"{method} /v1/{resource} HTTP/1.1\r\nHost: localhost\r\n"
                      f"Connection: close\r\nContent-Length: {len(data)}\r\n\r\n").encode() + data)
        response = http.client.HTTPResponse(sock)
        response.begin()
        expected = response.length
        raw = response.read(2049)
        if expected is not None and len(raw) < expected and len(raw) <= 2048:
            raise http.client.IncompleteRead(raw, expected - len(raw))
        if len(raw) > 2048:
            raise ValueError("oversize response")
        if response.status != 200:
            return response.status, None
        return response.status, json.loads(raw)


def exercise(paths, call=request):
    """Fail over an ambiguous PUT with identical bytes. A 412 is definitive."""
    key = "synthetic_readiness"
    resource = "keys/" + key
    token = secrets.token_hex(16)
    value = base64.b64encode(os.urandom(32)).decode()
    command = None
    for path in paths:
        try:
            if command is None:
                status, before = call(path, "GET", resource)
                if status == 503:
                    continue
                if status not in (200, 404):
                    return False
                rev = "0" if status == 404 else before["revision"]
                command = {"changes": [{"key": key, "revision": rev, "value": value}]}
            status, receipt = call(path, "PUT", "requests/probe-"+token, command)
            if status == 503:
                continue
            if status != 200 or receipt["applied"] is not True:
                return False
            status, after = call(path, "GET", resource)
            if status == 503:
                continue
            return (status == 200 and after["value"] == value
                    and int(receipt["revision"]) > int(rev)
                    and receipt["revision"] == after["revision"])
        except (OSError, http.client.HTTPException, json.JSONDecodeError, UnicodeDecodeError):
            continue
    return False


if __name__ == "__main__":
    try:
        ok = exercise(os.environ["PROBE_SOCKETS"].split(os.pathsep))
    except (ValueError, KeyError, TypeError):
        ok = False
    sys.exit(0 if ok else 1)
