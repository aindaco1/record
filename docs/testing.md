# Testing strategy

Record separates deterministic logic from hardware/TCC behavior. Documentation
changes run a small offline gate; changes to code or build inputs run the full
suite below.

## Local development workflow

`node scripts/test.mjs` runs full deterministic validation, native transcript
cleanup and Jev review by default. The [Jev guide](testing/jev.md) covers the
pinned shared evaluator, synthetic-only boundary, setup, explicit offline mode,
request previews, controls and evidence. Hosted CI and release gates run the
deterministic subset. A semantic pass cannot replace the hardware matrix below.

## Documentation validation

Run `./scripts/ci/validate.sh`. For an eligible documentation-only range it
checks Markdown fences, local link targets and heading anchors, and whitespace.
The [contributor guide](CONTRIBUTING.md#build-and-validate) defines the scope and
how to force full validation. Hosted CI also runs deterministic fixtures for
change classification, broken links, and required-check aggregation.

Tests cover mixed and multi-commit ranges, staged/unstaged/untracked files,
renames, executable modes, symlinks, missing history, manual/scheduled events,
and a docs-only invocation that never enters the build gate. Release fixtures
reject skipped or missing build/security jobs even when a workflow is green.

## Automated for changes to code or build inputs

- typed configuration defaults and validation
- capture configuration limits and lifecycle command/effect transitions
- ScreenCaptureKit plan translation, source resolution, failure mapping,
  timestamp monotonicity, bounded queue depth, and idempotent stream cleanup
- native screenshot sizing, picker-mode restriction, pointer-display choice,
  shortcut validation/persistence/Carbon translation, collision-safe naming,
  PNG/JPEG encoding, JPEG white flattening, and atomic still-image publication
- fixed-capacity media and audio-writer ingress eviction, one-shot health
  events, off-callback conversion/writes, exact silence padding, failure
  cleanup, deterministic draining, and shared-timeline mapping under delay,
  gaps, and clock regression
- hardware-required HEVC/AAC writer settings, collision-safe independent video
  and audio paths, and empty-segment finalization without publishing invalid media
- display-profile and picker-derived 4K/even-dimension bounds, off-main picker
  callback marshalling, screen preferences, all six frame-rate/pointer
  combinations, region coordinate conversion and live pixel sizes,
  video-session orchestration,
  bounded fresh-stream startup retries, classified failure manifests,
  idempotent stops, atomic whole-session exports, and contained source cleanup
- model identifier validation, local-only failure behavior, pinned SHA-256
  verification, symbolic-link rejection, and atomic model replacement
- command-scoped permission ordering, exact TCC service selection, and
  one-shot recording-intent recovery across a privacy restart, including
  one-time transfer of the successful audio-only permission tap into capture
- screenshot-only Screen Recording permission and one-shot screenshot-intent
  recovery across a privacy restart, without microphone or system-audio access
- session state transitions and atomic manifest round trips
- immutable pause/resume segment naming, manifest events, idempotent rotation,
  stop/rotation serialization, passthrough codec preservation, private CAF
  packet remuxing, atomic 24-bit PCM WAV finalization, and paused-time exclusion
- interrupted-session recovery, playable-partial promotion, byte-preserving
  corrupt quarantine, content-free recovery summaries, live-process protection,
  at-most-once completion-hook claims, and path traversal rejection
- microphone route-recovery state transitions plus conservative transcript echo
  suppression that retains backchannels, unrelated overlap, and a raw sidecar
- bounded readability-candidate planning, conservative Foundation Models advice
  validation, whole-token application, explicit cross-speaker overlap, source
  hashing, raw preservation policy, and fallback outcomes
- manifest-derived recent-recording discovery plus symlink and nesting rejection
- one canonical capture/finalized media layout, real-file metadata policy, and
  capture-kind mapping shared across recording, recovery, inspection,
  transcription, export, and local handoff
- complete recording-menu presentation values for idle, permission, prepare,
  record, pause/resume, stop, and save phases, including locked conflicting
  configuration commands
- failed-transcription retry menu state and no-op behavior without a failed job
- deterministic folder collision handling
- plugin activation rollback, reverse restoration, and idempotence
- native login-item state mapping and fail-closed approval handling
- stable Developer ID bundle/team/designated-requirement checks for TCC grants
- deterministic launch-update policy, manual update menu wiring, plus package
  checks for the Sparkle framework, automatic-check and no-auto-install flags,
  disabled system profiling, feed configuration, signature requirements, XPC
  Mach services, and main-app network-entitlement denial
- exact DMG layout enforcement for one real `Record.app` plus an Applications
  shortcut to `/Applications`, including rejection of missing, redirected,
  extra, directory, and symlinked entries
- main-app local-only guards, model-helper boundary/entitlement checks, and
  FluidAudio network denial
- debug tests plus an arm64 release build and architecture check
- the complete suite under ThreadSanitizer and AddressSanitizer
- exact-commit CI app handoff checks covering successful CI and CodeQL evidence,
  GitHub-hosted provenance policy, source/build-script hashes, unsigned bundle
  verification, bounded archive extraction, and escaping-link rejection
- Swift formatting for new modular code
- required Xcode 27.0 (`27A266a`) / Swift 6.4 builds and packaging on the
  owner-approved preview runner, with exact compiler identity in CI provenance

Future pure tests will cover edit-operation serialization and out-of-process
plugin capability denial.

## CodeQL coverage

The **Analyze Swift** job checks CodeQL's `ExtractedFiles` diagnostic against
every tracked Swift path under `Sources/`. A successful build can still leave
an entire module out of the database if the extractor crashes. Missing paths
fail the job even when CodeQL reports no alerts. The expected list comes from
Git so new production files are covered automatically. Test files and generated
sources are outside this path check.

The same job requires zero unresolved syntax tree nodes and zero compiler
errors across the entire database, including dependencies. It reads CodeQL's
existing diagnostics. If all files are present but type resolution fails,
check the [analysis compiler and SDK](adr/0020-xcode-27-release-toolchain.md)
before changing Swift source.

## Help and diagnostics acceptance

Automated cases cover the shared Swift/relay contract, rejected private/unknown
fields, bounded incident reads, wrong-app crash rejection, preserved incident
versions, exact preview bytes, retry IDs across relaunch, explicit-send-only
behavior, update busy-state cleanup, relay grouping and helper source/entitlements.
The package gate runs `scripts/qa/report-sender-smoke.sh` against the signed helper
in a disposable sandboxed host, proving invalid input is rejected over real XPC
without sending a report. The disposable host and copied helper use isolated
bundle identities and retain the helper's entitlements. For an explicitly
approved live canary, add `--send-synthetic UUID`; this mode constructs only a
fixed synthetic crash and never reads preferences, media or crash files. Reuse
its UUID for a retry, respect the shared relay limiter, and close test issues.

Before releasing changes to diagnostics, exercise the signed app with synthetic data:

1. Open **Help & diagnostics…** from the menu and General settings; confirm one
   reusable window, readable preview and status, and all buttons fit.
2. Refresh, save and import a synthetic Record incident. Confirm no upload,
   private fixture strings excluded, and wrong-app/oversized files leave the
   prior preview intact. Cancel both file panels.
3. Submit a synthetic reviewed report through the packaged XPC helper. Confirm
   the exact preview reaches Record issues, same-ID retry does not increment,
   a new ID aggregates and a closed matching issue reopens. Close test issues.
4. Exercise failed/unconfirmed delivery and relaunch retry. Verify Refresh and
   Import are disabled while sending, and updates work again after either outcome.
5. Recheck signed main-app and helper entitlements, package versions and the
   prior-release Sparkle update. Record actual results separately; passing unit
   tests is not live delivery, notarization or capture acceptance.

## Manual smoke test available now

The current integrated build supports full-display, application/window, and
area screenshots; main-display, application, window, and region video; screen
pause/resume; audio-only recording; dictation; audio-file import; and the
capture-privacy, recording-name, and Gifski handoff features. The workflow and
automation matrices below cover the additional controls. Camera overlays, editing, and an external plugin
host are not yet integrated, so those rows in the hardware matrix remain
future acceptance criteria.

Use synthetic or non-sensitive content for development recordings:

1. Run `./script/build_and_run.sh --verify`, or use the Codex `Run` action.
   This builds arm64, assembles the real app bundle, signs it with the first
   available Developer ID or Apple Development identity plus the reviewed
   sandbox entitlements, verifies those embedded entitlements, and leaves
   `~/Applications/Record.app` running. Set `RECORD_CODESIGN_IDENTITY` to
   override the selection. With no Apple identity it falls back to ad hoc
   signing and warns that TCC grants will not survive a rebuild. The Record
   camera should appear in the menu bar. On first launch, allow notifications;
   Record requests access before the first completion event so recording and
   transcript banners cannot be lost to a late authorization prompt.
2. Select **Microphone + System Audio** and choose **Start screen recording**.
   Record should request microphone access
   first when needed, followed by **Screen & System Audio Recording**. It must
   not request **System Audio Recording Only** or open System Settings itself.
   While permission or source selection is in progress, recording mode, source,
   and the **Settings → General** destination and capture-privacy controls must
   remain disabled.
   If you choose Open System Settings and enable Record, Privacy & Security
   should terminate the old process; Record should reopen and resume the Start
   command once. On first use, also approve Desktop in the export-folder picker.
3. Move a test window, speak into the selected microphone, and play a known
   local audio clip for at least 15 seconds. Confirm the camera stays steady
   while a large red dot blinks at its lower right (or remains steady red when
   Reduce Motion is enabled), the menu shows an
   increasing elapsed time, and the command becomes **Stop recording**.
4. Choose **Pause screen recording**, wait several seconds, then resume. Repeat
   twice. The red dot must disappear while paused, the captured-time counter must
   not advance, and the menu must disable conflicting actions during each
   rotation. Stop once while paused in a second disposable recording.
   Check the same indicator during audio-only recording. Inspect the camera
   and dot at actual menu-bar size in light and dark appearances, with the
   menu open, and during screenshot feedback. The overlay must not intercept
   menu clicks or restart its blink on every elapsed-time update.
5. Stop recording and wait for **saving recording…** to return to idle. Confirm
   recording mode, source, destination, and capture-privacy configuration stay
   disabled until idle returns. Then confirm
   a template-named session directory appears on Desktop containing
   `session.json`, video-only `recording.mov`, and independently playable
   24-bit PCM `mic.wav` and `system.wav`. Open the MOV in QuickTime and confirm
   the main display has the expected aspect ratio; the mic file should contain your
   voice and the system file the played clip. Confirm the finalized private
   working directory is removed and **Open Recovery Folder** is absent. Leave a
   disposable failed or interrupted private session and confirm that action
   appears, opens the private recovery root, and disappears after cleanup.
6. Revoke **System Audio Recording Only**, then choose **Start audio-only
   recording**. Record should request microphone access when needed, followed
   by System Audio Recording Only. It must not request screen capture. After a
   changed toggle, confirm Record replaces its process and begins the requested
   audio-only recording without creating a failed session first.
7. Inspect the audio-only session with
   `./scripts/qa/inspect-audio-session.sh "/path/to/session"`. It requires a
   finalized supported-schema manifest, both named tracks, valid nonempty 24-bit
   PCM WAV files, readable durations, and nonnegative synchronization offsets.
   This inspector requires both sources; inspect single-source sessions with
   Sessions and a local media player instead.
8. Listen to `mic.wav` and `system.wav`. The microphone track should contain
   your voice; the system track should contain the played clip. Note silence,
   channel leakage, distortion, timing drift, or the wrong input device.
   Repeat once without headphones while the test clip plays through speakers.
   The raw mic may contain residual bleed, but the readable transcript should
   not duplicate aligned system dialogue; if suppression occurs,
   `transcript.raw.json` must retain the unsuppressed segments.
9. Confirm the complete audio-only session appears in the approved Desktop
   folder, its private working directory is removed, and **Audio recording
   ready** opens the exported folder in Finder. When transcription completes,
   confirm **Transcript ready** opens that same folder. Quit and reopen Record,
   then choose **Open last recording** and confirm Finder reveals that session.
10. Quit Record from its menu. Rerun with `--logs` for unified process logs or
   `--debug` for LLDB when investigating a failure.

Open **Settings…** and switch through General, Recording, Sessions, Transcription,
Screenshots, and Shortcuts in the sidebar. Confirm that Recording Setup
and Recent Sessions menu commands select pages in this same window.
Confirm every label and control fits at the minimum window size, including
**Window or Application**, and that there is exactly one **Save to** control.
The menu must retain **Screen source** but omit the former Plugins, Transcript
model, Select export folder, Open at Login, and Screenshot Settings entries.
**Settings…** must sit in its own divided area immediately above
**Check for Updates…**.

Repeat the screen flow with each **Screen source** mode. For the system picker,
select one display, one application, and one independent window; close the
source during one disposable recording and confirm Record stops and preserves
the session. For **Custom Region…**, select a display, drag a region that does
not include private content, and confirm the MOV dimensions and framing match
the live pixel readout and selection. Relaunch and confirm Record remembers
the source mode but asks for the source again. It must retain no window title,
app name, display identifier, or region.

On a fresh profile, verify **30 fps** and **Visible** without click highlights.
Use a moving test pattern at both frame rates with all three pointer choices.
Check frame timing, cursor visibility, click placement on each display, privacy
exclusions, separate audio tracks and pause/resume. Check persistence after
relaunch and start from the menu, a shortcut and authorized automation.
Verify keyboard and VoiceOver access in English and Spanish.

Try **Custom Region…** and **Capture Area…** on 1× and 2× displays. Drag in
both directions and up to the edges. Compare the readout to the saved MOV and
PNG or JPEG, including odd sizes and areas larger than 4K. The overlay must
be absent from each result. Turn off **Show area dimensions while dragging**
in **General**, relaunch, and verify that both flows hide the size while
preserving framing and Escape cancellation. Turn it back on and repeat.

Check all six pages at the minimum window size: labels and help text must wrap,
controls must remain reachable, and keyboard focus must stay on the visible page.
Use Up/Down in the sidebar and Command-A/Command-V in the session filter and name
field. Enter an invalid template, confirm the inline explanation, then restore a
valid template. The last valid value must survive closing and reopening Settings.
Confirm unavailable model/cleanup options have visible explanations. Starting,
running, and saving capture must disable input/source changes and show why.

Open **Settings → General**, enable **Open Record at Login**, and confirm Record
appears in System Settings → General → Login Items, then disable it again. If
macOS reports that approval is required, the control should show a mixed state
and open the Login Items pane without re-registering repeatedly. A first
`.notFound` state must still leave the control enabled so registration can
proceed.

Open **Settings → General**, enable **Rename finished recordings**, edit the
template, test date/time and bundled-word tokens, then use a synthetic clipboard
value with `{clipboard}`. Confirm unsafe path punctuation is removed, a duplicate
name receives a numeric suffix, and disabling the option restores the plain
legacy name. Never use sensitive clipboard content in a development test.

With Gifski installed, record and stop a short synthetic video, then choose
**Open Last Video in Gifski**. Confirm Gifski receives the existing
MOV and Record neither downloads a helper nor creates another media copy.
Quit and relaunch Record, then repeat the handoff without making another screen
recording. It must remain available even if an audio-only session finished in
between, and it must ignore missing, empty, or symlinked MOV files.

Also exercise these negative paths before a release candidate:

- deny microphone permission and verify recording fails without leaving a
  live half-session;
- revoke System Audio Recording access in System Settings and verify the error
  identifies the relevant permission;
- switch the default microphone during a recording; the menu should briefly
  report reconnection, and the finalized `mic.wav` duration should include the
  silent route gap;
- record silence and an unplugged/reconnected external microphone; route
  retries must remain bounded and stopping must not leave an input tap alive;
- interrupt a recording with sleep/wake, then with Quit Record, and inspect the
  resulting session each time;
- force termination once while paused, once while resuming, and once while a
  segment is finalizing; relaunch must retain every completed immutable segment
  and a second recovery scan must be a no-op;
- in a disposable temp session, force termination while each independent media
  writer has a hidden `.partial` file. Relaunch: playable containers should be
  promoted, invalid containers should appear intact under
  `Recovery/Corrupt Media`, and a second relaunch should make no further moves;
- record for 30 minutes while watching memory, file growth, and menu timing.

Never paste a recording, transcript, model, or private path into a public issue.
Report the app commit, macOS version, Mac model, permission state, duration,
track formats from the inspector, and a description using synthetic content.

For macOS 27 acceptance, also follow
`docs/testing/macos-27-readiness.md`. CI on the `xcode-27` preview image now runs
on macOS 27 and checks the new SDK and compiler, but cannot replace TCC,
ScreenCaptureKit, audio-route, login-item, notification, update, or inactive-app
Parakeet tests on a real macOS 27 installation.

## Transcription engine checks

Install the default development model once, then use the signed sandboxed app
for the real test:

```sh
./scripts/setup/install-parakeet-model.sh
./script/build_and_run.sh --verify
```

Stop a short audio-only recording and confirm `transcript.json` and
`transcript.md` appear and `transcription.state.json` reaches `complete`.
Partial transcripts must be labeled incomplete; file existence alone does not
establish successful transcription. For the optional MacWhisper
path, first run `./scripts/setup/install-macwhisper-cli.sh`, then choose
**Settings → Transcription**, choose **MacWhisper (Small)** from **Engine**, and repeat the
audio-only check. Switch back with **Parakeet (Default)**. A failed track must
be reported in `transcribe.log` without deleting either WAV file, and a job
where every available track fails must not create a successful transcript.
After a failure, choose **Retry Failed Transcription** in the Record menu
and confirm the action disappears while the job runs and a successful retry
creates the canonical transcript without changing either source file.
Screen and audio-only sessions use the same independent WAV inputs for local
transcription; selecting an engine affects whichever finalized session is
queued next.

For the first-run path, temporarily move the sandbox's Parakeet v3 cache aside,
launch the signed app, and confirm the setup prompt appears without blocking
recording. Choose **Download and Install**, confirm Settings reports the active
download, and verify the model installs and pending transcription resumes.
Interrupt the network once and confirm bounded retry/resume either completes or
returns an actionable retry/manual-import error without leaving a partial model.
Inspect the signed bundle to confirm the main app has no network entitlement and
`RecordModelDownloader.xpc` has exactly sandbox plus outbound-network access.
Repeat with a manually downloaded pack; modify one byte in a disposable copy
and confirm Record rejects it without changing an existing installed model. The
MacWhisper menu choice must be absent when MacWhisper or its bundled `mw` is
missing. Selecting the engine must provision and validate Record's bundled
user-script bridge without probing MacWhisper when another engine is selected.

On an eligible macOS 26+ test Mac, enable Apple Intelligence and choose
**Settings → Transcription → Improve Transcript Readability**. Record synthetic speech
with filled pauses, an immediate repeated word, and a short interval where the
microphone and system speakers overlap. Confirm the final JSON and Markdown
retain speaker labels and timestamps, label overlapping segments, and contain
no unconstrained rewrites. Confirm `transcript.raw.json` preserves original
recognition, `transcript.cleaned.json` preserves the result before vocabulary,
and reapplying vocabulary leaves both unchanged. In all
enabled cases, inspect `transcript.refinement.json` for policy
`candidate-removal-and-overlap-v2` within the unchanged v1 report schema, source
hash, capability outcome, and content-free decisions; it must not duplicate
transcript text. Disable Apple Intelligence or test an unsupported language and
confirm the setting becomes unavailable while ordinary transcription continues.
Turn the option off and confirm the next session produces the ordinary
transcript without a refinement report.

For cleanup changes, also run the pinned synthetic regression suite described
in [the Jev guide](testing/jev.md#regression-suite). Include quotation, deliberate
emphasis, grammatical repetition and punctuation boundaries in manual output
review; a passing build does not establish preservation quality.

## Screenshot acceptance

Use synthetic windows and a disposable approved export folder. Do not include
notifications, private Desktop items, credentials, or other personal content.

1. Open **Settings…**, then select **Screenshots**. Confirm PNG is the default,
   JPEG quality is 95%, and shutter sound is on. Select **Shortcuts** and
   confirm the screenshot shortcuts are
   Command-Shift-1 for full display, Command-Shift-2 for window/application,
   and Option-Command-Shift-4 for area on a fresh installation. Edit each
   shortcut, verify a duplicate is rejected, turn one Off with
   Delete, restore defaults, then resolve any macOS shortcut conflict through
   the linked Keyboard Shortcuts pane. Confirm **Window or Application** is not
   clipped and every footer control remains inside the settings window.
   Confirm the new Area binding invokes Record while Apple's Command-Shift-4
   remains available. In an isolated upgrade profile, launch 1.3.2 without
   editing shortcuts, then 1.4.0: Area must remain Command-Shift-4. Repeat with
   custom bindings and Off, and verify the saved values survive unchanged.
   Choose **Restore Screenshot Defaults**, quit, and relaunch: Area must now remain
   Option-Command-Shift-4. Inspect the new camcorder icon in Finder at small
   and large sizes against light and dark backgrounds.
2. Put the pointer on each attached display and invoke full-display capture.
   Confirm only the display under the pointer is captured at native pixel
   dimensions, with no cursor. Confirm the first direct capture requests Screen
   Recording access. Confirm Record's visible windows are included while the
   configured capture-privacy switches hide notifications, the menu bar, and
   Desktop items as applicable.
3. Invoke window/application capture. Choose one independent window, then one
   application with multiple visible windows. Confirm the first image includes
   its standard shadow and the second includes the selected app's visible
   windows without retaining a source choice for the next capture. From a clean
   privacy state, confirm this system-picker path does not request broad Screen
   Recording access. Select Record's Settings window and confirm the
   complete settings UI appears in the image.
4. Invoke area capture on each display. Confirm the reused overlay accepts a
   drag, Escape cancels without an image or notification, and the saved native
   pixel dimensions match the selected logical area times display scale.
   Select an area over Record Settings and confirm the settings remain in
   the result while the dimming overlay, selection border, and instruction text
   do not.
5. For every successful capture, confirm one
   `Screenshot YYYY-MM-DD at HH.mm.ss.png` appears directly in the existing
   approved export folder, a same-second collision receives `-2`, the menu-bar
   camera flash is brief, and the pasteboard contains a lossless PNG that can
   be pasted into Preview. No success notification, session directory,
   manifest, preview, or history should appear.
6. Select JPEG and confirm the disk file is a 95%-quality `.jpg` while the
   clipboard remains lossless PNG. Use a transparent synthetic window and
   confirm the JPEG background is white. Exercise the quality slider.
7. Start a disposable recording, then perform each screenshot type. Confirm
   capture stays available and saves/copies normally, but the shutter is
   silent so it cannot bleed into the mic track. Stop and inspect the recording
   independently.
8. Make the export folder unavailable, then separately force a pasteboard
   rejection in a development build. Confirm save and clipboard are independent:
   the successful result remains available and the partial-failure notification
   contains no captured content or source title. Restore the folder afterward.
9. Quit and relaunch. Confirm format, JPEG quality, sound, shortcuts, and the
   shared export-folder bookmark persist; selected windows/apps/areas and
   screenshot pixels do not.

## Export folder access

In the signed sandboxed app, open **Settings → General**, choose **Change…** next
to **Save to**, and approve Desktop. Capture a screenshot, record a short screen
session and a short audio-only session, quit, and relaunch. The saved path should
still show Desktop; the screenshot and both complete session directories should
export there without another prompt. Each finalized private working copy must be
removed only after its Desktop copy validates. Click completion and transcript
notifications and confirm Finder selects each Desktop session. Move or revoke
the selected folder, relaunch, and confirm Record resets the saved grant without
changing or deleting unexported private session media.

## Update checks

Before release, download the final notarized `Record.dmg` rather than testing a
locally ad hoc-signed image. Run `scripts/release/verify-dmg.sh` with its
absolute path, open the image in Finder, and confirm it contains exactly
**Record** plus the **Applications** shortcut. Drag Record onto the shortcut,
eject the image, launch `/Applications/Record.app`, and confirm Gatekeeper
accepts it. If EasyDMG is already installed and configured as the default DMG
handler, repeat with the same image and confirm it copies only Record into
Applications; EasyDMG is optional and is not part of Record's release toolchain.

Then continue with the signed update checks below.

Update cryptography and packaging are automated by
`scripts/release/generate-appcast.sh` and the release gate. After publishing a
release, install the prior notarized version on a clean test account and launch
it. Verify that the automatic check presents the new version and release notes,
then approve the download, replacement, and relaunch. Relaunch the current
version and confirm the launch check is silent. Use **Check for Updates…** as a
separate manual fallback and confirm it reports no update.

Before updating, grant all three Record privacy services and capture a short
screen and audio-only session. After updating the previous release to the
candidate release, confirm the toggles still identify Record as enabled and
neither recording mode repeats an already-approved prompt. Run
`./scripts/ci/check-tcc-identity.sh /Applications/Record.app` on both builds;
the reported bundle/team pair and designated requirement must match.

Do not test against an unsigned ad hoc archive. The production feed must reject
an archive with a changed byte, a feed with a changed byte after signing, an
unexpected signing key, or a missing Developer ID/notarization chain.

## Current macOS hardware matrix

Hardware tests run only on a dedicated Apple Silicon runner with intentional
TCC grants and synthetic, non-sensitive media.

| Area | Required cases |
|---|---|
| Source selection | each display, one window, one application, custom region, source disappears mid-session |
| Video | 1080p and 4K at 30 and 60 fps, all pointer modes, Retina scaling, HDR-to-SDR policy |
| Audio | mic only, system only, both, device switch, route reconfigure, silence, write failure |
| Screenshots | full display, window, application, area, PNG/JPEG, clipboard, multiple displays and scale factors |
| Lifecycle | pause/resume, sleep/wake, lock/unlock, permission denial/revocation, low disk, forced quit |
| Recovery | termination before first frame, during each segment, during finalization, during plugin activation/restoration |
| Built-in capabilities | notification, menu-bar, and Desktop-item capture privacy; names; Gifski handoff |

Future camera, playback-speed, editor, and external
extension-host rows become release requirements only after those features are
implemented. They are not acceptance claims for the current app.

## Live capture tests

Run these opt-in tests on an idle Apple Silicon Mac connected to power in an
isolated login session. Record any switch to battery power and the affected
minutes. Live delivery can slow even when the writer reports zero drops.
Use a local checkout with submodules, an unlocked desktop,
existing Screen Recording permission for the runner, and at least 15 GB free.
Keep other windows and notifications off the test displays. Ordinary CI and
the local gate never start live capture.

```sh
python3 scripts/qa/live-capture.py mixed
python3 scripts/qa/live-capture.py smoke
caffeinate -di python3 scripts/qa/live-capture.py minute
caffeinate -di python3 scripts/qa/live-capture.py minute --controlled
caffeinate -di python3 scripts/qa/live-capture.py 4k60
caffeinate -di python3 scripts/qa/live-capture.py 4k30
```

- **mixed** uses the pinned shared macOS display fixture under its desktop
  lock. It temporarily adds a 1280 × 720 secondary display at 1× and then 2×.
  macOS may briefly mirror the screen. The test extends only the fixture and
  its mirrored built-in display for this session and checks restoration after
  each run. An 801 × 405 point crop should yield an 801 × 405 screenshot and
  800 × 404 movie at 1×, and 1602 × 810 for both at 2×.
- **smoke** and **minute** run the 4K60 window path for ten or sixty seconds
  per pointer mode. **4k60** and **4k30** each run two 30-minute captures,
  first with a visible pointer, then with native click highlights enabled.
  ScreenCaptureKit captures only a moving test window behind the desktop.
  A small animated strip at the screen edge keeps the adaptive display active
  during the test. It ignores clicks and stays outside the captured window.
  Keep the display awake throughout. Long runs stop on the first failure.
- Add **--controlled** to any window test to isolate the queue and writer.
  It feeds synthetic 4K pixel buffers in real time using each mode's pixel
  format. It bypasses ScreenCaptureKit and needs no Screen Recording access.
  A passing controlled run cannot replace a live capture.
- The probe uses Record's stream, bounded queue and hardware writer, decodes
  a frame, checks the pattern, movie dimensions and duration, and reports
  processed frames, drops, peak queue depth and peak resident memory. The
  sustained test counts encoded frames by presentation timestamp, ignoring
  empty edit markers. Each minute and the full run must reach 95% of target.
  At 60 fps, hold the release if any live minute has fewer than 3,420 frames
  (57 fps), even if the writer reports zero drops. Require at most 1% queue
  or writer drops, a drained queue within its existing capacity and a duration
  within one second of target. Review the reported memory trend separately.
  A short run cannot satisfy the sustained gate.

The probe requests neither microphone nor system audio. Temporary media stays
local and is removed on exit. These checks leave physical display changes,
visible ring placement, permission flows and the separate hour-long audio
drift check to the signed-app matrix above. Keep those results distinct in
[issue #6](https://github.com/aindaco1/record/issues/6).

## Performance gates

Use signposts and Instruments rather than wall-clock guesses. On the reference
Mac, release candidates must demonstrate:

- no sustained dropped frames in 30-minute 4K30 and 4K60 captures, each with
  click highlights off and on
- less than 50 ms A/V drift over one hour
- bounded memory across a one-hour recording
- no unbounded capture queue growth
- bounded-memory WAV finalization whose measured throughput remains faster than
  real time for representative short and long recordings

Performance captures contain only generated test patterns and synthetic audio.
They are never uploaded automatically.

## Record 1.5 workflow acceptance

In addition to the existing capture matrix, exercise these rows on the final
signed candidate. Evidence belongs in [1.5.0 candidate testing](testing/1.5.0-candidate.md).

| Surface | Acceptance |
|---|---|
| Audio sources | Built-in microphone only, system only, and both in audio and screen modes; only enabled files and permissions; separate activity |
| Input test | Explicit start/stop and ten-second expiry; no files; closing Settings or starting capture stops the test |
| Voice processing and Zoom | Follow the [compatibility comparison](#voice-processing-and-zoom-compatibility); manual off, Zoom already open or launched mid-capture, persistence, raw routing, and remote call quality |
| Microphone gain control | Follow the [AGC comparison](#microphone-gain-control); default off, opt-in persists, voice processing retained, remote call quality checked separately |
| Selected microphone | Explicit built-in routing; disconnect a selected USB/Bluetooth microphone, confirm safe stop and preserved media, then select another input |
| Sessions | Current destination plus private recovery only; title/date filter; raw/clean copy; source playback; folder-change refresh; no symlink traversal |
| Transcription | One track fails, partial label appears, retry preserves the successful track; defer/relaunch/retry preserves media and successful work |
| Shortcuts | Configure, use from another app, hold without repeated toggles, set Off, reject conflicts, preserve old screenshot assignments |
| Checklist | New setup, close/reopen, revisit after permission changes, correct required permissions for chosen sources, model remains optional |
| Model setup | Real byte progress; cancel during transfer; retry; verification/extraction/install stages; invalid download rejected; prior model survives cancellation; pending transcription resumes from save folder and recovery, while deferred work stays deferred |
| Panel | Automatic show and disabled setting; elapsed/pause/stop/saving match menu; keyboard/VoiceOver usable; reduced motion; excluded from recorded frames |
| Vocabulary | Add Dust Wave; verify case/space/hyphen variants and explicit aliases across sessions; save/relaunch; original and pre-vocabulary views; remove/reapply restores wording; reject ambiguous aliases |
| Imported audio | Select several supported files; one corrupt file does not stop others; original bytes unchanged; source label and duration correct; retry/defer; cancelled/failed imports stay out of Sessions |
| Transcription CLI | Multiple paths and explicit output; saved-folder default; sandbox denial guidance; native --authorize grants; nonzero status on any failure; no model auto-download |
| Languages | Follow macOS and English/Spanish overrides on relaunch; all sidebar/menu/setup/error surfaces; Parakeet automatic; MacWhisper selection retained; no mixed-language checkpoint settings |
| Accessibility | Keyboard-only navigation and vocabulary editing; VoiceOver labels, focus, start/pause/resume/stop/transcription announcements; no timer/meter spam; Spanish at minimum window size |


## Dictation and recording automation (1.5.0)

| Check | Required evidence |
|---|---|
| Dictation capture | Start from menu, Recording page and toggle shortcut; only selected microphone is captured; regular audio preferences unchanged; panel Stop finalizes preserved audio |
| Dictation preview | Real local recognition reaches preview; vocabulary applies; Copy is explicit; clipboard unchanged until Copy; empty speech and failure have useful messages; Sessions retains source and transcript variants |
| Dictation queue | Automatic recording transcription off still permits dictation; recovery and retry preserve purpose; Transcribe later frees preview; another active recording rejects a dictation start |
| Recording CLI | Signed installed binary reaches same running app; status and repeated stop are harmless; start/stop and screen pause/resume work; repeated starts create one session; conflicting mode fails; permission/picker setup returns a useful error |
| Command lifecycle | Stop during preparation prevents a late capture; closed app and stale instance reject commands; timeout directs caller to check status; capture/export completion remains separate from transcription |
| Apple Shortcuts | All five Record actions discoverable in Shortcuts; Start exposes three modes; execute Status, Start, Stop, Pause and Resume against signed app; opening a closed app initializes the handler; results contain only localized state |
| Localization and access | Dictation controls and preview fit English/Spanish at minimum window size; focus, keyboard Copy and VoiceOver labels work; shortcut assignments start Off and existing mappings survive |

Record native outcomes and hardware limits in [candidate testing](testing/1.5.0-candidate.md).

## Microphone gain control

These checks qualify the independent AGC setting; a passing local microphone file
does not establish the quality heard by a remote meeting participant.

1. With no saved AGC preference or advanced override, open Settings → Recording.
   **Automatically adjust microphone volume** must be off. Enable it, reopen
   Settings and relaunch Record, then confirm it remains on. Turn it off again.
2. Choose System Default and audio-only capture with both sources. Confirm the
   checkbox locks while starting, recording and saving. Verify the selected AGC
   state is applied alongside enabled voice processing with Zoom closed, including after a
   default-route recovery. Repeat for dictation; verify explicit-microphone raw
   capture and screen recording retain their existing capture paths.
3. In a short Zoom comparison with built-in microphone and speakers, keep Zoom
   settings, macOS microphone mode, speaker volume and speaking distance fixed.
   Disable **Turn off while Zoom is open** explicitly for this AGC-only test;
   restore it afterward.
   Compare Record stopped, recording with AGC off, and stopped again. Repeat with
   Record AGC on. Evaluate remote-received speech level, clarity and echo as well
   as both saved tracks. Compare startup and settled capture separately.

Keep private recordings and raw diagnostics local. Record the tested build and
actual outcomes separately from deterministic test results. Live Zoom acceptance
for the new default is pending until this comparison is performed.

## Voice processing and Zoom compatibility

1. With no preference overrides, confirm **Use Apple voice processing** and
   **Turn off while Zoom is open** are on, and automatic gain is off. Toggle each,
   reopen Settings and relaunch Record to verify persistence. During starting,
   recording and saving all three controls must lock. Explicit microphone
   selection disables them without erasing preferences.
2. With Zoom closed and System Default selected, verify the processing switch
   selects processed or raw capture. Repeat for dictation and route recovery.
3. Open the native Zoom app before starting Record, including background/idle Zoom.
   With automatic compatibility on, confirm no Record voice processor starts.
   In a short call with built-in microphone and speakers, compare remote-received
   level and clarity with Record stopped, recording, and stopped again. Check
   both local source files and speaker bleed separately.
4. Start processed capture with Zoom closed, then launch Zoom. Confirm one switch
   to raw capture, preserved source files, bounded recovery and a padded gap.
   Quit and reopen Zoom during that capture: processing must stay off. After
   stopping Record and quitting Zoom, the next capture must enable processing.
   Repeat with a microphone route change while bypassed and with dictation.
5. Disable automatic compatibility and confirm opening Zoom does not change
   processing. Set manual processing off and confirm Zoom quitting cannot enable
   it. Screen recording and explicit-input capture retain their existing paths.
6. Confirm unrelated app launches do not switch capture. Browser Zoom is outside
   automatic detection. Inspect English/Spanish layouts and VoiceOver labels.

These are manual acceptance rows, not claims of completed hardware validation.
Capture diagnostics and private comparison audio stay local. No synthetic test
can establish what a remote Zoom participant hears.
