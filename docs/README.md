# Documentation map

Documentation, source code, installable releases and a live deployment are separate kinds of evidence.
A dated design, an unchecked task list or a passing test is not a release claim.

## Current starting points

| Question | Read |
| --- | --- |
| Device Inbox setup and platform comparison | [English](device-inbox-guide.md) · [简体中文](device-inbox-guide.zh-CN.md) |
| Product and public availability | [README](../README.md), [native apps](../apps/README.md) |
| Wire contracts | [protocol index](protocol/README.md) |
| Testing / actual execution boundaries | [TESTING](TESTING.md), [CI platform boundary](CI-PLATFORM-BOUNDARY.md) |
| Self-hosting and administrator access | [self-hosting](self-hosting.md), [Passkey-only admin](admin-passkeys.md) |
| Upload behavior | [ordered pipeline](upload-pipeline.md), [packing preference](upload-chunk-tuning.md), [CLI resume](cli-resumable-upload.md) |
| CLI publication | [Release and website checks](cli-publication.md) |
| Channel submission history | [macOS](macos-app-store-submission.md), [iOS](ios-app-store-submission.md), [Android](android-development.md) |
| Security reporting / supported fixes | [SECURITY](../SECURITY.md) |

For public downloads see [Apps](https://relayium.com/apps) and
[release history](https://relayium.com/releases). The
[App Store](https://apps.apple.com/app/id6801142976) offers Relayium for
iPhone, iPad and Mac. The iOS and macOS versions advance independently.
See the [native client notes](../apps/README.md) for candidate builds.

## Historical material and plans

[superpowers/README.md](superpowers/README.md) classifies the dated plans and
specifications. They retain the decisions and constraints of their date; do
not turn their unchecked boxes into today's backlog or follow old rollout
commands without current-source validation. The `*-review-*`, `*-report.md`
and `optimization-requirements-2026-07.md` reports likewise carry dated
findings/corrections, not a fresh audit or a new task activation.

Windows has an unsigned x64 desktop preview. Automatic updates are disabled. The two maintained languages are English and
Simplified Chinese; localization archives are not active translations.
