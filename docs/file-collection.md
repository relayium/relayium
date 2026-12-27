# Collect files on the web

Sign in at `/collect` to receive files from people who do not have a Relayium
account. Device Inbox remains the destination for deliveries between your own
devices. Collection submissions always wait for your review.

## Choosing an address

- For repeat senders, turn on **Permanent address**. The public path is
  `/receive/<random-id>`. It contains neither an email address nor a PIN.
  Send the six-digit PIN separately. Resetting it keeps the same URL and
  invalidates pending uploads. Weekly rotation is on by default. Turning
  rotation on or off also issues a new PIN.
- For a class, project or one-off request, use **Temporary link**. Give it a
  title, instructions, a deadline and smaller limits if needed. A password
  is optional. Anyone with an unprotected link can use its remaining capacity.
  The URL fragment holds a random invitation and the recipient public key.
  Copy the entire URL, including everything after the hash.
- Both options support QR codes. Passwords and PINs stay out of the QR code.
  A pause preserves the address and uses a slot. Resuming does not resurrect
  interrupted uploads. Permanent closure frees the slot. Existing files
  keep their individual expiry dates.

## Moving to another browser

Each address has a private key stored locally in IndexedDB, wrapped with a
non-extractable AES-GCM key. Signing in alone cannot recover it. Before
clearing site data or switching browsers, open **Back up or restore collection
keys** on the original browser.

1. Choose **Create encrypted backup** and check the number of included
   addresses. Only keys available in this browser for listed addresses are
   included. Create a new backup after adding an address.
2. Save the `.rkeys` file and keep its recovery code separately. Each export
   has its own code. The service cannot recover a lost code. The file contains
   encrypted address keys and temporary invitations. It contains no submitted
   files, login credentials, sender passwords or PINs.
3. Sign in on the same site and account in the destination browser. Select
   the file, enter its recovery code and choose **Restore in this browser**.
   The app checks the file locally, matches keys to the current addresses
   and adds only missing keys. Existing keys are preserved. Neither the
   backup nor the code is uploaded.

Keep both items private. Someone with both can recover invitation secrets
and decrypt any corresponding ciphertext they can obtain. The original
browser retains access after a restore. A PIN reset cannot recover or revoke
a private key. If no browser or usable backup remains, close the inaccessible
address and create a new one for future submissions.

## Receiving files

The sender chooses or drops files or a folder. Each file counts separately.
If a new selection exceeds the remaining allowance or the encrypted size
limit, the previous selection stays in place.
The web client encrypts the manifest and data, seals a fresh content key to
the address public key, and submits one batch. It can resume a disrupted
connection while the page stays open. Closing or reloading the tab ends
the transfer. If final confirmation fails, check with the recipient before
sending again. A successful submission means the
server accepted the batch. It does not certify that the recipient saved it.

The visible collection page checks for updates every 20 seconds. You can
also refresh manually. Filter by address, sort by expiry or check which
batches still need saving. The page flags files expiring within one hour.
Choose **Review files** to decrypt the list locally. Save one batch or select
several to save together. For a multi-batch save, each batch has a separate
directory. A download handed to the browser still needs confirmation in
your downloads list. Save indicators last for this visit only.
**Reject and delete** removes a submission without refunding usage.
Anyone with access can submit arbitrary content. Verify the sender and inspect
files before opening them. The server cannot scan encrypted contents.

## Default limits

Every plan has one optional permanent address in addition to its temporary links.

| Plan | Temporary links | Files per submission | Submissions | Total plaintext | Link lifetime | Concurrent uploads |
|---|---:|---:|---:|---:|---:|---:|
| Free | 1 | 5 | 5 | 10 MB | 24 h | 1 |
| Plus | 3 | 30 | 30 | 1 GB | 72 h | 2 |
| Pro | 10 | 100 | 100 | 5 GB | 7 days | 3 |
| Max | 30 | 300 | 500 | 10 GB | 14 days | 4 |

The count and byte limits apply over a temporary link's lifetime or a rolling
24 hours on the permanent address. MB and GB use decimal units. Free also
shares 5 submissions and 10 MB across both methods in any rolling 24 hours,
and allows 3 new temporary links during that window. Address replacement is
limited to 3 creations per 24 hours. Regular PIN rotation does not recreate
an address. Concurrent submissions reserve capacity until settled or reaped.
The dashboard includes reservations and shows when the next committed
usage will leave the shared 24-hour window if that limit has been reached.

Storage placement, encrypted object size, account quota, retention and metered
traffic may reduce capacity further. Existing own-node billing rules apply.
The encrypted manifest is limited to 64 KiB. A batch must contain at least
one nonempty file. On a plan upgrade, the owner can explicitly raise an
existing link's limits without changing its URL or clearing prior use.
New lower plan caps apply to admission immediately.

## Integration notes

Serve the built `collect.html` shell at `/collect` and the private `receive.html`
shell at `/receive` and `/receive/<32 lowercase hexadecimal characters>`.
The Go SPA handler supports these paths. Other front ends need equivalent
routing and should not cache private APIs or log request bodies and secrets.

The owner API uses `/api/collections`. The client keeps an ETag in memory
for conditional requests. An unchanged response has no body. The server
still computes the authorized snapshot. A backup uses a separate random
256-bit recovery key and AES-GCM with version, origin and account bound as
additional authenticated data. Files larger than 2 MiB are rejected.

Guest access uses a distinct
`/api/collect/` namespace and a per-upload credential. The holder cannot list
or fetch submissions. Temporary invitations are stored as hashes. PINs and
passwords are verified with bcrypt. PIN recovery for the creating browser
uses a sealed copy. After a lost start response, the client retries once
with the same session and encrypted payload. The service only returns the
pending upload ID before the first bytes arrive, for a matching request
on the same live revision. Scheduled cleanup rotates due PINs. Expired PINs are
rejected even between sweeps. Attempt throttles are per server process.

The service sees the invitation title and instructions, declared file count,
sizes, submission times and ciphertext. It checks declared counts, ciphertext
length and capacity on admission and commit. The recipient checks the actual
decrypted file count, sizes and paths before offering a save. A dishonest
sender can waste reserved capacity with an unusable submission.

The fleet settings page has separate policy controls for each plan. Saving
requires administrative confirmation and records a policy audit event.
Disabling submissions keeps owner review and deletion available.
