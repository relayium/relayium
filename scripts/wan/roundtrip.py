#!/usr/bin/env python3
"""Hosted synthetic probe for the readiness monitor. Requires explicit test credentials.
Use a private directory and a dedicated signed CLI. This consumes hosted quota.
"""
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


def probe(cli, config, src, output):
    if not cli.is_absolute() or not config.is_absolute():
        raise ValueError("absolute paths required")
    data = src.read_bytes()
    if not 0 < len(data) <= 64 << 20:
        raise ValueError("unexpected probe size")
    start = time.monotonic()
    up = subprocess.run([cli, "up", "--config-dir", config, "--json", "--burn",
                         "--ttl", "1h", src.resolve()], check=True, timeout=80,
                        stdin=subprocess.DEVNULL, capture_output=True)
    uploaded = time.monotonic()
    result = json.loads(up.stdout)
    link = result["link"]
    if (result["status"] != "uploaded" or not link.startswith("https://") or
            "#k=" not in link or any(c.isspace() for c in link)):
        raise ValueError("invalid result")
    with tempfile.TemporaryDirectory(dir=output.parent) as dst:
        subprocess.run([cli, "down", "-", dst], input=(link+"\n").encode(),
                       check=True, timeout=80, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
        end = time.monotonic()
        received = Path(dst)/src.name
        if (received.is_symlink() or received.stat().st_size != len(data)
                or hashlib.sha256(received.read_bytes()).digest() != hashlib.sha256(data).digest()):
            raise ValueError("integrity")
        os.link(received, output)
    return {k: round(8 * len(data) / max(t, 1e-6) / 1e6, 8)
            for k, t in (("upload_mbps", uploaded-start), ("download_mbps", end-uploaded))}


if __name__ == "__main__":
    os.umask(0o077)
    try:
        print(json.dumps(probe(Path(os.environ["PROBE_CLI"]), Path(os.environ["PROBE_CONFIG"]),
                               Path(sys.argv[1]), Path(sys.argv[2]))))
    except (OSError, ValueError, TypeError, IndexError, KeyError, AttributeError, subprocess.SubprocessError):
        raise SystemExit("synthetic transfer failed")
