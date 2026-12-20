// The installer certificate is separate from the feed signature. The pin is
// SHA-256 over the DER leaf certificate supplied out of band by the publisher.
import { spawnSync } from "node:child_process";
import { resolve } from "node:path";

const script = `
$ErrorActionPreference = "Stop"
$path = $env:RELAYIUM_VERIFY_PATH
$before = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
$s = Get-AuthenticodeSignature -LiteralPath $path
if ($s.Status -ne 'Valid' -or $s.SignatureType -ne 'Authenticode' -or
    !$s.SignerCertificate -or !$s.TimeStamperCertificate) { throw 'Invalid signed installer' }
$after = (Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
if ($before -ne $after) { throw 'Installer changed' }
$leaf = $s.SignerCertificate.GetCertHashString([System.Security.Cryptography.HashAlgorithmName]::SHA256)
Write-Output "$leaf $after"
`;

export function verifyInstaller(file, pin, execute = spawnSync) {
  if (!file || !/\.exe$/i.test(file) || !/^[a-f0-9]{64}$/i.test(pin)) {
    throw new Error("Expected .exe installer and publisher certificate SHA-256");
  }
  if (execute === spawnSync && process.platform !== "win32") {
    throw new Error("Authenticode verification requires Windows");
  }
  const check = execute("pwsh", ["-NoLogo", "-NoProfile", "-NonInteractive", "-Command", script], {
    env: { ...process.env, RELAYIUM_VERIFY_PATH: resolve(file) },
    timeout: 60000, encoding: "utf8", windowsHide: true,
  });
  const proof = /^([a-f0-9]{64}) ([a-f0-9]{64})$/i.exec(check.stdout?.trim() ?? "");
  if (check.status !== 0 || !proof || proof[1].toLowerCase() !== pin.toLowerCase()) {
    throw new Error("Signed installer verification failed");
  }
  return proof[2].toLowerCase();
}
