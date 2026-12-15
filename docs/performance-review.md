# Resource review: kvn4l-dev + AI Usage

Reviewed base: `284b2a5` (2026-12-15). Target: an 8 GB Apple Silicon Mac.

## Fixes applied

| Code | Finding | Change |
| --- | --- | --- |
| `MusicPlaybackSlider.swift` | Paused playback passed `nil` as the animation interval, allowing display-cadence updates rather than stopping them. | Explicitly pause the timeline; preserve 5 updates/sec during playback. |
| `NotchHomeView.swift` | Lyrics timeline continued ticking 4 times/sec while playback was paused. | Pause that timeline with playback. |
| `ImageService.swift` | Artwork URLCache allowed a 50 MiB RAM tier. | Reduce to 8 MiB; keep the existing 100 MiB disk tier. This lowers the configured budget by 42 MiB, not necessarily actual resident memory by that amount. |
| `ThumbnailService.swift` | Thumbnail cache bounded image count, not decoded image bytes. | Add a 16 MiB cost budget, charging `bytesPerRow × height`; retain the count limit. |
| `LyricsService.swift` | No explicit count/cost limits on accumulated lyrics. | Add 50-entry / 2 MiB approximate payload limits. |

NSCache cost limits are eviction guidance, not strict process-memory ceilings. Frameworks, decoded artwork, rendering surfaces, camera capture, and native extensions consume additional memory.

The personal CI build explicitly disables code-coverage instrumentation for Release. A reproducible Swift 6.2/6.3 optimizer crash in the generic desktop host's isolated destructor is worked around with `@_optimize(none)` on that destructor only. Main-actor cleanup and optimized rendering are preserved; the isolated component passes a standalone optimized compile with the workaround.

## Reviewed behavior and remaining hotspots

- Audio capture already tears down when the waveform preference is disabled or playback stops. Its FFT buffers are reused. With the waveform enabled, capture/FFT can continue while music plays even when its views are not visible; visibility-based capture gating needs separate lifecycle work to preserve collapsed visualizers and multiple displays.
- Camera engine has explicit lifecycle/permission handling. Verify release after leaving the mirror tab with Instruments; static inspection cannot establish actual buffer retention.
- Extension/widget hosts remove native mounts and suspend providers at session boundaries. The platform deliberately never `dlclose`s Swift modules, because Swift metadata can outlive instances. Loading many different extensions can therefore grow resident mappings for the life of the process; disabling one is not equivalent to unloading its code.
- Shelf display names still perform synchronous JSON/plist reads on the main actor. Large text blocks or slow/security-scoped storage can stall opening the shelf; a future cached metadata path should resolve this off the main thread.
- Contacts avatar hits and misses have no explicit count limit. Large, long-running notification workloads should be profiled and bounded next.
- The new tracker keeps log parsing and credentials outside the sandboxed app. Only small summaries enter the UI; no additional permanent helper is needed.

## Runtime validation still required

This environment has Command Line Tools, but no full Xcode installation. The host SwiftPM build hits its existing `#Preview` dependency on missing `PreviewsMacros`; XCTest is also unavailable. The full application has not been built or replaced. Process inspection is restricted here, so no installed-app CPU/RSS figures are claimed.

The standalone tracker **Release build, 10 regression checks, C ABI lifecycle smoke check, demo collector run, and strict package-signature verification passed**. The changed shared playback slider also passed standalone Swift typechecking, and all five changed host source files passed syntax parsing. The live collector produced local history (partial coverage), but quota verification was blocked: Codex could not reach its usage service from this environment, and Claude's credential entry was unavailable without manual Keychain access. No credentials were printed and no Keychain prompt was requested. `/usr/bin/time -l` was also blocked from obtaining its system statistics, so even collector RSS is not claimed.

Use an optimized **Release** app on the actual Mac and measure physical footprint (including the XPC helper), CPU, wakeups, responsiveness, and sustained growth with Instruments/Activity Monitor. Compare the base and changed build using the same enabled features:

1. Closed/idle notch for 10 minutes, then music paused for 10 minutes.
2. Music playing, waveform off/on; open and close the notch repeatedly.
3. Mirror open/closed; check camera buffers are released.
4. Large shelf import and scrolling; notification bursts.
5. Lock/unlock and sleep/wake; single and external displays.
6. Tracker open/closed; collector first scan versus warm incremental refresh; offline/expired credentials.

Suggested acceptance goals, **not measured results**: less than 1% sustained idle CPU, no playback-rate wakeups while paused, stable footprint after repeated UI cycles, and negligible tracker overhead while closed. Set an app-memory budget after measuring the feature mix; a blanket RAM guarantee from source review would be misleading.
