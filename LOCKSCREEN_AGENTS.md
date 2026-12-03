# Lock-screen Settings context

## Working scope
- Shipped Settings-only polish: larger resizable window, rounded arrangement preview, neutral gradient, aligned dot grid/centerlines, live clock/date/account references, click-to-add picker, grid snapping, and subtle native alignment haptics; inset/exclusion outlines are hidden, not their validation.
- Settings-only public Liquid Glass chrome is implemented for the picker sheet, editor add/Trash targets, and picker +/check controls on macOS 26+. Scope also includes the shipped shared, opt-in SwiftUI appearance renderer and Settings theme samples. Dynamic guides, hysteresis, desktop wallpaper integration, custom numeric glass variants, automatic widget wrapping and secure-host glass changes remain deferred; never use private variant setters or backdrop KVC.
- Before delegating this work, require every subagent to read this file and `/Users/kunalkashyap/.pi/agent/skills/agents/SKILL.md` (lean agent-context skill).
- Preserve unrelated dirty work; do not change secure rendering, shared placement rules, extension ABI, or storage formats for a Settings-only visual task.
- This fork has origin `kunrex/boring.notch` and upstream `TheBoredTeam/boring.notch`; do not infer local branch policy from upstream CONTRIBUTING.

## Read first / navigation
- Resolve component paths below under `boringNotch/components/`; tests live under `boringNotchTests/LockScreenWidgets/`.
- Read `docs/extensions.md` and `docs/extension-api.h` before changing extension contracts; read `docs/widget-settings-input-diagnostics.md` before changing native editor input.
- `Settings/SettingsWindowController.swift` starts at 1120 × 820 content points, capped to the main screen's visible area, with a 760 × 520 minimum (also screen-capped); `Settings/SettingsView.swift` retains private sidebar routing without a fixed width.
- `Settings/Views/LockScreenSettingsView.swift` owns canvas, picker sheet, appearance controls (after arrangement), selection, native move sources, and drop delegates; its passive references approximate provisional regions, not measured OS placement or working authentication.
- The bottom-left 44-point + uses an accent hover highlight and balanced pointing-hand cursor (reset on sheet presentation/disappearance), and opens a two-pane picker with passive native variant previews on transparent card backings and top-right + buttons. Done cancels, successful add dismisses, rejection stays open with a reason. Do not restore the old Registered offerings strip or gallery drag-to-add.
- `SettingsWidgetGlassBackground` stays private inside the Package-excluded Settings view: public `.glassEffect(.clear.tint(...), in:)` under `#available(macOS 26.0, *)`, non-hit-testing/accessibility-hidden backgrounds only. Picker uses a rounded, subtly white-tinted glass backdrop; fallback is ultra-thin material + 4% white. Editor add/Trash retain rounded shapes and hover/red tints with their original translucent color fallback; picker +/check retain circles with regular-material fallback. Only enabled add buttons use interactive glass; Trash animations/Reduce Motion stay separate.
- Picker `.presentationBackground(.clear)` removes the default sheet fill so it cannot mask the custom backdrop; native sheet/window composition still limits visible transparency. Do not apply chrome glass to the full gradient/grid canvas, transparent preview-card backings, provider-native content, theme samples/shared rendering, or secure panels. Theme sample cards use the separate shared appearance helper.
- Picker provider names use `ExtensionManager.installed` manifest names for extensions, a Now Playing built-in label, then validated descriptor titles (never raw IDs); registry has no provider display-name metadata. Selection is keyed by provider ID and retained while that provider still offers widgets.
- Keep grid/reference/border layers non-hit-testing. Dots mark snapped widget centers, not guaranteed valid placements. The gradient is #383F4B → #13141D, not desktop wallpaper.
- Cache account lookup outside timeline ticks: Foundation supplies the full name; local OpenDirectory supplies JPEG/photo paths with a generic avatar fallback. Do not use shell or network account lookups.
- `Settings/LockScreenWidgetSnapping.swift` owns Settings-only alignment; preserve a common snapped-center path for hover and final drop, and bypass trash.
- `LockScreenWidgets/LockScreenWidgetEditor.swift` owns validated transactions; configuration, geometry, display, presentation, registry, and native mount seams sit beside it.
- `Settings/Views/ExtensionsSettingsView.swift` is a separate Store/Installed destination; Installed embeds enabled providers' native settings controllers.
- Do not mistake gallery provider selection for a settings route: no lock-screen-to-extension-settings deep link exists.
- `LiveActivities/Extensions/ExtensionPackage.swift`, `ExtensionRuntime.swift`, and `ExtensionManager.swift` own package validation, ABI bridging, and lifecycle/preferences respectively.
- `boringNotch/boringNotchApp.swift` wires lock/unlock hosting; `LockScreenWidgets/LockScreenWidgetSecurePresentationController.swift` owns standalone secure panels.
- Trust source over stale copy: Settings and extension docs say secure widgets are not presented, but app integration exists; external `lockScreenWidgetVersion` capability advertisement is still absent.

## Host-owned arrangement format
- Use `LockScreenWidgetConfiguration.swift`: version-1 JSON encoded as `Data` in Defaults `lockScreenWidgetConfiguration`, not a standalone file.
- Root fields are `version`, `enabled`, `requestedAppearance:{material,tint:{red,green,blue,alpha}}`, and `placements`.
- Each placement contains `providerID`, `widgetID`, `variantID`, and `center:{x,y}`; identity is `(providerID, widgetID)`, not variant ID.
- **Centers are finite normalized 0...1 coordinates with bottom-left/Y-up origin; canvas coordinates are Y-down and displays can have negative global origins.**
- Missing storage yields defaults; malformed, invalid, wrong-type, or future-version storage throws. **Never overwrite unreadable configuration or delete unavailable placements.**
- Persist user intent only: do not store resolved geometry, catalogue availability, provider generation, effective appearance, or snap state.
- Keep Defaults `showOnLockScreen` independent of widget enablement; arrangement saves must not change the notch preference.
- `LockScreenWidgetAppearance.swift` owns host materials `liquidGlass`, `frostedGlass`, `blur`, `solid`, `clear` and finite sRGB RGBA 0...1; its throwing `swiftUIAppearance()` adapter preserves the existing schema.
- `LockScreenWidgets/WidgetAppearance.swift` is the self-contained source SDK copied into Swift plugins (Foundation/SwiftUI only): public Codable values, `WidgetAppearanceView(material:tint:shape:content:)` and `.widgetAppearance(material:tint:shape:)`. Shape/foreground stay provider-owned; backgrounds are passive/accessibility-hidden. Never auto-wrap native/provider/music mounts. See `docs/extensions.md` for integration and material mapping.
- Preserve requested appearance through fallback; Solid derives 0.95 alpha, Clear omits the background, and macOS 26 glass availability does not prove physical secure rendering.

## Extension formats and settings boundary
- Package layout is `<id>.bnplugin/Contents/{Info.plist,MacOS/<executable>,Resources/manifest.json}`; see `ExtensionPackage.swift` for validation.
- Manifest requires `id`, `name`, `version`, `apiVersion:1`; optional `activation` is `always` or `lockScreen`, and optional `capabilities` is a string array.
- Manifest IDs use lowercase reverse-domain grammar and must match `CFBundleIdentifier`; do not apply that grammar to host/built-in provider IDs.
- Widget publication requires capability `lockScreenWidgets` and both widget exports; shape is `{"lockScreenWidgets":[{"id":"clock","title":"Clock","variants":[{"id":"small","title":"Small","width":220,"height":100}]}]}`.
- `LockScreenWidgetDescriptor.swift` validates snapshots: at most 65,536 UTF-8 bytes, 0–4 widgets, 1–4 variants each, unique widget IDs and per-widget variant IDs.
- Local IDs use `[A-Za-z0-9][A-Za-z0-9._-]*` up to 100 UTF-8 bytes; titles are nonblank up to 64 bytes; fractional dimensions are allowed within width (0,480] and height (0,280].
- Dimensions are the full native AppKit-point footprint; unknown descriptor fields are ignored. Empty publication withdraws offerings; invalid publication withdraws the catalogue, never saved placements.
- Factory context requires `variantID`, `purpose` (`preview`/`lockScreen`), `displayID`, `contentSize:{width,height}`, and effective `appearance:{material,tint}`.
- Encode an unassigned preview's `displayID` as explicit null; lock-screen contexts require UUID. Dimensions must match the variant; never send placement coordinates or preview scale.
- Extension settings have no host-defined JSON schema: providers own their controls and persistence, independently of host arrangement/theme/variant settings.
- Host extension preferences are `disabledExtensions` (sorted ID array), `extensionSneakPeeksInFullscreen.<id>` (Boolean), and `approvedExtensionPublishers` (ID-to-Team-ID dictionary).
- **All ABI calls/callbacks run on the main thread; settings controllers are borrowed, widget factories return fresh +1-retained controllers per request.**
- **Detach native content before provider destruction; never `dlclose` Swift plugin code.** Check `ExtensionRuntime.swift`, registry lifetime handling, and the API header before ownership changes.

## Editor invariants
- Preserve off-center grabs when moving. Picker clicks use `Settings/LockScreenWidgetPicker.swift`: beginDrag(moving:false) → evaluate → drop at exactly normalized (0.5,0.5), with token cleanup and no snapping/relocation; shared editor APIs are unchanged. Do not let preview scaling leak into native dimensions or persisted positions.
- Center adds still obey clock/auth/inset/conflict validation; a 320×112 variant fits at center on tested 1440×600/900/1120 displays, but a 1440×450 display rejects it for the authentication exclusion; occupied centers may also reject. One placement per provider/widget disables all its picker variants; variant changes remain in selection controls.
- Keep native previews passive/clipped; the outer Settings editor owns input. Retain `mouseDownCanMoveWindow == false` on transparent drag targets.
- Keep pending asynchronous drops alive through native session-end; stale completions must not cancel a newer drag.
- Settings Trash is an always-visible, icon-only, padded bottom-trailing 44-point target; visibility does not require selection, but deletion still does: tilt only for an authorized selected moving source, shake only after token-matched completion removes that placement without error; retain feedback briefly after selection clears, reset on exit/end/new drag, and respect Reduce Motion.
- Reauthorize live provider generation and variant at drop/mount time; previews and cached snapshots are not authority.
- Keep existing placement validation authoritative after snapping; reject invalid positions rather than silently clamping, resizing, displacing, or substituting variants.
- Removing visual inset guides must not remove shared geometry exclusions; conflicting valid widget pairs suppress all participants rather than choosing a saved-order winner.
- Preserve native identity for title-only updates; provider generation, variant dimensions, or factory context changes require remounting.
- Settings uses a uniform 48-display-point grid centered on the display (about 27 canvas points at an 800pt-wide preview of 1440pt); `LockScreenWidgetGrid` owns both quantization and dots through the same canvas transform, including global origins and Y flip. Nearest-grid quantization replaces magnetic center/edge/widget alignment entirely; hover/drop share the same path, retain grab offset, bypass Trash, and never clamp or fall back from invalid grid points. Existing saved off-grid centers stay untouched until moved; click-add remains exactly (0.5,0.5).
- Settings view owns per-token haptic state: native `.alignment` feedback only on eligible cell changes, never initial entry/same cell/drop/exit/invalid/Trash/stale callbacks. Reset on token/exit/invalid/Trash/drop/disappearance; throttle to 80ms without queued feedback. Native API respects system preferences; no new preference or Reduce Motion changes.
- Keep secure hosts separate from Settings and desktop notch windows; lock/awake/active-session gates and cleanup/restoration ordering are not UI-polish concerns.

## Verification
- Run `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer swift test --filter LockScreenWidget` (grid/haptics stage: 68 tests pass, including quantization/scale/negative-origin/dot agreement, grab/hover/drop parity, invalid-grid rejection, feedback decisions, and existing picker/editor tests); default Command Line Tools can lack the SwiftUI macro plugin.
- Run `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcodebuild -project boringNotch.xcodeproj -scheme boringNotch -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build` for Settings compilation (grid/haptics stage build verified successfully before commit); do not repair unrelated work silently.
- `Package.swift` includes Settings snapping and picker transaction seams but excludes Settings views and ExtensionManager; package tests alone do not prove app compilation or native input behavior.
- Shared-helper verification: the widget command above passed 71 tests (including source-SDK/host-context Codable parity, finite RGBA bounds, adapter and effective/fallback semantics); the app build above succeeded. `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc -typecheck -target arm64-apple-macosx14.0 -module-name StandaloneWidgetPlugin boringNotch/components/LockScreenWidgets/WidgetAppearance.swift` passed; a second invocation also included a temporary plugin usage example exercising constructor/modifier and context decoding, without importing the app. `git diff --check` passed.
- Settings glass verification: no optical test was added for the declarative backgrounds. Package tests exclude this view; neither check proves optical rendering or older-OS fallback appearance. Manually verify glass/tints/contrast, transparent preview cards, native sheet composition, and macOS 14/15 material fallbacks.
- App-target hosted input tests check hit-testing/clicks, not actual native dragging; manually check grab offset, picker adds/rejections/Done, provider changes, Escape, outside release, and hover/drop agreement.
- Manual checks remain: dot readability/window resizing, dot-to-center alignment at preview scales, off-center grabs, invalid red/rejected drops, haptic entry/cell-change/throttle/exit/Escape/Trash/rapid-token behavior and system preferences, plus cursor, clock/date/avatar, input pass-through, Trash tilt/delete shake, and Reduce Motion. No physical haptic, screenshot comparison, or interactive native-drag check is automated.
- Enable `BORING_NOTCH_WIDGET_INPUT_DEBUG=1` only for bounded Settings input diagnostics; fake-host tests do not verify physical SkyLight or material rendering.
- Update this file in the same change whenever Settings behavior, extension routing/contracts, formats, invariants, verification commands, or roadmap status changes; require delegated agents to report the corresponding context updates.
- If a change affects guidance in the lean agent-context skill, update `/Users/kunalkashyap/.pi/agent/skills/agents/SKILL.md` too; keep project-specific facts here, not in the reusable skill.
- If this file disagrees with source, trust source and update this file; keep detailed extension contracts in the existing docs rather than duplicating them here.
