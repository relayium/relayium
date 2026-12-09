"""Exercise the HTTP API against actual etcd processes. Run with etcd tools on PATH."""
import argparse
import concurrent.futures
import contextlib
import http.client
import json
import hashlib
import tarfile
import os
from pathlib import Path
import socket
import socketserver
import select
import subprocess
import tempfile
import time
import threading


def eventually(operation, timeout=35):
    deadline = time.monotonic() + timeout
    while True:
        try:
            value = operation()
            if value:
                return value
        except (subprocess.CalledProcessError, OSError):
            if time.monotonic() >= deadline:
                raise
        if time.monotonic() >= deadline:
            raise TimeoutError(operation)
        time.sleep(.2)


def port():
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


class Cluster:
    def __init__(self, root, count):
        self.root = root
        ports = set()
        while len(ports) < 2 * count:
            ports.add(port())
        urls = [f"http://127.0.0.1:{p}" for p in sorted(ports)]
        self.clients = urls[:count]
        self.peers = urls[count:]
        self.nodes = {}
        self.processes = []
        self.names = [f"n{i}" for i in range(count)]
        self.members = 3

    def spawn(self, name, cmd, env=None):
        with (self.root / (name + ".log")).open("ab") as log:
            proc = subprocess.Popen(cmd, stdout=log, stderr=log, env=env)
        self.processes.append(proc)
        return proc

    def start(self, i, state):
        cluster = ",".join(f"{self.names[j]}={self.peers[j]}" for j in range(self.members))
        self.nodes[i] = self.spawn(self.names[i], [
            "etcd", "--name", self.names[i], "--data-dir", str(self.root / self.names[i]),
            "--initial-cluster", cluster, "--initial-cluster-state", state,
            "--listen-peer-urls", self.peers[i], "--initial-advertise-peer-urls", self.peers[i],
            "--listen-client-urls", self.clients[i], "--advertise-client-urls", self.clients[i],
            "--snapshot-count", "20", "--snapshot-catchup-entries", "5",
        ])

    def stop(self, i):
        self.nodes[i].kill()
        self.nodes[i].wait()

    def close(self):
        for proc in reversed(self.processes):
            if proc.poll() is None:
                proc.terminate()
        for proc in self.processes:
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait()
        for logfile in self.root.glob("*.log"):
            if "WARNING: DATA RACE" in logfile.read_text():
                raise AssertionError("race detector: " + str(logfile))

    def ctl(self, i, *args):
        result = subprocess.run(["etcdctl", "--endpoints", self.clients[i],
                                 "--dial-timeout", "1s", "--command-timeout", "3s",
                                 "-w", "json", *args], capture_output=True)
        if result.returncode:
            raise subprocess.CalledProcessError(result.returncode, result.args, stderr=result.stderr)
        if args[0] == "move-leader":
            return True
        return json.loads(result.stdout or b"null")

    def status(self, i):
        return self.ctl(i, "endpoint", "status")[0]["Status"]

    def leader(self):
        for i, proc in self.nodes.items():
            if proc.poll() is None:
                st = self.status(i)
                if st.get("leader") == st["header"]["member_id"]:
                    return i + 1
        return 0

    def add(self, i, stage=None):
        leader = eventually(self.leader) - 1
        def admit():
            current = self.ctl(leader, "member", "list")
            for member in current["members"]:
                if self.peers[i] in member["peerURLs"]:
                    return member
            return self.ctl(leader, "member", "add", self.names[i], "--learner",
                            "--peer-urls", self.peers[i])["member"]
        added = eventually(admit)
        self.members += 1
        self.start(i, "existing")
        mid = format(added["ID"], "x")
        if stage is not None:
            target_index = self.status(leader)["raftAppliedIndex"]
            eventually(lambda: self.status(i).get("raftAppliedIndex", 0) >= target_index)
            stage(i)
        eventually(lambda: self.ctl(leader, "member", "promote", mid))
        return mid


def api(sock, method, path, body=None):
    with socket.socket(socket.AF_UNIX) as stream:
        stream.settimeout(20)
        stream.connect(str(sock))
        data = json.dumps(body).encode() if body is not None else b""
        stream.sendall(f"{method} /v1/{path} HTTP/1.1\r\nHost: local\r\nConnection: close\r\nContent-Length: {len(data)}\r\n\r\n".encode() + data)
        response = http.client.HTTPResponse(stream)
        response.begin()
        return response.status, response.read()


def transfer(cluster, cli, source):
    root = cluster.root
    receiver = root / "incoming"
    receiver.mkdir()
    p = port()
    sender_config = str(root / "client-id")
    receiver_config = str(root / "server-id")
    def run(*args):
        return subprocess.run([cli, *args], check=True, capture_output=True, text=True).stdout.strip()
    fp = run("id", "--config-dir", sender_config)
    run("authorize", fp, "--config-dir", receiver_config)
    cluster.spawn("receiver", [cli, "serve", "--bind", "127.0.0.1", "--port", str(p),
                  "--config-dir", receiver_config, "--dir", str(receiver)])
    eventually(lambda: "listening on" in (root / "receiver.log").read_text())
    # A partial file is only staged. Retrying sync must produce the original bytes.
    received = receiver / source.name
    received.write_bytes(source.read_bytes()[:100])
    digest = hashlib.sha256(source.read_bytes()).digest()
    assert hashlib.sha256(received.read_bytes()).digest() != digest
    dropped = threading.Event()
    class InterruptOnce(socketserver.BaseRequestHandler):
        def handle(self):
            with socket.create_connection(("127.0.0.1", p), timeout=10) as backend:
                backend.settimeout(None)
                sockets = (self.request, backend)
                sent = 0
                while ready := select.select(sockets, [], [], 15)[0]:
                    for src in ready:
                        block = src.recv(4096)
                        if not block:
                            return
                        if src is self.request:
                            sent += len(block)
                            if sent >= 16384 and not dropped.is_set():
                                dropped.set()
                                return
                        dst = backend if src is self.request else self.request
                        dst.sendall(block)

    with socketserver.ThreadingTCPServer(("127.0.0.1", 0), InterruptOnce) as proxy:
        worker = threading.Thread(target=proxy.serve_forever)
        worker.start()
        destination = f"relayium://127.0.0.1:{proxy.server_address[1]}"
        try:
            run("sync", "--checksum", "--config-dir", sender_config, str(source), destination)
        finally:
            proxy.shutdown()
            worker.join()
    assert dropped.is_set(), "fixture did not interrupt the transfer"
    assert hashlib.sha256(received.read_bytes()).digest() == digest
    return received


def exercise(root, binary, count, cli):
    cluster = Cluster(root, count)
    with contextlib.ExitStack() as cleanup:
        cleanup.callback(cluster.close)
        for i in range(3):
            cluster.start(i, "new")
        old = eventually(cluster.leader) - 1
        cluster_id = format(cluster.status(old)["header"]["cluster_id"], "x")

        def gateway(project, seeds, suffix=""):
            sock = root / (project + suffix + ".sock")
            cluster.spawn(project + suffix, [binary, "-project", project, "-socket", str(sock),
                          "-endpoints", ",".join(seeds), "-cluster-id", cluster_id, "-test-loopback"])
            eventually(sock.exists)
            return sock

        a = gateway("alpha", cluster.clients[:3])
        b = gateway("beta", cluster.clients[:3])
        cmd = {"changes": [{"key": "account", "revision": "0", "value": "b25l"}]}
        def put(sock, request="first", payload=cmd):
            return api(sock, "PUT", "requests/" + request, payload)

        with concurrent.futures.ThreadPoolExecutor(8) as pool:
            responses = list(pool.map(lambda _: put(a), range(16)))
        first = responses[0]
        assert first[0] == 200 and all(x == first for x in responses), responses
        assert api(b, "GET", "keys/account")[0] == 404
        assert put(b)[0] == 200
        assert put(a, payload={"changes": [{"key": "other", "revision": "0", "delete": True}]})[0] == 409
        stale = put(a, "stale")
        assert stale[0] == 412
        # Keep the connection open until commit, then drop the entire unread response.
        body = json.dumps({"changes": [{"key": "lost", "revision": "0", "value": "eA=="}]}).encode()
        with socket.socket(socket.AF_UNIX) as connection:
            connection.connect(str(a))
            connection.sendall(f"PUT /v1/requests/lost HTTP/1.1\r\nHost: local\r\nContent-Length: {len(body)}\r\n\r\n".encode() + body)
            original = eventually(lambda: cluster.ctl(old, "get", "/relayium/v1/alpha/keys/lost").get("kvs"))[0]
        cluster.stop(old)
        eventually(cluster.leader)
        eventually(lambda: put(a) == first)
        replay_code, replay = put(a, "lost", json.loads(body))
        assert replay_code == 200 and int(json.loads(replay)["revision"]) == original["mod_revision"]
        assert put(a, "stale") == stale
        valid = {"key": "new-key", "revision": "0", "value": "eA=="}
        assert put(a, "atomic", {"changes": [valid, *cmd["changes"]]})[0] == 412
        assert api(a, "GET", "keys/new-key")[0] == 404
        assert put(a, "two-voters", {"changes": [valid]})[0] == 200
        cluster.start(old, "existing")
        eventually(lambda: cluster.status(old))
        print("PASS concurrent replay, project isolation, takeover and lost-response retry", flush=True)

        # Produce enough commits to compact the Raft log before admitting new learners.
        for i in range(48):
            assert put(a, f"fill{i}", {"changes": [{"key": f"k{i}", "revision": "0", "value": "eA=="}]})[0] == 200
        def stage(i):
            # Move only this newly admitted learner's own stopped identity.
            proc = cluster.nodes[i]
            proc.terminate()
            proc.wait(timeout=15)
            source = root / cluster.names[i]
            original = source.rename(root / "offline-learner")
            archive = root / "learner.tar.gz"
            with tarfile.open(archive, "w:gz") as out:
                out.add(original / "member", arcname="member")
            change = {"changes": [{"key": "during-copy", "revision": "0", "value": "eA=="}]}
            assert put(a, "during-copy", change)[0] == 200
            received = transfer(cluster, cli, archive)
            pending = root / "installing"
            pending.mkdir(mode=0o700)
            subprocess.run(["tar", "-xzf", str(received), "-C", str(pending)], check=True)
            pending.rename(source)
            cluster.start(i, "existing")

        stop_writer = threading.Event()
        def write_during_growth():
            revision = "0"
            sequence = 0
            while not stop_writer.is_set():
                payload = {"changes": [{"key": "growing", "revision": revision, "value": "eA=="}]}
                def attempt():
                    code, body = put(a, f"growing-{sequence}", payload)
                    if code == 503:
                        return None
                    assert code == 200, (code, body)
                    return json.loads(body)["revision"]
                revision = eventually(attempt)
                sequence += 1
                stop_writer.wait(.15)
            return sequence, revision
        writers = cleanup.enter_context(concurrent.futures.ThreadPoolExecutor(1))
        cleanup.callback(stop_writer.set)
        ongoing = writers.submit(write_during_growth)
        for i in range(3, count):
            mid = cluster.add(i, stage if i == 3 and cli else None)
            if i == 3 and cli:
                eventually(lambda: cluster.ctl(i, "get", "/relayium/v1/alpha/keys/during-copy",
                                               "--consistency=s").get("kvs"))
                print("PASS checksummed Relayium transfer, offline learner installation and log replay", flush=True)
        def transfer_leadership():
            leader = cluster.leader()
            if leader == count:
                return True
            if leader:
                cluster.ctl(leader - 1, "move-leader", mid)
            return False
        eventually(transfer_leadership)
        eventually(lambda: put(a) == first)
        stop_writer.set()
        writes, revision = ongoing.result(timeout=25)
        assert writes > 1
        code, state = api(a, "GET", "keys/growing")
        assert code == 200 and json.loads(state)["revision"] == revision
        print(f"PASS {writes} ordered conditional writes during membership growth", flush=True)
        print(f"PASS online growth from 3 to {count}, learner catch-up and discovery of new leader", flush=True)
        # Stop enough voters to leave exactly a majority. Then lose one more.
        stopped = list(range((count - 1)//2))
        for i in stopped:
            cluster.stop(i)
        assert put(a,
                   "majority", {"changes": [{"key": "majority", "revision": "0", "value": "eA=="}]})[0] == 200
        live = gateway("alpha", [cluster.clients[-1]], "-minority")
        last = len(stopped)
        cluster.stop(last)
        assert put(live, "minority", {"changes": [{"key": "minority", "revision": "0", "value": "eA=="}]})[0] == 503
        cluster.start(last, "existing")
        eventually(cluster.leader)
        for i in stopped:
            cluster.start(i, "existing")
        eventually(lambda: put(a) == first)
        print(f"PASS {count//2+1}-voter quorum and minority refusal", flush=True)

        backup = root / "snapshot.db"
        subprocess.run(["etcdctl", "--endpoints", cluster.clients[-1], "snapshot", "save", str(backup)], check=True)
        restored = root / "restored"
        subprocess.run(["etcdutl", "snapshot", "restore", str(backup), "--data-dir", str(restored),
                        "--name", "restored", "--initial-cluster", "restored="+cluster.peers[0],
                        "--initial-advertise-peer-urls", cluster.peers[0]], check=True)
        cluster.stop(0)
        cluster.spawn("restored", ["etcd", "--name", "restored", "--data-dir", str(restored),
                      "--listen-peer-urls", cluster.peers[0], "--listen-client-urls", cluster.clients[0],
                      "--advertise-client-urls", cluster.clients[0]])
        def restored_id():
            value = format(cluster.status(0)["header"]["cluster_id"], "x")
            return value if value != cluster_id else None
        cluster_id = eventually(restored_id)
        restored_api = gateway("alpha", cluster.clients[:1], "-restored")
        eventually(lambda: put(restored_api) == first)
        code, record = api(restored_api, "GET", "keys/account")
        assert code == 200 and json.loads(record)["value"] == "b25l"
        assert put(restored_api, "stale") == stale
        print("PASS restored snapshot retains state and both successful and rejected receipts", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("binary", type=os.path.abspath)
    parser.add_argument("--relayium", type=os.path.abspath, help="exercise offline learner transfer using this CLI")
    parser.add_argument("--nodes", type=int, choices=[5, 10], default=5)
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="replica-", dir="/tmp") as path:
        try:
            exercise(Path(path), args.binary, args.nodes, args.relayium)
        except BaseException:
            for logfile in sorted(Path(path).glob("*.log")):
                print(logfile.name, logfile.read_text()[-1200:])
            raise
