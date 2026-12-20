"""Private three-voter, two-gateway test. Never consumes production paths."""
import base64
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time

from cluster import Cluster, api, eventually


def exercise(root, gateway, repair):
    c = Cluster(root, 3)
    try:
        for i in range(3):
            c.start(i, "new")
        old = eventually(c.leader) - 1
        cid = format(c.status(old)["header"]["cluster_id"], "x")
        sockets = [root / f"{i}.sock" for i in range(2)]
        processes = []
        for i, sock in enumerate(sockets):
            processes.append(c.spawn(f"gateway{i}", [
                gateway, "-project", "repair", "-socket", str(sock),
                "-endpoints", ",".join(c.clients), "-cluster-id", cid, "-test-loopback"]))
            eventually(sock.exists)
        roots = [root / f"mirror{i}" for i in range(3)]
        for d in roots:
            d.mkdir(mode=0o700)
        data = os.urandom(300000)
        key = hashlib.sha256(data).hexdigest()
        (roots[0] / key).write_bytes(data)
        plan = {"expires": int(time.time())+180, "objects": [{"size": len(data), "digest": key}]}
        status, body = api(sockets[0], "PUT", "requests/issue", {"changes": [
            {"key": "repair_manifest", "revision": "0",
             "value": base64.b64encode(json.dumps(plan).encode()).decode()}]})
        assert status == 200
        revision = json.loads(body)["revision"]
        args = [repair, "-gateways", os.pathsep.join(map(str, sockets)),
                "-mirrors", os.pathsep.join(map(str, roots))]
        worker = c.spawn("worker", [*args, "-every", "1s"])
        recovered = roots[2] / (key + ".recovered")
        eventually(recovered.exists)
        assert recovered.read_bytes() == data
        processes[0].kill()
        processes[0].wait()
        c.stop(old)
        eventually(c.leader)
        (roots[0] / key).write_bytes(bytes(len(data)))
        recovered.unlink()
        eventually(recovered.exists)
        assert worker.poll() is None and recovered.read_bytes() == data
        read = [*args, "-read", key]
        assert subprocess.check_output(read, timeout=20) == data
        assert api(sockets[1], "PUT", "requests/withdraw", {"changes": [
            {"key": "repair_manifest", "revision": revision, "delete": True}]})[0] == 200
        denied = subprocess.run(read, capture_output=True, timeout=20)
        assert denied.returncode and not denied.stdout
        print("PASS leader and gateway loss, corruption, repair, verified read, withdrawal")
    finally:
        c.close()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(dir="/tmp") as temp:
        exercise(Path(temp), *sys.argv[1:])
