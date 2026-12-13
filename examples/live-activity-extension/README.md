# Standalone Focus Timer extension

> **Development acceptance fixture — not advertised public widget support.**
> This sample deliberately publishes its standalone widget even when the host
> does not advertise `lockScreenWidgetVersion`. The user explicitly authorized
> this local exception to exercise the current host's Settings/secure pipeline.
> It is unconditional in the sample's actual app path, not a smoke-only flag.
> Production providers are expected to check `lockScreenWidgetVersion: 1` before
> relying on support. No host advertisement, ABI, geometry or input policy changes
> are made here. Older hosts ignore the unknown capability/exports and retain the
> existing activity, tab and supported-peek behavior.

This macOS 14+ example builds independently from Boring Notch. It imports only
AppKit, Combine and SwiftUI and exports the C ABI in
[extension-api.h](../../docs/extension-api.h). Each display gets its own leading
and trailing `NSHostingController`, plus its own native tab and short lower-peek
controller. All controllers retain a shared observable timer model safely through
extension shutdown. No example code is compiled into the host.

From this directory:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
./build.sh
./smoke.sh
./smoke-install.sh
```

The build creates `dist/org.example.boringnotch.focus-timer.bnplugin` and `dist/FocusTimer-development.zip`
for your Mac's current architecture. The smoke test loads the actual signed
package through the host's runtime and checks registration metadata, separate
view ownership, v2 layout-context delivery, separate regular/compact renders,
shared state updates, actual host width changes, expiry renewal, withdrawal,
change callbacks and controller safety after destruction. It also exercises the
v1 factory used by older hosts and rejects invalid v2 and peek contexts. Peek tests
check support detection, publication/sequence stability during live updates,
replacement, republication, explicit timed withdrawal, and completion without an
upper activity. Fixture-only ABI events switch the withdrawal scheduler to a
manual clock and fire the same scheduled action deterministically; timer tests do
not sleep or poll. Existing rendering tests still settle offscreen AppKit views.
These scripts do not launch or modify a running Boring Notch instance.

The bundle also registers a **Focus** tab beside Home and Shelf. Its complete
SwiftUI layouts, live progress bar, and start/pause/end controls live in this
example, with no extension code compiled into Boring Notch. Tab content updates
the same timer model as the collapsed activity; metadata publications are only
needed when a title, icon, or registered tab changes. The smoke tests verify
live rendering, metadata updates, removal, and fresh per-display controllers.

The tab explicitly declares `presentations: ["regular", "compact"]` and exports
`bn_extension_tab_view_v2`. The host supplies the presentation, display ID, and
finite content bounds through JSON. Regular mode places the timer beside its
controls; compact mode places the timer beside its heading and the controls
below the progress bar. Both use the same `FocusState` and `FocusControls`.
The example retains `tab_view_v1` for older hosts, which receive regular content.
Extensions omitting `presentations` remain regular-only; the host hides them in
compact mode and returns to Home if necessary.

Keep every layout inside the provided viewport. Preferred size cannot enlarge
the notch, and compact support must be authored explicitly rather than scaling
the regular view. Decode context during the factory call, ignore unknown keys,
and reject unsupported presentations or invalid dimensions. The host can remount
on mode or size changes, so durable state belongs in the model rather than in a
particular controller. Smoke screenshots are written under the system temporary
directory in `boring-native-tabs-validation/`.

## Passive standalone widget

The manifest keeps `apiVersion: 1` and adds `lockScreenWidgets` with both native
exports. One stable offering, `focus-timer` / `compact`, is 220 × 100 AppKit
points including padding/background. It shows the existing shared `FocusState`:
running countdown, paused retained time, or **No timer** when inactive (End keeps
seconds in the model, so inactivity is checked explicitly). Enabling still starts
the usual 25-minute timer; mounting never starts/resets it. There are no controls
or interaction in the widget. Use the existing extension settings or tab controls.

Every preview/secure request returns a fresh +1-retained `NSHostingController`.
Controllers share the plugin model, not the C instance/host context. Live ticks
update mounted views without catalogue notifications or remounts; removal and
recreation preserve state while the instance lives. Destroy cancels work, silences
callbacks and leaves retained controllers safe/inert. Re-enabling creates a new
instance with the existing auto-start behavior.

The bounded UTF-8 decoder requires the complete factory context, including an
explicit `displayID` key: null only for preview, otherwise a UUID. It validates
purpose, exact variant/finite dimensions and the shared `WidgetAppearance`,
ignoring unknown fields. The build compiles the canonical, attributed
`../../boringNotch/components/LockScreenWidgets/WidgetAppearance.swift` directly
(no drifting copy, host adapter or app import). Composition passes the effective
named variant (5/11/19, default 11) and matching 16-point native/shape radius to
`.widgetAppearance`. The helper's private Liquid Glass API risks/fallbacks remain
as documented in [extensions.md](../../docs/extensions.md).

For manual local acceptance, build the Debug host and load the development ZIP
as described below, then use **Settings → Lock Screen** to enable widgets and add
**Focus Timer → Compact** in the picker. Check running, pause/resume, End, remount,
and named appearance changes in the preview, then separately verify actual secure
presentation on the target Mac. No app launch or physical lock test was performed
for this change; public external support remains unadvertised.

### Automated verification for this change

From the repository root, with the `DEVELOPER_DIR` export above:

- `bash examples/live-activity-extension/build.sh` — passed (arm64 ad-hoc bundle/ZIP).
- `bash examples/live-activity-extension/smoke.sh` — passed; includes signed runtime
  and raw widget exports, bounded publication, missing/unsupported/advertised host
  exception, invalid contexts/UTF-8, effective presets, independent controllers,
  live/paused/inactive state, remount and retained teardown. Existing activity,
  regular/compact tab and peek assertions remain intact.
- `bash examples/live-activity-extension/smoke-install.sh` — passed, including widget
  publication on the real unadvertised manager and withdrawal/fresh enable/update.
  Installation/preferences are isolated in temporary directories; no user app
  extension directory is modified. The existing uninstall fixture uses the host's
  Trash path for its temporary test bundle.
- `swift test --filter LockScreenWidget` — 107 tests passed; `swift test` — 307 passed.
- `xcodebuild -project boringNotch.xcodeproj -scheme boringNotch -configuration Debug -destination 'platform=macOS' CODE_SIGNING_ALLOWED=NO build` — succeeded.

Offscreen/native status checks are not screenshots, physical input/secure-session
or material-optics evidence. Production notarization and actual multi-display,
lock/unlock, sleep/session gates, nonactivation/pass-through, glass contrast and
pre-26 fallback remain manual acceptance. No app launch or physical locking is
part of these commands.

## Try the independent lower peek (no 25-minute wait)

Build the Debug host from the repository root (or use Xcode's Debug scheme):

```sh
xcodebuild -project boringNotch.xcodeproj -scheme boringNotch \
  -configuration Debug -derivedDataPath .build/stage7-app CODE_SIGNING_ALLOWED=NO build
```

Quit any other Boring Notch instance first. For a local development run, launch
the executable with the development opt-in in its environment:

```sh
BN_ALLOW_DEVELOPMENT_EXTENSIONS=1 \
  ".build/stage7-app/Build/Products/Debug/Boring Notch.app/Contents/MacOS/Boring Notch"
```

In **Settings → Extensions → Installed**, choose/drop
`examples/live-activity-extension/dist/FocusTimer-development.zip`. Updating an
already loaded bundle requires quitting/relaunching the host; do not mistake the
old loaded image for the newly built example.

1. Enabling starts the existing 25-minute upper activity and registers the Focus
   tab, **but publishes no peek**. Open the extension's settings controls and
   leave the notch closed. The separate Settings window is the easiest way to
   demonstrate peeks without opening/closing the notch itself.
2. Click **Pause**, then **Resume**. Each explicit control action publishes (or
   replaces) a short `Focus paused/running · mm:ss` row below the closed notch.
   Countdown text updates the mounted model, not publication sequence/membership.
   Pause also changes the upper leading view's ideal width, as before.
3. Click **End** to finish immediately. The upper Focus activity is withdrawn,
   but **Focus finished** is independently published below whatever upper content
   the host selects (music or fallback included). Natural completion does the
   same thing. There is no need to wait 25 minutes and no separate demo button.
4. Without opening the notch or triggering other peeks, the row disappears after
   **8 seconds**, explicitly withdrawn by this extension's timer. **Start** then
   **Pause/Resume/End** demonstrates intentional republication. The regular and
   compact Focus tabs retain their existing shared controls/layouts; actions there
   also publish, but the expanded notch hides lower content. Closing consumes it,
   so use Settings for the visible closed-notch trial.

The example checks `sneakPeekVersion:1` in host updates before publishing. Older
hosts continue to get the activity/settings/tabs without peek callbacks. Factories
never publish or activate the app. Each lower mount returns a fresh +1 native
controller using the supplied finite bounds, truncating one passive summary row.
Controllers retain the model, not the C instance or host context.

The initial peek snapshot is `sequence:0, sneakPeek:null`. Start/Pause/Resume/End
increment sequence and use the stable local ID `focus-summary`; one extension-owned
8-second withdrawal task replaces/cancels its predecessor. Withdrawal retains the
current sequence and sets `sneakPeek:null`. Teardown cancels both the ticker and
withdrawal timer and makes surviving model controls inert. Host change callbacks
are deferred/coalesced: only the latest snapshot is observed, not every action in
a burst. Ordinary text updates never request republication. A new runtime resets
sequence to zero and does not replay old content.

**There is no host default expiry, queue, or automatic restoration.** Music/OSD or
another extension can replace this row; withdrawing either owner never restores
an older row. The timer never reclaims ownership. Opening/closing the notch,
lock/sleep, ineligible fullscreen targets, and display departure can consume a
publication before eight seconds. A fresh user action/higher sequence is needed
to show it again. Upper selection is not a dependency and is never changed by a
peek publication.

## Manual validation checkpoint (not yet physically validated)

Automated smokes use offscreen views and simulated display contexts; they are not
physical pointer, display, secure-session or signed-distribution evidence. Before
release, run this checklist on the actual app:

- [ ] Normal music/OSD lower peeks still work; replace Focus with music/OSD and
      vice versa. A replaced owner's later withdrawal must not clear the winner
      or restore the loser.
- [ ] Settings and regular/compact tab Start/Pause/Resume/End work; upper width
      grows/shrinks stably without flicker. Live lower text stays in one clipped
      row and never activates the app.
- [ ] A peek blocks hover-to-open; upper click/gestures/drop still work. Lower
      bounds do not trigger the parent's click/drag/scroll/drop handlers. Drag
      from lower to upper and verify the new upper target works. The demo's
      lower row is deliberately passive; use the peek-runtime button/slider
      fixture for interactive native controls.
- [ ] Multiple physical displays get independent controllers and bounded rows;
      upper selection changes do not select/replay the peek. Disconnect/reconnect
      does not replay; publish again explicitly.
- [ ] Fullscreen toggle defaults off; suppress/enable/disable on each target and
      confirm no replay on leaving fullscreen or relaxing the toggle.
- [ ] Lock/unlock, sleep/wake, and session inactivity clear content without replay;
      a new explicit action can publish afterward.
- [ ] Disable removes only this runtime's content and cancels its timers; re-enable
      starts the usual upper activity/tab with no peek. Old hosts without support
      keep the existing activity and regular/compact ABI behavior.
- [ ] Real pointer/trackpad, Reduced Motion and production Developer ID/notarized
      installation are checked separately from the ad-hoc development smokes.

The ZIP uses a local ad-hoc signature. To test installation, run a Debug host with
`BN_ALLOW_DEVELOPMENT_EXTENSIONS=1` and choose the ZIP in Extensions settings.
Release hosts require the independent publisher's notarized Developer ID
signature. This sample does not create a production signature or notarization
ticket. See [extensions.md](../../docs/extensions.md) for distribution and the
host lifecycle contract.
