# ADR 0031 — Siri developer preview

## Status

Development only. The direct status test passed on macOS 27.3. Siri Evaluations
did not call the status action on the same Mac. Distribution remains unverified.

## Decision

Preserve the five existing App Intents and App Shortcuts. Siri can stop using
an app’s shortcut phrases after any custom tool is added. The preview promotes
all five existing actions together and keeps their identifiers, foreground
behavior and parameters. Compile the conformances only with the opt-in flag,
an Apple silicon target and the required SDK. Gate each conformance and the
confirmation prompt at macOS 27.3. Keep the app minimum at macOS 15.

A preview Start also asks for confirmation when invoked via Shortcuts. Capture
the selected mode before asking, check cancellation, then call the existing
recording handler. The handler retains permission, lifecycle and source
selection checks. Return coarse state only. No recording, transcript, file
path or new network access is part of this integration.

Two authenticated preview tools use the current controller. Mark a Keeper
writes only playback seconds during active screen or audio capture. The
exporter validates and copies those markers before cleanup. Check Recording
Inputs reads existing meters without starting capture or changing settings.

## Verification and rollback

Run these with Xcode 27.3 or later from the repository root.

```sh
swift test --disable-automatic-resolution -Xswiftc -DSIRI_PREVIEW --filter 'Recording(Intent|Automation)Tests'
./scripts/release/build-app.sh --siri-preview
./scripts/release/build-app.sh
./scripts/ci/check-app-bundle.sh "$PWD/.build/release-artifacts/Record.app"
```

The first assembly is an unsigned metadata fixture under
`.build/siri-preview`. Compare against the ordinary build with the optional
Platform verifier from a separate checkout containing the new tooling.

```sh
node "$PLATFORM/scripts/check-siri-preview.mjs" .build/release-artifacts/Record.app .build/siri-preview/Record.app StartRecordingIntent StopRecordingIntent PauseRecordingIntent ResumeRecordingIntent RecordingStatusIntent --add MarkKeeperIntent CheckRecordingInputsIntent
```

### Reproduce the discovery test

Use an eligible unlocked Apple silicon test Mac, Xcode 27.3 or later, XcodeGen
and local Apple Development signing. Set `DEVELOPMENT_TEAM` locally and set
`RECORD_PREVIEW_PLATFORM` to a Platform checkout with the Mac development
tools if the pinned copy lacks them. Neither value belongs in source control.
Run one of these commands from the repository root.

```sh
./scripts/test-siri-preview.sh --direct
./scripts/test-siri-preview.sh --siri
```

The first command uses App Intents Testing alone. The second also runs Siri
Evaluations. It gives the system a discovery turn before asking Siri to run
Recording Status. The scored turn must call the expected intent and the
test window must show that exactly one status request reached the bridge.
Inspect the local Xcode report for the actual response and indexing warnings.
UI testing may request local authorization.

RecordPilot uses a separate bundle identifier and the real intent definitions
with an idle fixture. It never starts Record's command server or capture
controller. The test app rejects recording commands and has no network or
device entitlements. The launcher verifies the profile and localized metadata
and removes its temporary copies. This test covers discovery and routing only.

For full-app acceptance use a dedicated test Mac with synthetic data. Confirm
cancellation in every mode before testing real captures. Recheck saved
Shortcuts, denied permissions and older macOS versions. Keep production CI
and its Xcode pin unchanged. Rebuilding without the flag removes the tools
and preview confirmation. No stored state or Platform pin changes.
