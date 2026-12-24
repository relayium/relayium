# SSH direct transfer and two-way sync candidate

**Source build only.** The public v0.27.0 through v0.29.2 binaries still
reject SSH transfers. Install matching builds on both machines before using
these commands. Keep the public installer, website, archived translations
and release history scoped to the published version until a verified release.

## Access and direction

Use one initiating CLI and one SSH account on the other machine. Both need
Relayium. The remote account needs a POSIX shell and a non-interactive PATH
that contains the new executable as `relayium`. Verify the server key through
a trusted channel and provision known_hosts before automation. The client
uses the system ssh program, strict host key checks and BatchMode. It disables
agent forwarding, X11, PTY allocation and configured port forwards. Use
`-p PORT` and `-i FILE` as needed. A host alias works for IPv6. The remote
account needs read and write access only to the selected data.

File contents, manifests and commands travel via the configured SSH route.
No Relayium login, hosted storage or Relayium relay traffic is involved.
SSH infrastructure such as a configured jump host may be used. Each end
can see the plaintext. Directory names appear in process arguments. Conflict
and preview output can contain file names. Protect logs accordingly.

* `relayium push ./sample peer:incoming` copies into a directory without
  replacement. `push - peer:incoming/new.txt` reads stdin for one new file.
  Missing remote software stops the transfer. No automatic tar extraction.
* `relayium pull peer:incoming/new.txt ./output` receives without replacing
  existing files. A dash as destination streams one file to non-terminal
  stdout. Check the exit code before using that output.
* `relayium sync --checksum ./sample peer:incoming` is a one-way update
  of `incoming/sample`. It supports the existing bounded batches, local
  selection preview, connection check, exclusions and foreground watch.
  Use it for large trees instead of a one-shot push. A single-batch
  `--delete` explicitly authorizes removal in the mirrored subtree.
  The SSH helper runs as that user. The listener's separate `--allow-delete`
  consent applies only to `relayium://`. Multi-batch delete remains disabled.
  Persistent byte checkpoints and in-attempt reconnect are listener features.
* Remote-to-remote copy through a third CLI is unsupported. Run the command
  at one endpoint. No SSH credential is sent to the other CLI.

## Pair two directory roots

Choose existing, non-overlapping dedicated roots on stable filesystems.
Keep a separate backup. For a synthetic example, create different ordinary
text files in two empty rehearsal directories. From the initiating host:

```sh
relayium sync --two-way --init --preview ./rehearsal peer:/srv/rehearsal
relayium sync --two-way --init ./rehearsal peer:/srv/rehearsal
relayium sync --two-way --preview ./rehearsal peer:/srv/rehearsal
relayium sync --two-way --interval 1h ./rehearsal peer:/srv/rehearsal
```

Two-way mode pairs the contents directly, even if the root names differ.
One SSH session carries both directions. Use `--init` only for the first
pairing. It writes a private `.relayium-sync` directory on each side before
the first transfer. Once paired, omit `--init`, including after a failed
transfer. If initialization itself failed on just one end, verify both
mounts, inspect and preserve the metadata separately, and pair fresh roots
only after reconciling their contents. Never automatically recreate state.

Without an interval the command runs once. With an interval it starts now,
then waits that long after each completion or failure. Minimum 1 minute.
The foreground process logs each attempt. An OS supervisor can start it
after reboot. A system timer may instead run the single-pass command.
Use one scheduler per pair. Each active pass locks both roots. A stopped
process schedules no more work. Exit codes for a single pass are 0 for
completion, 1 for error, 2 for usage, 3 for unresolved conflicts and 130
for cancellation. Scheduled runs continue after conflicts and errors.

## Data safety and recovery

Each side keeps the last common content hashes, local cache stamps and a
pair identifier. Each run scans the namespace. Linux and macOS can reuse
hashes for matching device, inode, size, change time and modification time.
The first pass after 24 hours rehashes the data. Force comparisons with
`--checksum` on filesystems with unreliable timestamps. Matching baseline
identities allow sending only manifest differences. A changed file is
transmitted whole and SHA-256 verified before installation. Incomplete
runs can be retried. Already matching files are skipped. A partially written
file starts over. A run is not an atomic snapshot of live applications.

* One-sided changes propagate. Concurrent differing edits, including an
  edit versus removal, leave both sides alone and report a conflict.
  Save both versions separately before resolving. Make both paths identical,
  or remove both intentionally, to clear that conflict on the next scan.
* By default a missing copy is restored. For an intentional removal, first
  preview with `--two-way --trash --preview`. Run with `--trash` to move
  the unchanged counterpart into the retaining machine's history. This
  option is independent of one-way `--delete`. An empty side, over 100
  removals, or more than 10 removals exceeding 10% of the baseline stops
  the run. Renames behave like a new path and a missing old path.
* Old copies displaced by updates and propagated removals stay in
  `.relayium-sync/history/<run>/<relative-path>`. Inspect both machines
  after an interruption. Restore from history into a separate location
  before reconciling. There is no automatic history expiry. Plan for
  retained versions, indexes, staging space and memory for both trees.
* A missing marker, mismatched pair, unreadable tree, symlink, special file
  or ambiguous file paths block the operation. Use real filesystems that
  support hard links, file locking and same-volume rename. Avoid nested
  mounts and simultaneous writes by other tools. The two roots must be
  trusted. In-place changes by running applications can require another pass.
* This synchronizes regular-file contents. Empty directories, permissions,
  owners, timestamps, ACLs, extended attributes and hard-link relationships
  are outside this mode. New files are private (0600 before umask).
  Use dedicated data folders. Do not mix in one-way mirrors. The reserved
  metadata directory is protected from ordinary manifest transfer and pruning.

## Release checklist

Run the SSH and sync tests in [TESTING.md](TESTING.md), verify the native
Windows transport and representative NAS filesystems, then check matched
installer builds. Coordinate the maintained CLI pages, comparisons, translated
guides, crawler text, README, billing and privacy descriptions with the
actual release. The original retirement was introduced in September 2026.
The earlier implementation and private SSH fixtures are in `d0c414087`.
