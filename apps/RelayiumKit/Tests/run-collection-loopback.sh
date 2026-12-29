#!/bin/bash
# Exercise the native collection client against a disposable Go account.
# Requires Swift, Go, Python 3 and the package dependencies.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../../../server"
scratch=$(mktemp -d)
cleanup() {
    for file in "$scratch/fixture.go" "$scratch/overlay.json"; do
        if [[ -f "$file" ]]; then unlink "$file"; fi
    done
    rmdir "$scratch"
}
trap cleanup EXIT
cat >"$scratch/fixture.go" <<'GO'
package account

import (
    "encoding/json"
    "os"
    "os/exec"
    "path/filepath"
    "testing"
)

type nativeTestMail struct {
    Mailer
    path string
}

func (m nativeTestMail) SendMailboxCode(_ string, code string) error {
    return os.WriteFile(m.path, []byte(code), 0600)
}

func TestNativeCollectionClient(t *testing.T) {
    c := newCollectTest(t)
    if _, err := c.store.db.Exec("UPDATE users SET email_verified=1 WHERE id=?", c.owner); err != nil { t.Fatal(err) }
    params, err := json.Marshal([]string{c.ts.URL, c.owner, c.token})
    if err != nil { t.Fatal(err) }
    path := filepath.Join(t.TempDir(), "fixture.json")
    if err := os.WriteFile(path, params, 0600); err != nil { t.Fatal(err) }
    c.svc.mailer = nativeTestMail{c.svc.mailer, path+".code"}
    command := exec.Command("swift", "test", "--disable-automatic-resolution", "--filter", "CollectionManagementTests")
    command.Dir = "../../apps/RelayiumKit"
    command.Env = append(os.Environ(), "RELAYIUM_NATIVE_COLLECTION_FIXTURE="+path)
    command.Stdout, command.Stderr = os.Stdout, os.Stderr
    if err := command.Run(); err != nil { t.Fatal(err) }
}
GO
python3 - "$scratch" <<'PY'
from pathlib import Path
import json, sys
root = Path(sys.argv[1]).resolve()
test = Path.cwd() / "account" / "native_collection_client_test.go"
(root / "overlay.json").write_text(json.dumps({"Replace": {str(test): str(root / "fixture.go")}}))
PY
go test -count=1 -timeout=20m -v -overlay="$scratch/overlay.json" -run '^TestNativeCollectionClient$' ./account
