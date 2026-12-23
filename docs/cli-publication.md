# CLI publication check

Use the stable tag from the completed release run. The release history in the
website checkout may still be one version behind. Run the checks from `web/`
with Node 24. For example, to check the v0.29.1 release during its rollout:

```sh
npm run check:cli-release -- v0.29.1
npm run check:cli-release -- v0.29.1 --assets
npm run check:cli-release -- v0.29.1 --live
```

- The default offline check compares the tag to the first CLI release, checks
  the maintained English and Simplified Chinese guides, installer and
  `llms.txt`, and compares the committed pages and sitemap to in-memory
  generation. It leaves the checkout alone. A historical “since” version
  stays attached to the feature that introduced it.
- `--assets` also checks GitHub's public stable version and follows the
  installer's latest-download aliases for all six CLI archives, checksums
  and signature. It checks the versioned targets, CDN and reported lengths
  with HEAD requests. If the socket closes before a HEAD response, the
  script reports the interruption and retries once within the original
  15-second timeout. HTTP errors and mismatches fail immediately.
  Use the signed installer separately for signature,
  checksum and executable version verification.
- `--live` adds the public release history and cloud guide in both maintained
  languages, plus the public installer and `llms.txt`. Each stage reports
  separately. Exit codes are 0 for success, 1 for incomplete or mismatched
  evidence and 2 for invalid arguments.

The [read-only audit](../.github/workflows/cli-publication.yml) runs separately
after a successful CLI release. It uses the default branch and reads public
endpoints. A site lag can be expected while the docs change is being reviewed.
Update the release history and current-version references, review both guides,
regenerate with `npm run gen:pages`, then check the diff and rerun the offline
check. After the normal website rollout, run the audit manually with the same
tag while it is still latest. If the public assets check failed, inspect the
release and installer first. Avoid retagging or re-signing a release to fix a
website discrepancy.
