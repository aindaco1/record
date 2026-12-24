# What Record can borrow from NewKap

December 24, 2026 · Original proposal

[Record 1.6.0](../releases/1.6.0.md) implements the first two items below.
See the [live capture checks](../testing.md#live-capture-tests) for validation.
The Gifski follow-up remains a proposal.

**Start with two controls in Settings → Recording.** For a tutorial, show
clicks at 30 fps. For a motion demo, request 60 fps. For a clean screen,
hide the pointer. Record’s capture engine already supports those choices.

| Order | Outcome | Relative effort | Decision |
| --- | --- | --- | --- |
| 1 | Choose frame rate and pointer appearance | Small implementation, substantial hardware checks | Do first. Stop here for the smallest useful release. |
| 2 | See the output dimensions while selecting an area | Medium, shared by video and screenshots | Next if users need predictable framing. |
| 3 | Open an older session’s movie in Gifski | Small, independent | Add if selecting a past take is a recurring task. |

## What changed upstream

Compared Record [`68948f0`](https://github.com/aindaco1/record/tree/68948f01d82b01da7df3da6844528d976b801795)
with [NewKap v4.0.14](https://github.com/MuntasirMalek/NewKap/releases/tag/v4.0.14).
The tag and upstream `main` both resolved to `5b5222e` at review time. This
is a source and documentation review. Neither application was run or benchmarked.

Record has already adopted several NewKap behaviors. The
[upstream comparison](https://github.com/MuntasirMalek/NewKap/compare/33571acc90a1982acc125a669769adcbef8aa0de...5b5222e7d59528a9a26c5316ce21a7efff8cfa32)
starts at the historical revision in [Record’s notices](../../THIRD_PARTY_NOTICES.md).
The two subsequent commits cover native encoder and packaging work, Dock
integration, reliability fixes and the version bump. The useful capture controls
predate this release. They stand out because Record already has the underlying
parts and [frame-rate selection was planned](roadmap.md). [Issue #4](https://github.com/aindaco1/record/issues/4#issuecomment-5215998642)
documents the bounded video pipeline. Its completion leaves the controls and
long-run hardware checks as distinct work.

## 1. Expose the existing screen controls

NewKap connects [its preferences](https://github.com/MuntasirMalek/NewKap/blob/v4.0.14/renderer/components/preferences/categories/general.js#L71-L106)
to [one capture request](https://github.com/MuntasirMalek/NewKap/blob/v4.0.14/main/aperture.ts#L86-L106).
Record can simplify the interaction to two pop-ups beside **Screen source**.

| Control | Choices | Existing mapping |
| --- | --- | --- |
| Maximum frame rate | **30 fps** (default), 60 fps | `CaptureFrameRate` sets the stream interval and encoder’s expected rate. |
| Pointer | Hidden, **Visible** (default), Visible with click highlights | `showCursor` and `highlightClicks` become false/false, true/false or true/true. |

The single pointer choice rules out highlights with a hidden cursor. Explain
that 60 fps can increase load and file size. It sets a
[maximum update rate](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/minimumframeinterval),
so a still desktop may produce fewer frames.

**Implementation order**

1. Start with a failing settings-to-capture test. Use the existing
   [capture types and validation](../../Sources/RecordCore/CaptureConfiguration.swift).
   Give the three pointer choices one mapping in RecordCore. Save only the two
   choices through the existing [screen preferences](../../Sources/Record/ScreenCaptureSourcePreferences.swift)
   adapter. Missing or invalid settings fall back to 30 fps and a visible cursor.
2. Apply those choices once in
   [`startVideoSessionAfterPermission`](../../Sources/Record/Record.swift)
   where the prepared configuration already receives audio settings. Main
   display, system picker and custom region all converge there. Remove redundant
   defaults in [VideoCaptureProfile](../../Sources/Record/VideoCaptureProfile.swift)
   where the initializer supplies them. Preserve the selected filter, privacy,
   dimensions and audio. Reuse the session snapshot on retries and resume.
3. Add the controls to the existing
   [Recording page](../../Sources/Record/UI/SettingsWindowController+Pages.swift).
   Use the same availability rules as Screen source. Respect saved choices for
   screen starts from the menu, shortcuts and authorized automation. Keep audio,
   dictation and screenshots unchanged. Add English and Spanish labels, keyboard
   navigation and VoiceOver names. Keep the menu and compact panel small.

**Why revisit clicks now?** [Issue #16](https://github.com/aindaco1/record/issues/16#issuecomment-5216000084)
anticipated separate input capture and coordinate mapping. Record’s
[stream plan](../../Sources/RecordCapture/ScreenCaptureStreamPlan.swift)
already uses [ScreenCaptureKit’s native click indicator](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/showmouseclicks).
Use that path exclusively. It draws the effect into the video, so the user
cannot remove it afterward. Keep it opt-in. Collect no click events, locations
or logs. Add no permission prompts or custom compositor.

**Automated acceptance**

Test all six combinations and fallback values. Extend
[profile](../../Tests/RecordTests/VideoCaptureProfileTests.swift),
[stream](../../Tests/RecordCaptureTests/ScreenCaptureStreamPlanTests.swift),
[writer](../../Tests/RecordMediaTests/SegmentWriterPlanTests.swift) and
[session](../../Tests/RecordTests/VideoRecordingSessionTests.swift) tests
where the existing cases leave gaps. Check the selected interval, writer
rate, pixel format and unchanged configuration after pause/resume.

**Before enabling the new choices in a release**

[Issue #6](https://github.com/aindaco1/record/issues/6) records deferred
desktop testing and limited access to physical displays. The policy, UI and
automated tests can proceed independently. Keep hardware acceptance open
until the corresponding checks run.

- On a signed build, record a synthetic moving pattern with every source kind.
  Check actual frame timing, pointer visibility, ring placement on mixed-scale
  displays, privacy exclusions, both independent audio tracks and pause/resume.
  Confirm the default 30 fps path remains unchanged.
- Highlighting selects BGRA instead of the usual 4:2:0. Measure both paths
  against [Record’s performance gates](../testing.md#performance-gates).
  Include 30 minutes at 4K60 with and without highlights, no sustained drops,
  bounded queues and memory, and less than 50 ms of A/V drift over one hour.
  If the combination fails, hold the affected option and ship only verified
  choices. Never silently lower the requested rate or expand queue limits.

## 2. Show output dimensions while dragging

NewKap offers [numeric dimensions and ratio locking](https://github.com/MuntasirMalek/NewKap/blob/v4.0.14/renderer/components/action-bar/controls/advanced.js#L193-L237).
Begin with live output pixels on Record’s existing drag overlay. Keep
mouse-up to accept and Escape to cancel. Avoid another confirmation step.

- Pass the capture purpose to [RegionSelectionController](../../Sources/Record/RegionSelectionController.swift).
  Reuse the same size calculation for the readout and the result. Video uses
  `CaptureOutputSize.boundedForCapture` with even dimensions. Area screenshots
  retain [native pixel sizing](../../Sources/RecordCapture/ScreenCaptureContentResolver.swift).
  A 2560 × 1440 point area at 2× should show 3840 × 2160 for video and
  5120 × 2880 for a screenshot.
- Extend [geometry tests](../../Tests/RecordTests/RegionSelectionGeometryTests.swift)
  for 1×/2×, odd sizes, reverse drags, minimum size and display edges. Verify
  the readout matches saved dimensions on a secondary display and never appears
  in the output. Persist no rectangle, title or display ID.
- Stop at feedback. Add a temporary ratio lock only if repeated framing is
  still awkward. Leave editable dimensions, handles and saved regions parked.

## 3. Open the selected movie in Gifski

Adapt [NewKap’s Open With action](https://github.com/MuntasirMalek/NewKap/blob/v4.0.14/main/plugins/built-in/open-with-plugin.ts)
to one supported destination. Record’s menu already opens the latest video.
Add **Open in Gifski** beside **Play video** in
[Sessions](../../Sources/Record/UI/RecentSessionsViewController.swift).

- Share one action with the latest-video menu. Use the selected
  [candidate’s validated movie](../../Sources/Record/RecentRecordingLocator.swift)
  and [GifskiHandoff](../../Sources/Record/GifskiHandoff.swift). Retain the
  folder lease and revalidate the selected session and movie at action time.
  Offer the new action only for a finalized session with an eligible movie and
  an installed Gifski. Never substitute the newest take if the selection vanished.
- Test two sessions, missing or replaced files, symbolic links, audio-only and
  recovery cases, missing Gifski and launch failure. Manually confirm the older
  selection opens and every original remains unchanged. No bundled converter,
  plugin host, automatic file transfer or new history index.

## Improvements to keep separate

| NewKap idea | Record decision |
| --- | --- |
| [Architecture audit](https://github.com/MuntasirMalek/NewKap/blob/v4.0.14/scripts/after-pack.js#L170-L193) | Useful independent maintenance task. [Record’s bundle check](../../scripts/ci/check-app-bundle.sh) checks the app and two owned XPC binaries. Extend that check to require an arm64 slice in nested third-party Mach-O files. Keep strict arm64-only checks on owned binaries. Test a universal framework and a wrong-architecture fixture. |
| [Retry failed exports](https://github.com/MuntasirMalek/NewKap/blob/v4.0.14/renderer/components/exports/export.tsx#L16-L65) | Consider only after defining recovery semantics. [The exporter](../../Sources/Record/FinishedVideoExporter.swift) copies the manifest and declared media. A later retry could encounter transcripts and checkpoints created since failure. Prove preservation and prevent duplicate transcription or hooks before offering this action. |
| [Startup retries](https://github.com/MuntasirMalek/NewKap/blob/v4.0.14/main/aperture.ts#L146-L184) and quitting during export | Keep [Record’s artifact-aware retry policy](../../Sources/Record/VideoRecordingSession.swift) and existing wait for publication. Exercise permission loss, device removal and quit during saving under [#6](https://github.com/aindaco1/record/issues/6). Avoid forced exits and silent microphone substitution. |
| [Dock commands](https://github.com/MuntasirMalek/NewKap/blob/v4.0.14/main/utils/dock.ts) and [URL-triggered recording](https://github.com/MuntasirMalek/NewKap/blob/v4.0.14/main/utils/deep-linking.ts#L24-L64) | Existing [recording controls](../adr/0028-dictation-and-local-recording-control.md), shortcuts and Finder reopen cover quick access. Skip the extra entry points. |
| [Trim and multiple formats](https://github.com/MuntasirMalek/NewKap/blob/v4.0.14/main/converters/h264.ts) | Keep [the editor and playback speed parked](https://github.com/aindaco1/record/issues/19#issuecomment-5216000234). Record already uses hardware HEVC. A single playable share copy would need explicit audio choices and sync tests because the MOV is silent and the WAVs are separate. Preserve the originals. |
| Plugin marketplace, analytics and uploads | Outside [Record’s local-only boundary](../adr/0002-local-only.md) and [plugin policy](../adr/0003-plugin-isolation.md). Keep integrations explicit and local. |

For each implementation PR, run focused regression tests, then the
[local gate](../CONTRIBUTING.md) which includes `./scripts/ci/validate.sh --full`.
Record signed-app results separately from automated tests. Update
the user guide, testing matrix, roadmap and changelog with the shipped scope.
This review changes no capture behavior or release requirements.
