# Contributing

Record targets macOS 15+ on Apple Silicon with Swift 6 and requires Xcode 27
or newer for development. Hosted CI and releases select
Xcode 27.0 build `27A266a` through `scripts/ci/select-stable-xcode.sh`. The
shared validation gate uses Swift Build by default following the successful
hosted default-engine trial. GitHub's `xcode-27` runner is still public preview;
the repository owner explicitly accepted that infrastructure risk on September
21, 2026. The released compiler build is pinned and required checks fail closed.
See [ADR 0020](adr/0020-xcode-27-release-toolchain.md) and the
[readiness record](testing/macos-27-readiness.md). The macOS 15 deployment
target, Apple Silicon support and privacy/signing contracts are unchanged.
Only [CodeQL](testing.md#codeql-coverage) uses a separate analysis toolchain.

Keep the development checkout and its `.build` directory on local APFS outside
an iCloud Drive or other File Provider synced folder. Xcode 27's Swift Build
test-bundle signing can fail with “resource fork, Finder information, or similar
detritus not allowed” when File Provider attaches metadata to generated bundles.
Use a clean local checkout and rerun the failed validation there; do not disable
signing or weaken the package guards. Keep recording and acceptance evidence
local and separate from disposable build output.

Run the commands below from the repository root.

## Before opening a change

1. Keep screenshot, recording, transcription, clipboard, and plugin data local.
2. Put reusable domain logic in `RecordCore`; keep AppKit, ScreenCaptureKit,
   AVFoundation, and other hardware APIs behind adapters. See the
   [architecture guide](architecture.md) for module ownership.
3. Add deterministic tests for every bug fix and state transition that can be
   exercised without TCC or physical devices.
4. Document intentional security, compatibility, or data-format decisions in
   an [ADR](adr/) when they affect more than one component.
5. Avoid new dependencies when an Apple framework or a small local type is
   sufficient.

Dependency changes require an explicit review for network clients, telemetry,
process launching, file access, and implicit model downloads. Product targets
must pass `scripts/ci/check-local-only.sh`; do not weaken its patterns or add a
main-app network entitlement without a user-approved replacement for
[ADR 0002](adr/0002-local-only.md). Sparkle is a reviewed exception under
[ADR 0004](adr/0004-signed-updates-and-login.md).
[ADR 0017](adr/0017-sandboxed-parakeet-model-download.md) separately permits the
fixed-asset Parakeet XPC downloader; changes to its URL, allowed hosts, protocol,
or exact entitlement set require renewed privacy review.
[ADR 0025](adr/0025-reviewed-diagnostics.md) permits the separate report sender
to submit only the reviewed, validated diagnostic preview to its fixed endpoint.
The [local-only boundary](security/local-only-boundary.md) documents enforcement.

## Build and validate

For standard local development testing, run `node scripts/test.mjs`. It runs
`validate.sh --full`, native Apple transcript cleanup on synthetic examples, and
Jev semantic review. It does not replace the package and sanitizer checks in
`local-gate.sh`. See [setup and interpretation](testing/jev.md). Use
`node scripts/test.mjs --offline` explicitly for the deterministic subset. Node
20.9+ is required for the offline adapter tests; no npm dependencies are added.

For scope-aware repository validation (also used by hosted CI), run:

```sh
./scripts/ci/validate.sh
```

This entry point selects the smallest safe gate. Documentation-only changes
check Markdown fences, local links and heading anchors, and whitespace. It uses
Python 3.9+ and Git, with no network calls, Swift build, or package assembly.
External URLs are not checked. The supported Markdown link forms are inline and
reference links; raw HTML links are outside this check.

The comparison includes committed, staged, unstaged, and untracked changes
against the merge base with `origin/main`. Keep that ref current with
`git fetch origin`; use `--base <revision>` to choose another comparison base.
Missing history, unknown files, and mixed changes use full validation. The
allowlist covers ordinary Markdown in `docs/`, the root overview/changelog/agent
instructions, community guides, the PR template, and `containers/README.md`.
`LICENSE`, `THIRD_PARTY_NOTICES.md`, and model-pack attribution remain full-gate
inputs because they are distributed with the app or model. Executable files
and symbolic links cannot take the lightweight path.

Full validation runs the shared source checks and tests, verifies the resolved
dependency lock, and builds the release CLI for arm64. Force it when needed:

```sh
./scripts/ci/validate.sh --full
```

Hosted CI uses the same classifier for the complete PR or push range. Docs-only
changes keep the required status checks green through documentation validation;
macOS builds, sanitizers, packaging, and push-triggered CodeQL are skipped.
Manual workflow runs and scheduled CodeQL always run in full. See
[ADR 0018](adr/0018-documentation-only-validation.md) for the release boundary.

Before handing off a branch with changes outside that allowlist, run the
complete local equivalent of the hosted CI jobs. It checks the toolchain, uses rootless Podman for pinned workflow and
shell linting, runs normal and sanitizer tests, builds arm64, assembles the
sandboxed app, and mounts both release packages:

```sh
./scripts/ci/local-gate.sh
```

Follow the [container setup guide](../containers/README.md) to install the
user-level Podman watchdog before the first local gate. Hardware capture
changes must also complete the manual capture matrix in the
[testing guide](testing.md). Never put recordings, transcripts, credentials,
signing material, or model files in fixtures or build artifacts.

To assemble, sign, install, and launch a local app for manual inspection:

```sh
./script/build_and_run.sh --verify
```

This command stops a running Record instance and replaces the development app
in the user's Applications folder. Use it when ready to test the local build.
A successful launch does not establish capture or hardware acceptance.

Release preparation and the verified CI-app handoff are documented in the
[release runbook](runbooks/release.md) and
[ADR 0012](adr/0012-verified-ci-app-reuse.md).

## Interface strings

Edit `Resources/Localizable.xcstrings` and `Resources/InfoPlist.xcstrings` for
English and neutral Latin American Spanish. Keep UI language separate from
recognition language and serialized session data. Regenerate the committed
SwiftPM and app resources with `python3 scripts/localization/compile.py`.
The source gate runs the same command with `--check` to verify translations,
format arguments, literal lookups, and generated files. Check both languages in
the signed app at its minimum window width; string coverage alone does not
establish layout or VoiceOver acceptance.

## Local transcription setup

Use the [Parakeet setup guide](models/parakeet.md) for the pinned developer
installer as well as in-app setup. If MacWhisper and its bundled `mw` CLI are
installed, a development checkout can provision Record's bridge explicitly:

```sh
./scripts/setup/install-macwhisper-cli.sh
```

See the [user guide](user-guide.md#macwhisper) for engine selection and
availability requirements.

## Artwork

Regenerate `Record.icns` from the canonical, reviewable SVG only when the
artwork changes:

```sh
./scripts/release/generate-icon.sh
```

## Pull requests

- Keep each PR focused and explain the failure mode or user outcome.
- Link migrated Quill/NewKap context where applicable.
- Include automated tests and identify any remaining manual verification.
- Treat compiler warnings, race reports, dropped frames, A/V drift, and failed
  state restoration as release-blocking until triaged.
- Follow the [documentation guidance](README.md#maintain-these-docs) when
  updating guides.
