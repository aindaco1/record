# ScreenCaptureKit adapter

`RecordCapture` is the native boundary between pure capture commands in
`RecordCore` and macOS ScreenCaptureKit. It prepares streams but does not own
session manifests, media writing, editing, or UI state.

```mermaid
flowchart LR
    Picker["System content picker"] --> Selection["Memory-only opaque filter"]
    Config["CaptureConfiguration"] --> Plan["ScreenCaptureStreamPlan"]
    Catalog["SCShareableContent"] --> Resolve["Explicit source resolution"]
    Selection --> Stream
    Selection --> Still["One-shot SCScreenshotManager"]
    Resolve --> Still
    Plan --> Stream["SCStream"]
    Resolve --> Stream
    Stream --> Router["Serial screen / system / mic callbacks"]
    Router --> Sink["Nonblocking bounded media sink"]
```

## Decisions

- Application filters include an explicit display identifier because
  ScreenCaptureKit application filters are display-scoped. Record never picks
  a main display as a silent fallback.
- Region rectangles use display-local logical points and must fit entirely
  inside the selected display.
- The default 30 fps mode uses ScreenCaptureKit's minimum frame interval.
  At 60 fps, request native refresh and select real frames by presentation
  time before the bounded queue. A fixed 1/60 second input throttle missed
  updates on variable-refresh displays. The router advances its deadline
  from the previous deadline to absorb jitter and resets after a stall.
  It never fills gaps, retimes frames, or paces audio.
- The WindowServer frame queue is fixed at five frames and validated within
  `3...8`. Downstream media queues must also be bounded; the adapter never
  creates one `Task` per sample.
- SDR capture defaults to 4:2:0 video-range BT.709 for direct hardware-encoder
  handoff. Native click highlighting selects BGRA because ScreenCaptureKit
  applies that effect only to BGRA frames.
- During screen recording, enabled system and microphone sources come from the
  same `SCStream` on macOS 15. The selected microphone is passed through
  `microphoneCaptureDeviceID`; audio-only capture uses separate audio adapters.
  Their original presentation timestamps are retained and checked for
  monotonicity independently. The media writer will choose the shared A/V
  session anchor.
- Recording display and region filters exclude Record itself when
  ScreenCaptureKit can identify it, preventing a hall-of-mirrors capture.
  Screenshot display and region filters use the same resolver with an explicit
  include-own-app policy so Record's settings and other UI can be captured.
  Window and application filters capture only the explicitly selected source.
- Stop is idempotent. A stop requested while `startCapture()` is suspended
  waits for start to finish, stops exactly once, and releases all outputs.
- The macOS native stop-sharing control emits a typed stop request so the
  command layer finalizes normally; it is not misclassified as source failure.
- A scoped `NSWorkspace` observer detects termination of the selected
  application's processes even when `SCStream` continues delivering audio.
  `CaptureSourceLifetime` makes the source-unavailable decision once, and the
  existing failure path stops capture and preserves recoverable media. Process
  identifiers stay in memory; stop, cancellation, and release remove the
  observer. Display and region streams do not depend on application lifetimes.
  See [ADR 0019](../adr/0019-selected-source-lifetime.md).
- Record uses Apple's shared content picker for display, application, and
  independent-window choice. Only the picker mode is persisted; its opaque
  filter, source identifiers, application names, and window titles remain in
  memory for the pending or active recording.
- Custom-region recording uses noncapturing overlays on the connected displays;
  the display where the user drags becomes the source of display-local geometry. Area
  screenshots reuse the overlay, but it orders out before the separate
  one-shot capture. The overlay itself never takes or stores a screenshot.
  Both paths use the display scale to round the selected area up to native
  pixels. The optional readout uses that size for stills and the writer's
  bounded even size for video. One local preference enables both by default.
- Picker-selected displays are resolved again immediately before capture so
  the existing notification, menu-bar, desktop-item, and own-app exclusion
  policy remains the one canonical display-filter implementation.
- A display-bound filter can still include only selected applications or
  windows. `CaptureSelectionScope` checks the public inclusion lists before
  classifying it as a full display. Narrow filters stay intact in both recording
  and screenshot resolution; an ambiguous filter is never widened.
- Still images use `SCScreenshotManager` through the same resolver. Full-display
  and area captures apply the existing notification, menu-bar, and Desktop-item
  privacy policy but include Record's own windows after the noncapturing area
  overlay has ordered out. Explicit application/window capture permits Record
  as a source and includes only the selected content.
- Area overlays use a screen-local origin during AppKit initialization, then
  set their exact global display frame. Passing the global origin twice would
  move an overlay off a secondary display, including left/above arrangements.
- Full-display and area commands request Screen Recording permission because
  they build direct display filters. Window/application capture goes directly
  through Apple's private picker and relies on its selection-scoped grant.
- Screenshot output keeps the source's native pixel dimensions, excludes the
  cursor, and includes standard window shadows. It does not use the recording
  profile's 4K/even-dimension bound or start a sample stream.

The adapter uses Apple's recommended native content and stream APIs:
[ScreenCaptureKit](https://developer.apple.com/documentation/screencapturekit),
[SCStreamConfiguration](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration),
and the macOS capture
[sample](https://developer.apple.com/documentation/screencapturekit/capturing-screen-content-in-macos).

## Callback contract

`ScreenCaptureSampleSink.consume` runs synchronously on one of three dedicated
serial queues. It must retain/enqueue the sample and return immediately. Slow
encoding, disk I/O, UI work, logging, and unbounded allocation are prohibited
on these callbacks.

Only complete/started screen frames with valid, non-regressive presentation
timestamps reach the sink. Invalid timestamp sequences produce one sanitized
failure event rather than repeated logs containing private source details.

## Current limits

- System-picker application/window lifetime monitoring uses public filter
  inspection APIs introduced in macOS 15.2. On 15.0–15.1, those opaque selections
  with an explicit narrow style still rely on `SCStream` source-loss callbacks;
  ambiguous display-bound selections fail closed because their inclusion lists
  cannot be inspected. Main Display and direct region recording remain usable.
  Explicit application/window
  configurations derive process identities from their existing source inventory
  on all supported versions. Closing a window without quitting its owner still
  relies on ScreenCaptureKit; hidden/minimized/off-Space windows are not failures.
- The menu captures the main display directly or uses the system picker for a
  display, one application, one independent window, or a custom display-local
  region. Every mode uses the bounded sample handoff, common A/V anchor,
  hardware-required writer, and atomic session manifest.
- Screenshot commands capture the display containing the pointer, an
  Apple-selected window/application, or a display-local dragged area. Only one
  screenshot selection/capture may be active at once; it may otherwise run
  during an active recording.
- Settings exposes audio-source and microphone selection, input testing, and
  activity indicators. Screen recordings use a maximum of 30 fps by default
  or 60 fps, with the same rate passed to the stream and encoder. The pointer
  defaults to visible. Users can hide it or enable native click highlights
  with the pointer visible. Record collects no click events or coordinates.
- Camera capture/compositing remains a separate follow-up slice.
- Hardware/TCC validation is intentionally not part of ordinary CI. It must
  use synthetic, non-sensitive content on the dedicated matrix in
  [testing guide](../testing.md).
