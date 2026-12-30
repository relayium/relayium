# Collect files

File collection is off by default. Sign in at `/collect`, review the agreement
and check the acknowledgment before selecting **Agree and enable file collection**.
Activation applies to this account. It does not create an address or move existing
keys. Guests can submit files without a Relayium account. No invitation or
upload password grants download access.

## Account access and privacy

With **Account access**, sign in to the same account on the same site in any
browser to see your links, manage upload passwords and download unexpired files.
No sync code, original browser or backup is needed. Anyone signed in to your
account has this access. Sign out when you finish on shared devices.

- The recipient’s browser creates a distinct key pair per link. The service
  encrypts the receiving private key and any random invitation with AES-256-GCM
  using a separately provisioned master key. The encrypted record is bound to
  the account, link, public key and invitation hash.
- The sender’s browser encrypts the files and file list with a new random key
  for each batch. It seals that key to the receiving public key before upload.
- The server verifies the signed-in browser owns the link, then returns the
  receiving key for decryption in that browser. **The server can decrypt these
  files, names, contact details and messages. This mode does not provide
  end-to-end encryption.** The upload page discloses this before file selection.
  Reopen the page if the link changes while you have it open.
- Ordinary download links, live transfers and Device Inbox retain their own
  encryption models. An operator running a local-key-only server offers a
  different agreement. Its receiving keys require local recovery on a new browser.

The web inbox stays hidden until the server confirms activation for your
account. Choosing **Not now**, checking the box without enabling, or failing
to activate leaves links, passwords, submissions and settings hidden. Return
to the agreement with **Review agreement**. Expiry dates continue to apply.

**Older links.** After activation, open **Previous upload links** to see old
addresses. Activation does not change whether a link accepts uploads. Legacy
fixed PIN addresses appear here separately from random links. Only open and
paused random links count toward the random link limit, including those awaiting
migration.

After activation, use a browser that has the link’s original key, choose
**Enable account access** for that link and review the confirmation. If needed,
restore the original key first. This irreversible choice covers previous and
future submissions on this link. The URL, password and file expiry dates stay
the same. Cancel to keep the original protection. A missing key cannot be
reconstructed from an account login.

If all copies of the key for a fixed email link are lost, open **Manage
previous email link** and choose **Set up this email again**. Confirm permanent
closure only if you are ready to stop using the old password. Set a new
password for the same verified address to resume uploads. Existing files
retain their expiry dates and still require their original key.

## Choosing an address

- **Fixed email link** uses a verified receiving email, for example
  `/receive#team@example.com`. Check the preview, enter six digits or choose
  **Generate**, then select **Activate link**. The preview alone cannot receive
  files. Senders see the email in the URL and need the password for each upload.
  Leading zeroes are allowed.
  **Change password** keeps the URL and received files intact. Saving a new
  password immediately invalidates the old one and interrupts pending uploads.
  For account-managed links, any signed-in browser can show or change the
  current six-digit code. Older passwords without a sealed copy must be replaced
  to enable copying. For local-only links, use the original browser or
  [restore the receiving keys](#moving-to-another-browser).
  **Copy link** and the QR code contain only the URL. **Copy link and password**
  includes the password in a ready-to-send message. Share it only with intended
  senders. Older email passwords work until replaced. Select **Use previous
  password format** on the upload page to enter one.
- Under **Random upload links**, choose **Create password link**. Enter a
  separate password (6–72 bytes) or choose **Generate** for six random digits.
  Copy it on the new link’s card. If you forget it, choose **Change password**
  on that card to replace it without changing the URL.
- Choose **Create password-free link** if anyone with the full link may upload.
  You can add a password later with **Set password**.

Both options under **Random upload links** use random URLs that keep your email
private. Set a title, expiry and limits. Select **One submission only** to accept
one batch, which can contain multiple files within the limits. Copy the entire
URL including the fragment with the random invitation and recipient public key.

Existing permanent random URLs (`/receive/<random-id>`) still require their
own six-digit PIN, with manual reset and optional weekly rotation. Previous
email aliases no longer accept this PIN. Activate a fixed email link with its
own password. Existing files keep their original keys and expiry dates.

- Random links support printable and downloadable QR codes. Keep an
  invitation QR as private as the URL. **Copy link** and the QR code
  contain the selected URL alone. Use **Invitation** to change
  the introduction and review the message before copying. The URL is
  added automatically. Send the PIN or password separately by default,
  or explicitly include it in the invitation for a trusted recipient.
  **Restore default** resets the introduction and turns off inclusion.
  Edits are local to the current view. The browser can show and copy a new
  random link password for up to two minutes after creation or replacement.
  Closing the invitation editor or leaving the page clears it sooner. Later
  you can re-enter it in the invitation. Check the password before
  copying, since the invitation editor cannot verify a re-entered value.
  A pause preserves the address and uses a slot. Resuming does not resurrect
  interrupted uploads. Permanent closure frees the slot. Existing files
  keep their individual expiry dates.

You can schedule an opening time, request up to five answers, list accepted
extensions and write a thank-you message. These settings are visible to
guests. Answers are encrypted with the file list. Required fields and
extensions guide the web form. A modified client can ignore those checks.
Always verify the file source before opening it. Save reusable settings
as a local template. Passwords and start times are excluded.

## Choosing the email for a permanent link

Open **Manage receiving email** in Collect files, or select **Collect files**
in account settings. Both paths require activation before you can manage
the email. If your sign-in provider has verified your email, you can use it
immediately. An Apple private relay address will appear exactly as shown.
To use another address, choose **Change email** or **Use another email**. If no verified email
is available, choose **Add email** or **Verify email**. You can always use
the random link without completing this step.

Enter the eight-digit code in the same browser tab or app within ten minutes.
Only the latest request is valid. After five incorrect attempts, request a new
code. Verification applies only to collection links. It does not change sign-in,
password recovery, account connections or the destination for file alerts.

Binding an email never enables a link automatically. Changing or removing the
bound email disables an active email link and interrupts uploads in progress
to that permanent address. The random URL and PIN stay the same. Removing a
binding makes an eligible verified sign-in email available again. Enable the
new fixed link explicitly by setting its own password.

## Moving to another browser

Account-managed links open after sign-in. Backup and sync are optional and
operate only on keys stored in the current browser. Automatic access on a new
browser does not add a persistent copy to its key vault.

For local-only links, the private key is stored locally in IndexedDB, wrapped with a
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

## Automatic key sync

In **Preferences and history → Key sync**, generate and save a sync code on a
trusted device. Enable sync only after storing it separately. In the other
browser, sign in to the same account on the same site, then enter that code
and choose **Connect this browser**. Open the collection page on each device
to exchange address keys. A connected browser asks for only the encrypted
copies missing locally, up to 64 addresses per request. It uploads local
keys for addresses that have no server copy yet.
If some keys are missing, open the page in a browser that holds them or
restore a local backup there first.

Sync is optional. A sync code is independent of each backup code and of the
sender PIN. The service stores a commitment to the code and encrypted copies
of address keys and temporary invitations. It cannot recover a lost code.
Keep separate backups. **Disable and delete synced copies** removes the
sync copies for the account. It does not remove account-managed keys. Browsers retain keys they already obtained.
Close an old address and create a new one to stop using a compromised key.

## Receiving files

The sender chooses or drops files or a folder. Each file counts separately.
A name, contact and message are optional. These fields are encrypted inside
the file list. Treat all three as unverified text supplied by the sender.
If a new selection exceeds the remaining allowance or the encrypted size
limit, the previous selection stays in place.
On a legacy PIN address, entering or pasting all six digits checks the PIN.
A repeat selection in the same tab can prompt for confirmation based on
file names, sizes and modification times. It cannot prove identical content.
The web client encrypts the manifest and data, seals a fresh content key to
the address public key, and submits one batch. It can resume a disrupted
connection while the page stays open. If final confirmation fails, check
with the recipient before sending again. A successful submission means the
service accepted the batch. The recipient may still need to download it.

### Continuing after closing the page

On browsers with private file storage, IndexedDB and Web Locks the sender
can optionally keep an encrypted copy before sending. This requires about
one extra batch of disk space. When a browser reports its quota, the client
checks the encrypted size plus 1 MiB. With recovery enabled the encrypted
copy is prepared before reserving a slot on the server. Space can
still run out during encryption. Free space or turn off recovery to retry.
Avoid shared computers. Wait until local
encryption finishes and upload begins. To continue after closing the tab,
open the same complete invitation in the same browser profile and choose
**Resume upload**. The browser verifies the encrypted copy and continues
from the server-confirmed position. A pending final acknowledgement can
also be checked without uploading again.

After success, the sender can copy or save a receipt and share its
12-character reference with the
recipient. The reference identifies a submission and grants no access to it.

The server can reap uploads after an idle hour. When a status check confirms
a non-finalizing upload is gone, **Clear and choose files again** removes that
local copy. A network error leaves recovery available. A finalizing checkpoint
uses the original acknowledgement path to check for a completed submission. A changed PIN, pause,
expiry or closure can also invalidate them. Recovery cannot bypass these
checks. The browser removes the checkpoint on success. If a task is stale
or unwanted, use **Discard local task** from the original link. When a collection page
opens, the browser tries to remove orphaned guest directories and inactive
checkpoints older than 24 hours. Active writers hold an exclusive lock.
Clearing site data
also affects any recipient keys stored in that browser. A closed page
does not run uploads in the background.

### Managing submissions

The owner page listens for new submissions and rechecks the list every
minute or when you return. If the listener is unavailable the page falls
back to periodic checks. You can also refresh manually.

- Each list page loads 20 submissions. Filter by address or local date,
  sort by expiry or check which batches still need saving. Expiries within
  one hour are flagged.
- **Review files** unlocks a list locally. **Unlock loaded lists locally**
  checks the loaded lists together. Search covers loaded address titles and
  unlocked file names and messages. Search terms stay in the browser.
- Save one batch or select several. A multi-batch save creates a separate
  directory per batch. A handoff to the browser remains unconfirmed until
  you check the download and mark it saved. The browser keeps receipt IDs,
  expiry and status for this account and filters out expired marks on return.
- To search beyond the first page, choose **Search all matching submissions**.
  The dashboard totals for pending and soon-expiring batches cover all pages.
  Search respects filters and requests up to 16 encrypted lists per call
  where supported. Stop at any time or retry just failed lists. The browser
  can search decrypted names, answers and local annotations. Suspected
  duplicates use names and sizes. Content matches require local reads of
  both files via preview or individual saves of up to 8 MiB.
- Filter unlocked submissions by extension and sender, or specify the
  minimum batch size. CSV export covers loaded matches and includes receipt,
  UTC time, file count, total bytes and status. The export is unencrypted.
- Notes, tags and templates are encrypted locally for this account and
  browser. Clearing site data removes them. When saving batches, optionally
  group by date, address or sender and apply a naming pattern. Check the
  destination before removing the originals.
- Mark a batch unread, read, saved or done. These states follow your account.
  The separate saved-here label describes this browser. Marking a batch done
  takes precedence over automatic read and save updates.
- **Save this file** fetches only the selected encrypted frames when the
  service supports ranges. Each frame is authenticated locally. Older
  versions require reading the entire batch. You can also forward one file.
  Downloads count towards transfer usage. Selected images, audio, video and
  PDF files up to 16 MiB support local preview with a compatible browser.
  Some browsers block embedded PDFs. Use a trusted local viewer in that case.
- Explicit ZIP export holds up to 128 MiB and 10,000 files in memory.
  An immediate retry skips completed batches and confirmed local writes
  within a batch. This browser periodically records the number of confirmed
  writes in encrypted local storage. After reloading, unlock the list and
  check the previously written files before choosing to resume. The browser
  needs fresh access to check a folder. For interrupted individual saves,
  choose **Recheck folder and save missing files** and select the destination
  again. This reads the whole batch and may use network data. Files with
  identical names and bytes are kept. Differences are saved under new names.
  You can forget the local progress without deleting files.
  A browser
  download or an unfinished ZIP cannot confirm individual file saves.
- **Reject and delete** removes a submission. Bulk deletion requires explicit
  confirmation. Deleting files does not refund usage.
- **Manage addresses and limits** can pause, resume or permanently close
  selected addresses. Existing files keep their expiry. For temporary links
  on your current plan, you can apply new limits together. Changes interrupt
  pending uploads and preserve previous usage. Each address is updated
  separately. Check any failed items before retrying.

Anyone with access can submit arbitrary content. Verify the sender and inspect
files before opening them. The service does not verify that a submission is safe to open.

Pin addresses to the top or collapse them in this browser. **Edit settings**
changes the title, description, optional password and expiry. Fixed email links always require a password. Legacy random addresses
keep their PIN controls. The total lifetime of a temporary link remains
bounded by its original and current plans. You can freeze either type of
address for 15 minutes to one day and set a lower rate of new submissions.
Editing title, instructions or rate keeps authorized uploads active.
Changing the password, deadline or form, or freezing an address, invalidates
pending uploads. Completed files keep their own expiry.

Per-address counters cover successful opens, accepted upload starts,
completions and failed password submissions since tracking began. Retries
of an acknowledged start or finish reuse the same submission. A rate of
zero uses the existing default limits. Three or more password failures on
the address within the last hour prompt a reminder. The counters contain
no sender addresses, passcodes or filenames.

## Personalization, notifications and history

Open **Preferences and history** on the owner page.

- **Appearance** sets a display name, welcome message and accent color for
  all addresses. Guests see these after access checks. They are entered
  by the recipient and are not verified identity information.
- **Alerts** can ask the browser to show a generic notification while this
  page is open in the background. Browser sleep or throttling can delay it.
  The collection page also warns when PIN rotation is due within a day,
  a rotation has been observed, or an address or pending file on the page
  expires within an hour. Closing the page stops those checks.
- **Notify after closing this page** appears when Web Push is configured
  and available. Subscribing allows a generic notification through the
  browser vendor. The service sends a wake-up with no message body.
  Signing out or revoking the session stops future dispatch. Notifications
  already accepted by the browser provider may still arrive. A quiet period
  can defer and combine alerts for this subscription. Check the time zone
  when travelling. Email preferences are separate.
- Separately, verified accounts on an
  SMTP-enabled service can opt into email alerts. The service coalesces
  messages with a 15-minute minimum interval per account. Delayed mail
  is retried by the cleanup worker. The durable claim keeps a notice pending
  until SMTP accepts it. A crash after acceptance but before acknowledgement
  can result in another notice after the retry interval. Messages link to `/collect` and omit
  filenames, PINs, passwords, address titles and invitations.
- **History** charts completed batches and lists file counts and sizes by UTC day
  over the last 30 days, starting when history recording was enabled on
  the service. Deleting or expiring a file leaves its aggregate counts.
  Daily history and rolling quota windows have different boundaries.

## Receiving on another device

Sign in to the same account on the device. Enable key sync first in the
browser or Mac app that has the address key. Use the **key sync code** for in-app
review. The backup recovery code and the six-digit sender PIN serve
different purposes. By default, the app uses the code only for the current
operation or open panel. On a private device you can explicitly remember a
verified code in platform-protected storage and forget it later. The app
fetches an encrypted copy of the selected address key and verifies and
decrypts the submission locally. Opt in to new arrival checks in the receiving view. On Windows,
Android and Apple devices these continue after leaving the view for the
current app session. Checks run about once a minute while the OS allows
execution. Signing out stops the checks. A suspended or closed app may miss
alerts. On Apple devices and Windows, eligible downloads can reconnect
up to three times during a save. Closing the app ends that save.

- On macOS or iOS choose **Receive in app**. Choose a reference, review
  the file list and confirm saving. On macOS choose a parent folder.
  On iOS the app uses its received-files location.
- On Android and Windows use the list or a reference and the sync code.
  Review the file names before confirming a save destination. Windows
  reviews the list only. On Apple devices and Android you can open
  supported files after saving. Only open files you trust.
- Disabling key sync removes server copies. It cannot erase a key already
  opened on another device or recall a saved file. **Review on the web**
  is also available and opens a separate browser sign-in.

Alternatively choose **Send to my device** after web review. Device Inbox
uses fresh encryption and additional transfer and storage. Only files go
to the chosen device. The address key and sender note stay in the browser.
Above 32 MiB, the browser requires private storage for an encrypted
temporary copy. An interrupted copy is cleaned on the next visit when
its lock is free. The browser lists up to 20 recent delivery references.
A queued delivery can be cancelled while waiting. **Saved on device**
requires the device's confirmed save. Check the destination before
retrying a transfer with an unknown outcome.

## Default limits

Every plan has one optional fixed email address in addition to its temporary links. Existing permanent PIN addresses can remain active alongside it.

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

## Server configuration for account access

Before enabling account access, deploy compatible server and web versions.
Set `RELAYIUM_COLLECTION_KEY_FILE` to an absolute path to a dedicated regular
file with exactly 32 random binary bytes, readable only by the service user
(mode 0400 or 0600). Keep the file outside the database, source tree, web
root and logs. Use a protected secret mount on each instance with the same
key and back it up separately. Serve the application and API over HTTPS.
Never record request or response bodies on collection endpoints.

Without a configured key on a fresh database, the server offers only the
local-key agreement. After provisioning, startup checks the stored fingerprint
and fails if the key is missing, invalid or changed. Do not generate a new
file on restart or replace it in place. There is no automatic key rotation.
Restore the matching key and database together. Avoid mixed-version writers
or a downgrade to a release unaware of custody and upload disclosures.

`PUT /api/collections/agreement` records the authenticated owner, agreement
version and acceptance time. Local-only consent does not authorize custody.
New web links on a managed server include the receiving material in the
creation transaction. `PUT /api/collections/{link}/account-key` migrates an
individual link with its original key, current revision and explicit notice.
Wait until pending submissions finish. `POST /api/collections/account-keys`
requires an owner browser session. It returns only requested keys, with
private no-store responses. Closing a link keeps unexpired files accessible.
When the link record is cleaned up, its managed envelope is deleted with it.
The guest API never returns the receiving private key.

## Integration notes

Serve the built `collect.html` shell at `/collect` and the private `receive.html`
shell at `/receive` and `/receive/<32 lowercase hexadecimal characters>`.
The email link uses the existing `/receive` shell. Its URL fragment
is read in the browser and the email is sent in the body of the access
and upload requests. The Go SPA handler supports these paths. Other front ends need equivalent
routing and should not cache private APIs or log request bodies and secrets.

The owner API uses `/api/collections`. The client keeps an ETag in memory
for conditional requests. The client supplies a page limit from 1 to 100
and follows the returned cursor with unchanged filters. Omitting the limit
retains the legacy full list. A conditional hit skips fetching submission
records after computing the authorized metadata, version and filtered count.
The authenticated change listener holds a request for up to 45 seconds.
It returns a hint only. The normal authenticated list supplies the data. A backup uses a separate random
256-bit recovery key and AES-GCM with version, origin and account bound as
additional authenticated data. Files larger than 2 MiB are rejected.

The settings endpoint `PUT /api/collections/{link}/settings` requires
the observed revision. A stale edit returns 409. `PUT /api/collections/marks`
updates up to 100 submissions in one transaction. `status` filters the
owner list before pagination. Search terms and decrypted names remain local.

Web Push defaults to off. The HTTPS service can optionally load a dedicated
P-256 private key as unpadded base64url of the raw 32 bytes from
`RELAYIUM_COLLECTION_VAPID_KEY`. Keep it in the deployment secret store
and use the same key across instances. Rotating it requires resubscription.
`/api/collections/push` uses a current browser session. Treat the subscription
endpoint as sensitive. Supported providers are Apple Web Push, Mozilla
Autopush and Google FCM. Redirects are refused. A revoked session cannot
claim a new dispatch. Invalid subscriptions are removed on 404 or 410.
Delivery depends on vendor support for empty pushes and OS notification
permissions. A private mail server and Web Push are independent options.

Guest access uses a distinct
`/api/collect/` namespace and a per-upload credential. The holder cannot list
or fetch submissions. The service looks up temporary invitations by hash. Account access also
retains an encrypted invitation. PINs and passwords are verified with bcrypt.
Fixed PIN recovery uses a sealed copy. After a lost start response, the client retries once
with the same session and encrypted payload. The service only returns the
pending upload ID before the first bytes arrive, for a matching request
on the same live revision. Scheduled cleanup rotates due PINs. Expired PINs are
rejected even between sweeps. Attempt throttles are per server process.

The service sees the invitation settings and form labels, declared file count,
sizes, submission times and ciphertext. It checks declared counts, ciphertext
length and capacity on admission and commit. The recipient checks the actual
decrypted file count, sizes and paths before offering a save. A dishonest
sender can waste reserved capacity with an unusable submission.

The fleet settings page has separate policy controls for each plan. Saving
requires administrative confirmation and records a policy audit event.
Disabling submissions keeps owner review and deletion available.
