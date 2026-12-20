"""Exercise a real 1+2 partition while all three voters and clients remain running."""
import asyncio
import contextlib
import os
from pathlib import Path
import sys
import subprocess
import tempfile
from urllib.parse import urlsplit

from cluster import Cluster, api, eventually

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from probe import exercise as write_read


class PeerNetwork:
    def __init__(self, ports):
        self.targets = {f"member-{i}.test:{p}": i for i, p in enumerate(ports)}
        self.ports = ports
        self.isolated = None
        self.connections = set()

    async def forward(self, source, reader, client):
        remote = None
        self.connections.add(client)
        try:
            header = await reader.readuntil(b"\r\n\r\n")
            target = urlsplit(header.split(b" ", 2)[1].decode()).netloc
            dest = self.targets.get(target)
            if dest is None or self.isolated in (source, dest):
                return
            upstream, remote = await asyncio.open_connection("127.0.0.1", self.ports[dest])
            remote.write(header)

            async def copy(src, dst):
                while data := await src.read(65536):
                    dst.write(data)
                    await dst.drain()
            tasks = [asyncio.create_task(copy(reader, remote)), asyncio.create_task(copy(upstream, client))]
            await asyncio.wait(tasks, return_when=asyncio.FIRST_COMPLETED)
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)
        except (ConnectionError, asyncio.IncompleteReadError, OSError):
            pass
        finally:
            self.connections.discard(client)
            client.close()
            if remote:
                remote.close()

    def isolate(self, member):
        self.isolated = member
        for connection in list(self.connections):
            connection.close()


async def exercise(root, binary):
    cluster = Cluster(root, 3)
    ports = [urlsplit(url).port for url in cluster.peers]
    network = PeerNetwork(ports)
    async with contextlib.AsyncExitStack() as cleanup:
        # Python 3.13 waits for active connections when closing a server.
        # Stop voters first so their long-lived peer streams cannot block exit.
        proxies = []
        for i in range(3):
            async def handle(r, w, member=i):
                await network.forward(member, r, w)
            proxy = await asyncio.start_server(handle, "127.0.0.1", 0)
            await cleanup.enter_async_context(proxy)
            proxies.append(proxy)
        cleanup.callback(cluster.close)
        advertised = [f"http://member-{i}.test:{p}" for i, p in enumerate(ports)]
        initial = ",".join(f"n{i}={ep}" for i, ep in enumerate(advertised))
        for i, proxy in enumerate(proxies):
            proxy_port = proxy.sockets[0].getsockname()[1]
            env = dict(os.environ, HTTP_PROXY=f"http://127.0.0.1:{proxy_port}", NO_PROXY="127.0.0.1")
            cluster.nodes[i] = cluster.spawn(f"n{i}", [
                "etcd", "--name", f"n{i}", "--data-dir", str(root/f"n{i}"),
                "--initial-cluster", initial, "--listen-peer-urls", cluster.peers[i],
                "--initial-advertise-peer-urls", advertised[i], "--listen-client-urls", cluster.clients[i],
                "--advertise-client-urls", cluster.clients[i]], env=env)

        old = await asyncio.to_thread(eventually, cluster.leader) - 1
        st = await asyncio.to_thread(cluster.status, old)
        cid = format(st["header"]["cluster_id"], "x")
        sock = root/"app.sock"
        cluster.spawn("gateway", [binary, "-project", "alpha", "-socket", str(sock), "-cluster-id",
                                  cid, "-endpoints", ",".join(cluster.clients), "-test-loopback"])
        await asyncio.to_thread(eventually, sock.exists)
        def submit(key):
            return api(sock, "PUT", "requests/"+key, {"changes":[{"key":key, "revision":"0", "value":"eA=="}]})
        assert (await asyncio.to_thread(submit, "before"))[0] == 200
        assert await asyncio.to_thread(write_read, [sock])
        network.isolate(old)
        def new_leader():
            for i in range(3):
                if i != old:
                    st = cluster.status(i)
                    if st["header"]["member_id"] == st.get("leader"):
                        return True
        await asyncio.to_thread(eventually, new_leader)
        await asyncio.to_thread(eventually, lambda: submit("after")[0] == 200)
        assert await asyncio.to_thread(write_read, [root/"unavailable.sock", sock])
        def isolated_write():
            try:
                cluster.ctl(old, "put", "/fixture/isolated", "x")
            except subprocess.CalledProcessError as exc:
                assert b"deadline exceeded" in exc.stderr or b"no leader" in exc.stderr, exc.stderr
                return
            raise AssertionError("isolated voter acknowledged a write")
        await asyncio.to_thread(isolated_write)
        assert cluster.nodes[old].poll() is None
        network.isolate(None)
        def caught_up():
            return cluster.ctl(old, "get", "/relayium/v1/alpha/keys/after", "--consistency=s").get("kvs")
        await asyncio.to_thread(eventually, caught_up)
        print("PASS isolated running leader refused writes, majority elected and wrote, healed member caught up")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="replica-partition-", dir="/tmp") as path:
        try:
            asyncio.run(exercise(Path(path), os.path.abspath(sys.argv[1])))
        except BaseException:
            for logfile in Path(path).glob("*.log"):
                print(logfile.name, logfile.read_text()[-1600:])
            raise
