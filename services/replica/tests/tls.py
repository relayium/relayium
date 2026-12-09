"""Check the deployed transport and project ACL with disposable client certificates."""
import os
import json
from pathlib import Path
import subprocess
import sys
import tempfile

from cluster import Cluster, api, eventually, port


def exercise(root, binary):
    def run(*args):
        return subprocess.run(args, cwd=root, check=True, capture_output=True, text=True).stdout

    run("openssl", "req", "-new", "-x509", "-newkey", "rsa:2048", "-nodes",
        "-subj", "/CN=Test CA", "-days", "1", "-keyout", "ca.key", "-out", "ca.crt")
    for name in ["server", "root", "alpha"]:
        run("openssl", "req", "-new", "-newkey", "rsa:2048", "-nodes", "-subj",
            "/CN="+name, "-keyout", name+".key", "-out", name+".csr")
        ext = "subjectAltName=IP:127.0.0.1\nextendedKeyUsage=serverAuth\n" if name == "server" else "extendedKeyUsage=clientAuth\n"
        (root / "cert.ext").write_text(ext)
        run("openssl", "x509", "-req", "-in", name+".csr", "-CA", "ca.crt", "-CAkey", "ca.key",
            "-CAcreateserial", "-days", "1", "-extfile", "cert.ext", "-out", name+".crt")
    endpoint = f"https://127.0.0.1:{port()}"
    peer = f"http://127.0.0.1:{port()}"
    cluster = Cluster(root, 1)
    try:
        cluster.spawn("tls", ["etcd", "--data-dir", str(root/"data"), "--listen-client-urls", endpoint,
                      "--advertise-client-urls", endpoint, "--listen-peer-urls", peer,
                      "--initial-advertise-peer-urls", peer, "--initial-cluster", "default="+peer,
                      "--cert-file", str(root/"server.crt"), "--key-file", str(root/"server.key"),
                      "--client-cert-auth", "--trusted-ca-file", str(root/"ca.crt")])
        def ctl(*args):
            return run("etcdctl", "--endpoints", endpoint, "--cert", "root.crt", "--key", "root.key",
                       "--cacert", "ca.crt", "--command-timeout", "3s", *args)
        st = eventually(lambda: json.loads(ctl("-w", "json", "endpoint", "status"))[0]["Status"])
        for name in ("root", "alpha"):
            ctl("user", "add", name, "--no-password")
            if name != "root":
                ctl("role", "add", name)
                ctl("role", "grant-permission", name, "readwrite", "/relayium/v1/alpha/", "--prefix")
            ctl("user", "grant-role", name, name)
        ctl("auth", "enable")
        cluster_id = format(st["header"]["cluster_id"], "x")
        def gateway(project):
            sock = root/(project+".sock")
            cluster.spawn(project, [binary, "-project", project, "-socket", str(sock),
                          "-endpoints", endpoint, "-cluster-id", cluster_id, "-ca", str(root/"ca.crt"),
                          "-cert", str(root/"alpha.crt"), "-key", str(root/"alpha.key")])
            eventually(sock.exists)
            return sock
        cmd = {"changes": [{"key":"k", "revision":"0", "value":"eA=="}]}
        ok = api(gateway("alpha"), "PUT", "requests/id", cmd)
        assert ok[0] == 200, ok
        forbidden = api(gateway("beta"), "PUT", "requests/id", cmd)
        assert forbidden[0] != 200, forbidden
        assert not json.loads(ctl("-w", "json", "get", "/relayium/v1/beta/", "--prefix")).get("kvs")
        print("PASS mutual TLS and backend denial of cross-project writes")
    finally:
        cluster.close()


if __name__ == "__main__":
    with tempfile.TemporaryDirectory(prefix="replica-tls-", dir="/tmp") as path:
        exercise(Path(path), os.path.abspath(sys.argv[1]))
