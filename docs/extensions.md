# Building and distributing extensions

Independent developers can compile a native Boring Notch extension, distribute a ZIP, and let users install it from **Settings → Extensions** by dropping the ZIP or choosing a file. Extensions can be free or paid; purchase and licensing behavior belongs to the developer. The public host and example need no private source, account, or commercial configuration.

An extension can supply collapsed live activities, tabs in the expanded notch, or both. Its SwiftUI/AppKit layouts, controls, observable models, timers, and business logic stay inside its bundle. The host discovers contributions at runtime through the C ABI. Building Boring Notch never compiles, embeds, or statically links third-party extension source; the standalone example is built separately by its own script.

The in-app **Store** reads the reviewed [boring-notch-extensions](https://github.com/TheBoredTeam/boring-notch-extensions) registry. Each native extension has one source TOML; CI generates a complete JSON catalog, so approved listings and release updates appear on refresh without an app release. Paid and free releases use the same installation contract; price never gates bundle installation. See [the Store publication guide](extension-store.md) for approved release metadata and the boundary between host services and developer commerce.

## Build the example

```sh
bash examples/live-activity-extension/build.sh
bash examples/live-activity-extension/smoke.sh
bash examples/live-activity-extension/smoke-install.sh
```

The example imports AppKit/SwiftUI, not the Boring Notch Swift module. It builds a `.bnplugin` plus a ZIP and exercises the actual package/runtime API in an isolated smoke host. Its local ad-hoc signature is for explicit Debug development mode (or the personal Release opt-in below):

```sh
open -n '/path/to/Boring Notch.app' \
  --env BN_ALLOW_DEVELOPMENT_EXTENSIONS=1 \
  --env "BN_EXTENSION_TEST_DIRECTORY=$PWD/examples/live-activity-extension/dist"
```

These environment overrides are compiled out of Release. Development packages still need an intact code signature. The sample builds for the current architecture; produce arm64 and x86_64 slices if you distribute to both.

## Personal optimized Release opt-in

Official/default Release builds still require valid, notarized Developer ID extensions. For a personal optimized host build only, explicitly add `BN_LOCAL_ADHOC_EXTENSIONS` to Swift's active compilation conditions. It is not enabled in project settings and is not a runtime environment override.

With full Xcode installed and your own existing signing setup, build into a separate directory:

```sh
# Set this to your own signing team; no repository/private team is required.
export BN_PERSONAL_TEAM_ID='YOUR_TEAM_ID'
xcodebuild -project boringNotch.xcodeproj -scheme boringNotch \
  -configuration Release -derivedDataPath /tmp/boring-notch-local-release \
  DEVELOPMENT_TEAM="$BN_PERSONAL_TEAM_ID" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS='$(inherited) BN_LOCAL_ADHOC_EXTENSIONS' \
  build
```

Keep `$(inherited)` (single quotes prevent shell expansion), and do not add `DEBUG`. Release retains its normal optimization settings. This command does not install or replace an app. Signing/provisioning must already work with your own configuration; the flag does not supply credentials or alter signing, sandbox entitlements, hardened runtime, quarantine, or macOS security. Do not disable those protections to get a build or extension to run.

The normal Developer ID/notarized check runs first. Only if it fails does this build accept a strictly valid, all-architectures ad-hoc signature with a nonempty code-directory hash. Unsigned, modified, or otherwise untrusted certificate-signed bundles are not accepted as local. Install personal bundles through **Settings → Extensions**, not the catalog/Store: catalog-expected installs reject local identities.

The existing review dialog identifies the build as local, with **no verified publisher or notarization**, and shows its code hash. There is no Debug-style automatic approval. Approval is stored separately from Developer ID publisher approvals and applies to one manifest ID and code hash; a rebuilt/changed hash requires review again. Loading re-verifies the signature and approval, and uninstall clears the approval. Already-loaded native code still requires a host restart after replacement. Extensions execute inside the host with its access; approve only code you trust. Omitting the compilation condition restores the default signature policy, even if local approvals remain in preferences.

Focused policy checks (no app installation):

```sh
swift test -c release --filter ExtensionPackageTests
swift test -c release -Xswiftc -DBN_LOCAL_ADHOC_EXTENSIONS --filter ExtensionPackageTests
```

## Package

```text
com.example.focus.bnplugin/
  Contents/
    Info.plist
    MacOS/Focus
    Resources/manifest.json
```

`CFBundleIdentifier` must equal the manifest ID. `CFBundleExecutable` names the binary under `Contents/MacOS`. Package one bundle at the ZIP root. Finder's `__MACOSX` metadata is tolerated; extra product bundles, path traversal, links, special files, encrypted entries, and duplicate/ambiguous paths are rejected. Installation limits are 100 MB compressed and expanded, 4,096 entries, and 64 KB for each manifest/Info.plist.

```json
{
  "id": "com.example.focus",
  "name": "Focus Timer",
  "version": "1.0.0",
  "apiVersion": 1,
  "activation": "always",
  "capabilities": ["liveActivities"]
}
```

`activation` is `always` (default) or `lockScreen`. It controls routine media snapshot delivery; initial snapshots and lifecycle events are still sent. `capabilities` is optional for existing v1 extensions. `liveActivities` requires the two activity exports below. Unknown capabilities are ignored for forward compatibility; incompatible `apiVersion` values fail validation.

## Standalone lock-screen widgets

**Internal secure hosting is implemented; external support remains unadvertised and physical lock-screen verification is incomplete.** The host loads these exports, validates and reconciles a shared observable offering catalogue, and provides native mount/preview infrastructure plus separate secure panels. Settings → Lock Screen provides opt-in widget configuration, theme samples and a native arrangement editor. Secure hosting requires explicit activation after desktop lock cleanup and a locked, awake, active session; unlock withdraws secure widgets before desktop restoration. The host does not advertise `lockScreenWidgetVersion`. External support must not be inferred from export loading or internal hosting alone. An opt-in SwiftUI source helper is available below; it adds no ABI service. This capability is distinct from collapsed lock-screen live activities, lower sneak peeks and tabs.

Providers declare `"lockScreenWidgets"` in manifest `capabilities`, keeping `apiVersion: 1`. Supporting hosts advertise `"lockScreenWidgetVersion":1` in update JSON. Providers must check that advertisement before relying on support; older v1 hosts ignore unknown capabilities.

The publication export is:

```c
const char *bn_extension_lock_screen_widgets_v1(void *instance);
```

It returns borrowed, NUL-terminated UTF-8 JSON. The host copies it before the next extension call. The existing main-thread-only ABI convention applies.

```json
{
  "lockScreenWidgets": [
    {
      "id": "focus-timer",
      "title": "Focus Timer",
      "variants": [
        {"id": "compact", "title": "Compact", "width": 220, "height": 100},
        {"id": "expanded", "title": "Expanded", "width": 360, "height": 180}
      ]
    }
  ]
}
```

| Boundary | Rule |
| --- | --- |
| Snapshot | At most 65,536 UTF-8 bytes, excluding the terminating NUL |
| `lockScreenWidgets` | Required array containing 0–4 widgets |
| Widget fields | Required `id`, `title` and `variants` |
| `variants` | Required array containing 1–4 variants, including for single-size widgets |
| Variant fields | Required `id`, `title`, `width` and `height` |
| Widget and variant IDs | Strings matching `[A-Za-z0-9][A-Za-z0-9._-]*`, at most 100 UTF-8 bytes |
| ID uniqueness | Widget IDs unique within the provider; variant IDs unique within their widget |
| Widget and variant titles | Nonblank strings, at most 64 UTF-8 bytes |
| Width | Finite number, greater than zero and at most 480 |
| Height | Finite number, greater than zero and at most 280 |
| Unknown fields | Ignored for forward compatibility |

Dimensions are AppKit points; fractional values are allowed. They describe the total widget footprint, including provider background and padding. Title limits count UTF-8 bytes, not characters. IDs remain stable across title changes; the host namespaces widgets by provider identity plus widget ID. Different widgets may reuse a variant ID such as `compact`.

Placement coordinates, selected variant, display targeting, enabled state and user appearance preferences are host-owned configuration, not provider publication fields.

The initial host configuration is versioned Codable data backed by Defaults: version 1, `enabled: false`, a requested global appearance, and an empty `placements` array. Each placement stores `providerID`, `widgetID`, `variantID` and a normalized `center` (`x`, `y`), both finite in 0...1 with a bottom-left origin. Placement identity is the unique `(providerID, widgetID)` tuple; changing its selected variant does not create another placement. No provider catalogue, availability, geometry or effective appearance values are persisted. Missing providers, widgets and variants never trigger placement cleanup. Reads reject corrupt or unsupported-version data without replacing it in storage. The initial appearance is untinted `blur` with neutral sRGB white tint (1, 1, 1) and requested alpha 0, following the existing white control-color default rather than adding a product color. Settings and secure hosting consume this configuration without persisting resolved presentation state.

### Shared placement resolution

The host has a value-only display/geometry/presentation resolver shared by Settings and the secure presentation controller. Display selection is built-in first, then the `CGMainDisplayID()` match, then `NSScreen.main`, then the first screen. It uses the full selected screen's global AppKit frame, including negative origins; no screens or invalid selected-display facts yield no eligible placements. Normalized bottom-left centers map to `screen.origin + center * screen.size`; published content dimensions stay fixed. Canvas transforms explicitly flip to top-left/Y-down coordinates with an injected scale and origin.

The single injectable **provisional prediction policy**, not a measurement or safety guarantee, reserves left/right insets of 2.45% of screen width, top 9.8% and bottom 7.7% of height. Predicted clock bounds span x=32.5–67.5%, y=11.9–30.1% down from the top; predicted authentication bounds span x=36–64%, y=67.1–90.9% down from the top. Each inset thickness is 70% of the previous policy; each exclusion's width and height are 70% of their previous values with its center preserved (49% of the previous area). These change only our placement predictions, not macOS clock or authentication controls. Insets/exclusions have no extra gap. Widgets require an x **or** y separating gap of at least 1.5% of the shorter screen dimension (no diagonal-distance shortcut). Exact touching of reserved boundaries and exact minimum widget gaps are allowed. Nothing is clamped, resized or moved automatically; geometry is never persisted.

Resolution retains every saved entry with structured reasons. Unavailable/missing variants and individually invalid geometry reserve no space. All participants in conflicting otherwise-valid pairs are suppressed, including every participant in an A–B–C conflict chain; saved order never picks a winner. Candidate evaluation replaces only the moving identity's old footprint and returns diagnostics without mutations or displacement. Disabled configurations retain diagnostics and add a neutral disabled eligibility reason; editor candidate checks ignore that toggle. The secure presentation controller separately enforces runtime session gates. Smaller exclusions can make previously suppressed saved placements eligible; those placements may introduce conflicts that suppress previously visible widgets. Saved configuration is not migrated. Actual authentication clearance still requires manual testing, especially because authorized Now Playing panels can intercept clicks across their entire footprint.

New widgets added through the Settings picker try exact display center first, then existing 48-display-point grid centers ordered by squared distance from display center; equal distances prefer lower X, then lower Y in bottom-left/Y-up coordinates. The editor lazily caches only candidate positions/order by display frame (including point dimensions), never eligibility. Every candidate uses fresh editor validation for the chosen dimensions, current providers, exclusions, widget spacing and placements; the first accepted candidate goes through the existing guarded drop/revalidation. Success selects the new widget and dismisses the picker. Exhaustion or failure leaves the picker open with feedback; no fit leaves saved configuration unchanged. Existing-widget moves retain rejection at invalid positions, including A-over-B, with no swap, displacement or automatic relocation. No saved placements are migrated.

Eligible snapshots carry identity, variant generation, target display UUID, published dimensions, global frame and resolved appearance. Conversion to a native mount reauthorizes against the live registry and rejects stale generations. Injected material capabilities fall unsupported requested glass back to blur, never solid/clear to glass; this does not yet claim real OS material support. Provider-owned styling may ignore the preferences. The resolver itself does not own Settings gestures, secure windows, rendering or capability advertisement.

### Publication acceptance and rejection

The host validates the entire snapshot before accepting any part of it:

- A valid snapshot atomically replaces that provider's accepted offerings.
- `{"lockScreenWidgets":[]}` is valid intentional withdrawal of all offerings.
- NULL, malformed or oversized JSON, missing required fields, duplicate IDs, or invalid values reject the entire publication and withdraw that provider's current offerings. Report a validation diagnostic; do not partially accept entries or retain the previous catalogue.
- Withdrawal or rejection never deletes saved placements.
- A later valid publication restores offering availability.

The initial read and authenticated `lockScreenWidgets.changed` callbacks are deferred/coalesced against the active runtime generation. Rejected, empty, disabled and removed offerings synchronously detach tracked native widget UI before runtime destruction; saved configuration is untouched. This defines the offering catalogue and native host lifetime, not secure presentation eligibility or window creation. Publication alone does not provide rendering support.

### Native controller factory

Providers declaring `"lockScreenWidgets"` must export both the publication function above and this factory:

```c
void *bn_extension_lock_screen_widget_view_v1(
    void *instance,
    const char *widget_id,
    const char *context_json
);
```

The provider creates the complete native widget UI and returns a pointer to an `NSViewController`, not a bare `NSView` or SwiftUI `View` value. SwiftUI providers can use an `NSHostingController`. Optional appearance-helper composition happens inside the provider's UI; there is no mandatory host styling wrapper.

Example factory context:

```json
{
  "variantID": "compact",
  "purpose": "lockScreen",
  "displayID": "display-uuid",
  "contentSize": {"width": 220, "height": 100},
  "appearance": {
    "material": "blur",
    "tint": {"red": 0.2, "green": 0.4, "blue": 0.8, "alpha": 0.3}
  }
}
```

| Required context field | Meaning |
| --- | --- |
| `variantID` | ID of a currently published variant of the requested widget |
| `purpose` | `"preview"` or `"lockScreen"`; context, not a security boundary |
| `displayID` | Target display UUID string; null for an unassigned preview; lock-screen requests have a target display UUID |
| `contentSize` | Finite positive `width` and `height` matching the selected variant's published footprint in AppKit points |
| `appearance` | Object containing host-resolved user background preferences for this mount, as defined below |

`widget_id` identifies a currently published widget. Providers decode and validate context, ignoring unknown fields. No position or preview scale is supplied. For example, a 220 × 100 widget shown at 25% canvas scale still receives 220 × 100 layout bounds, not 55 × 25.

#### Ownership and lifetime

- All factory calls occur on the main thread.
- `widget_id` and the NUL-terminated UTF-8 `context_json` are borrowed for the call. Copy any values needed afterward.
- Every successful request returns a **fresh +1 retained controller**. The host consumes that retain using `takeRetainedValue()`.
- Never share controllers between requests, previews or displays. Separate controllers can share a provider-owned model.
- Controllers retain their required models independently of the extension instance and remain safe through removal and provider teardown, following the base ABI lifetime rules.
- Keep durable state outside controllers so recreation does not lose it.

The provider owns content layout, styling, optional background composition and live content updates. The host owns mounting, placement, display targeting, fixed bounds, clipping and presentation eligibility. Preferred or intrinsic size cannot enlarge the published footprint. Extension lock-screen mounts remain passive; all previews are passive and do not grant control over the host's arrangement canvas. The host's built-in Now Playing widget has a narrowly authorized mouse-only previous/play-pause/next and click/drag-seeking exception for secure mounts only. It reuses the notch's production slider and existing player methods; idle or invalid-duration playback cannot seek. This is internal registration policy, not an extension capability or factory-context field; it grants no keyboard focus, menus or app launching. Extension mounts and all previews remain passive, including their sliders.

#### Unavailable content and recreation

A NULL factory result produces a host-owned unavailable-content placeholder in preview. On the actual lock screen, it suppresses that mount without displaying an empty background panel. Preserve the saved placement and do not automatically fall back to another variant.

Before presenting a mount with changed variant, purpose, target display, dimensions, provider generation or appearance context, the host must request a fresh controller. The native host uses deliberate mount identity for these changes; preview scaling remains the caller's responsibility. NULL results are stable until an explicit remount/retry, not automatically retried during layout or frame-only refreshes. Secure suppression tracks only the current eligible mount identity; a new eligible lifecycle, provider generation or factory context permits a fresh request. Title-only publication changes preserve controller identity. Ordinary live content updates use the provider's model without republishing; providers must tolerate recreation without losing durable state.

The Settings editor and implemented secure host use the same selected-display, geometry-policy, presentation-snapshot and mount-identity seams. Insets and clock/authentication guides are provisional predictions, not system measurements. With no valid display, the canvas is explicitly illustrative and cannot accept placement drops. Invalid drops and variants are rejected without changing the saved arrangement. Missing offerings retain selectable, removable placeholders; placeholder dimensions are editor-only. Configuration load errors disable editing without overwriting stored data. The existing “Show notch on lock screen” preference is independent of the default-off standalone widget configuration toggle. Settings reference clock/avatar artwork is not resized with the reduced placement exclusions and may extend beyond them; the account-name width follows the narrower authentication region, so long/localized names may scale down or truncate. These passive references do not establish actual system UI clearance.

### Optional appearance composition

The host supplies resolved appearance preferences in the factory context's `appearance` object. Providers do not need to know whether those preferences originated from global or per-placement Settings. Preview and actual lock-screen requests use the same appearance schema.

Appearance requires `material`, one of `"liquidGlass"`, `"frostedGlass"`, `"blur"`, `"solid"` or `"clear"`, and a `tint` object with `red`, `green`, `blue` and `alpha`. All four tint components remain required and must be finite numbers from 0 to 1; RGB components use sRGB. For glass and blur, alpha controls the background tint layer, not the material opacity or widget content opacity. Solid uses fixed effective tint alpha **0.95**, ignoring requested alpha, and no glass/blur layer. Clear supplies **no background** (neither material nor tint); it does not fade or hide widget content. Requested tint and alpha are retained when switching materials; effective tint is derived, not persisted. Appearance also accepts optional `liquidGlassVariant`: an integer named preset, **5** (Tinted Glass), **11** (Liquid Glass) or **19** (Soft Glass). Missing or null means effective **11**; unsupported values and wrong types are rejected, never clamped. This request persists even with a non-glass material or an availability fallback. Legacy encoding omits the key when unset. Configuration remains version 1 and the five material strings are unchanged; an older host ignores this optional field and can erase it when resaving configuration. Corner treatment remains provider-owned.

| Material | Requested treatment |
| --- | --- |
| `liquidGlass` | Liquid Glass background |
| `frostedGlass` | Frosted glass background |
| `blur` | General blur background |
| `solid` | Tint-only background, fixed effective alpha 0.95; no glass/blur |
| `clear` | No background; content remains unaffected |

These values replace the earlier generic `"glass"` value. The shared helper maps Liquid Glass on macOS 26+ to an Atoll-derived custom system-glass bridge (default numeric variant **11**), not public SwiftUI `.glassEffect`. Frosted Glass remains `.regularMaterial` plus tint, and Blur remains `.thinMaterial` plus tint. Solid is tint-only at 0.95 alpha; Clear emits no background. Physical secure-window material verification remains manual.

The provider constructs its complete widget UI. The optional `WidgetAppearanceView` constructor and `.widgetAppearance(material:tint:shape:liquidGlassVariant:liquidGlassCornerRadius:)` modifier compose a passive, accessibility-hidden background behind arbitrary SwiftUI content. The last two arguments default to `.defaultVariant` (`.v11`) and `12` points, preserving existing source calls. They do not clip, pad, recolor or change the opacity of foreground content. Compile the helper source into the provider; no SwiftUI value crosses the C ABI and no additional host appearance accessor is required. Providers may ignore the helper and preferences and supply their own styling. There is no mandatory host wrapper or enforced visual compliance for actual widget mounts. Settings mounts provider-native previews with the same resolved appearance request as actual widgets; it does not wrap them in a host glass background or substitute a Clear context.

Appearance is a snapshot for that factory request:

- Copy/decode appearance data during the factory call, like the rest of the borrowed context.
- Version 1 has no appearance subscriptions or update callbacks.
- Settings debounces continuous appearance edits before recreating native previews; other context/identity changes deliberately remount. Named-variant changes are appearance-context changes and use those same remount rules.

The host resolves OS availability before supplying appearance: Liquid Glass requires macOS 26; frosted glass uses the already-available visual-effect material baseline. When a requested glass treatment is unsupported, it uses `"blur"` instead, preserving the requested preference. The helper also resolves unavailable Liquid Glass to Blur for standalone callers, retaining the input material/tint/named variant rather than mutating requested values. OS availability alone does not establish correct secure-window rendering; physical material verification remains incomplete.

#### Using the source helper in a Swift plugin

Copy `boringNotch/components/LockScreenWidgets/WidgetAppearance.swift` into your plugin sources (retain its license/attribution), then include it in your `swiftc` source list or Swift package target. It imports Foundation, SwiftUI, AppKit and ObjectiveC, supports a macOS 14 deployment target with the macOS 26+ SDK and Swift 6.2+ compiler (including main-actor-isolated teardown), and needs no app module, host-linked library, Defaults dependency, paired bridge file or new export. The same file contains the adapted Atoll bridge with its GPL/Atoll attribution; retain those notices when copying. The host's synchronized Xcode group and focused package target compile the same file. `LockScreenWidgetAppearance.swift` contains the app-only adapter; do not copy that file into plugins.

Your existing decoded factory-context type can declare `let appearance: WidgetAppearance`. This small example decodes just that field; continue validating the full context, widget/variant and dimensions in your factory before constructing content:

```swift
import Foundation
import SwiftUI

struct AppearanceContext: Decodable {
    let appearance: WidgetAppearance
}

func makeSample(contextData: Data) throws -> some View {
    // Copy the borrowed context JSON during the factory call, then decode it.
    let context = try JSONDecoder().decode(AppearanceContext.self, from: contextData)
    return WidgetAppearanceView(
        material: context.appearance.material,
        tint: context.appearance.tint,
        shape: RoundedRectangle(cornerRadius: 12),
        liquidGlassVariant: context.appearance.effectiveLiquidGlassVariant,
        liquidGlassCornerRadius: 12
    ) {
        Text("Provider content").padding(16)
    }
    // Equivalent on any View:
    // content.widgetAppearance(material: context.appearance.material,
    //                          tint: context.appearance.tint,
    //                          shape: Capsule(),
    //                          liquidGlassVariant: context.appearance.effectiveLiquidGlassVariant,
    //                          liquidGlassCornerRadius: .infinity)
}
```

`WidgetAppearance.Tint(red:green:blue:alpha:)` is public and throwing; both it and JSON decoding reject nonfinite or out-of-range RGBA. `WidgetAppearance.Material` accepts exactly the five documented strings. `WidgetAppearance(material:tint:)` remains nonthrowing and leaves the optional variant unset. `WidgetAppearance(material:tint:liquidGlassVariant:)` is throwing and validates the optional integer using the same 5/11/19 rules as decoding. The immutable `liquidGlassVariant: Int?` retains the request; `effectiveLiquidGlassVariant: LiquidGlassVariant` supplies the typed renderer input (11 when absent). `resolved(liquidGlassAvailable:)`, `hasBackground` and `effectiveTint` expose pure background semantics without modifying requested values. Providers built with an older copied SDK ignore the optional field and continue rendering their previous default; copy the updated SDK, consume the effective variant as above, and rebuild to honor named host choices. Helper adoption and appearance compliance remain optional.

#### Custom Liquid renderer inputs and risks

`LiquidGlassStyle` provides meaningful source-only presets: `.tinted.variant == .v5` (**Tinted Glass**), `.liquid.variant == .v11` (**Liquid Glass**) and `.soft.variant == .v19` (**Soft Glass**). Pass `LiquidGlassStyle.liquid.variant` (or either other style) to the existing `liquidGlassVariant:` argument as shown above. All use the single shared renderer; these app-chosen names are not Apple optical guarantees or new wire material values. Omitting the renderer argument still uses **11** for source compatibility. To honor host selection, pass the decoded appearance's `effectiveLiquidGlassVariant`; hardcoded presets intentionally override that request.

`LiquidGlassVariant` exposes `.v0` through `.v19`, `CaseIterable`, `Identifiable`, `Sendable`, `supportedRange`, `defaultVariant == .v11` and `clamped(_:)` (integer inputs outside 0...19 clamp to the endpoints). The values are Atoll's experimental range, not named or guaranteed Apple optical styles. Pass `liquidGlassVariant:` to either constructor or modifier; changing that argument and/or tint updates the existing native bridge within SwiftUI identity. The generic renderer API remains independent of the optional named appearance request: all 0...19 values remain available to providers, while persisted/wire `liquidGlassVariant` accepts only 5/11/19. No ABI service, subscription or numeric Settings slider is added. Host context changes still follow the existing remount rules; providers can update their own SwiftUI state independently.

The bridge hosts only white at 0.04 opacity plus the supplied tint overlay. Foreground stays outside the AppKit glass hierarchy. A high requested tint alpha can obscure glass; it is not silently reduced or replaced with an opaque fixed frosted material. Set `liquidGlassCornerRadius:` to the rounded shape's radius; use `.infinity` for a circle/capsule (resolved to half the shorter dimension). The supplied SwiftUI shape clips only the background. Arbitrary shapes are clipped correctly, but the native optical contour remains a rounded rectangle; arbitrary-shape refraction is not promised. Existing calls default to a 12-point native radius.

On macOS 26+, runtime lookup resolves `NSGlassEffectView`, using typed public `contentView`/`cornerRadius` properties. The **undocumented** `set_variant:` implementation selects the variant. Atoll-style backdrop configuration finds internal `CABackdropLayer` objects and uses **private KVC/KVO** for `windowServerAware = true` and `scale = 1.0`. Setup is coalesced on the main queue after attachment/layout/updates, with no detached/no-layer polling; observers and pending setup are removed on detachment/dismantle. Native hit-testing always returns nil; no foreground/input controller is wrapped or replaced.

Fallbacks differ: pre-macOS 26 helper calls retain the existing `.thinMaterial` + tint Blur fallback; a missing runtime glass class on the custom path uses `NSVisualEffectView(.underWindowBackground)` with the hosted fill and outer clipping. A missing variant setter leaves **system-default native glass**, not blur. Lookup/selector guards do **not** make the bridge safe against changed method ABI, internal layer keys, Objective-C KVC exceptions or KVO behavior. This is unsupported private API with compatibility and distribution-review risk, not a fully guarded public renderer.

Standalone source check (no app import or companion source):

```sh
DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc -typecheck \
  -target arm64-apple-macosx14.0 -module-name StandaloneWidgetPlugin \
  boringNotch/components/LockScreenWidgets/WidgetAppearance.swift
```

Settings chrome (picker panel, add/Trash and picker +/check) uses the same bridge at fixed variant **15**, with its existing hover/red tints and outer shapes; it never covers the full editor canvas. Older Settings chrome keeps its original SwiftUI fallbacks.

The Settings theme selector offers **Tinted Glass (5)**, **Liquid Glass (11)** and **Soft Glass (19)** alongside Frosted Glass, Blur, Solid and Clear; there is no separate numeric selector. All three named choices save `"liquidGlass"` plus their `liquidGlassVariant` through the editor, including glass-to-glass changes. Highlighting derives from the stored requested material and variant (default 11), not local state. Non-glass choices retain the saved variant. Each glass sample uses its explicit style. Arrangement and picker show passive provider-native content with the real resolved appearance context, at published dimensions before scaling; there is no host glass audition or Clear-context substitution. Presentation generation validation and existing appearance debounce/remount identity remain authoritative. The built-in Now Playing widget consumes the effective host variant with matching 24-point native/shape radii; optional providers can ignore or override the request. Fixed-15 Settings chrome is unchanged. Native sheet/window composition, backdrop content, contrast/accessibility settings and OS changes limit the optical result: neither compilation nor OS availability promises Atoll-identical optics or secure-window compatibility. Manually check persistence/reload, variant-triggered remounts, tint/contrast, drag pass-through and material fallbacks on target OS versions.

### Conceptual provider factory

The following Swift-like pseudocode illustrates the ownership and composition flow, not a compilable SDK example. `decodeAndValidateContext`, the widget builders and the optional background builder represent provider-side code; no Swift helper API is frozen here. The provider checks the requested widget/variant against its current publication and validates the context, including matching dimensions, before building content.

```swift
func makeWidgetController(instance, widgetID, contextJSON) -> UnsafeMutableRawPointer? {
    guard let context = decodeAndValidateContext(contextJSON),
          let model = instance.model(for: widgetID),
          instance.publishes(widgetID, variant: context.variantID,
                             size: context.contentSize) else {
        return nil
    }

    // Each builder creates a new view tree; the durable model can be shared.
    let content = buildWidget(model: model, variant: context.variantID)
    let widget = content.background {
        // Optional: build from appearance, or use provider-owned styling.
        buildProviderBackground(appearance: context.appearance)
    }
    let controller = NSHostingController(rootView: widget)
    return Unmanaged.passRetained(controller).toOpaque()
}
```

The actual C export has the signature declared above. It decodes borrowed arguments during the call and returns the retained controller pointer; the host consumes that retain. The background builder operates on Swift values decoded from JSON, not on a SwiftUI value returned by the host.

### Publication changes and provider lifecycle

After changing published offerings, notify the host with:

```c
command(context, "lockScreenWidgets.changed", 0);
```

The host defers reconciliation until the current extension call returns and coalesces repeated notifications. It reads the latest snapshot, not every intermediate publication. An initial snapshot is read when an enabled provider becomes available; commands during `create` are neither needed nor supported.

Only notifications associated with the active provider instance's command context are authorized. Pending reconciliation from old, disabled or destroyed instances must not modify the current catalogue.

Empty or invalid publication withdraws offerings under the acceptance rules above. Disabling or removing a provider also removes its offerings from the available catalogue, while retaining saved placements. Re-enabling creates a fresh instance and reads its current publication.

Saved placement identity is **provider ID + widget ID**; the selected variant belongs to that placement. If the saved widget or selected variant is no longer published:

- Preserve the saved configuration.
- Mark it unavailable in Settings and suppress its actual mount.
- Do not silently substitute another widget or variant.
- If the saved widget and variant return, the placement becomes eligible again, subject to normal presentation gates.

Unavailable offerings cannot supply new mounts. Provider-owned UI must be detached before instance destruction. Provider revocation synchronously detaches native content and closes active or retiring secure hosts. Ordinary unlock disables input immediately and may briefly retain passive visuals for a host-owned fade; sleep, session inactivity and stop close hosts synchronously. Controllers and their retained models must remain safe through teardown under the base ABI rules; removal does not cancel arbitrary provider tasks for them.

Title-only changes must preserve controller identity; variant, dimensions, display or purpose changes require a fresh controller before presenting the changed mount, as described above. Ordinary live content updates use provider models without publication notifications. Separate mounts have separate controllers and may share durable provider state.

## Publisher verification and updates

Production bundles require a valid **Developer ID Application** signature and notarization from their own publisher. They do not need the Boring Notch Team ID or a maintainer-issued key. Sign the finished bundle, submit the distribution to Apple's notarization service, and test the ZIP on a clean Mac before distribution. This repository's unsigned app builds and ad-hoc smoke test do not validate production notarization.

The host extracts into private staging with bounded streaming reads, checks bundle structure and all architecture signatures, and asks the user to review the verified publisher. Approval is stored per extension ID and Team ID. It validates the staged copy before replacement and rechecks signature and approval before loading code. A publisher change requires another review. Copying a bundle directly into Application Support does not approve it.

Disable immediately withdraws the extension's activities and tabs and destroys its instance. Re-enable creates a fresh instance. Replacing a binary that has been loaded requires an app restart: Swift runtime metadata cannot safely be unloaded with `dlclose`. Uninstall moves the package to Trash and removes approval. A failed validation leaves the previous installed package in place.

Native extensions execute **inside the Boring Notch process** and share its sandbox, permissions, and crash fate. This is a trusted native plugin model, not a per-extension security sandbox. Publisher checks gate entry; they do not isolate a loaded extension. The host's library-validation exception allows independently signed publishers while keeping its other hardened-runtime and sandbox settings. Untrusted extension execution would require a separate-process transport and a different UI boundary.

### Debug-only loading diagnostics

To diagnose an OS loading refusal, set `BN_EXTENSION_LOAD_DIAGNOSTICS=1` in the **Debug host's** Xcode scheme (Run → Arguments → Environment Variables), then fully stop/relaunch it yourself. This is separate from `BN_ALLOW_DEVELOPMENT_EXTENSIONS=1`: diagnostics do not approve code, change signing, remove quarantine, or relax the production notarization requirement. Both switches are absent from Release behavior.

The `extension-loading` OSLog category under subsystem `theboringteam.boringnotch` records notice-level phase boundaries for enable, staging, commit, runtime signature verification, `dlopen`, symbol resolution and instance creation. An `attempt` UUID links enable/load work, or staging on the detached task through commit/runtime on the main actor. A later enable click gets a new UUID. `enable success` / `enable failed` is the enable result; scope `returned=true` only means the scope returned (including a handled failure or cancellation). The last begin without its corresponding result helps locate a blocked operation, including the diagnostic signing-metadata reads themselves.

Staged and installed bundle/executable checks report only quarantine **presence and errno** (a zero-size `getxattr` query; no payload read), real signing Team ID and code-directory hash, separately from the synthetic development publisher. Signature API results include numeric OSStatus and `SecCopyErrorMessageString`. Failed `dlopen` captures `dlerror()` immediately, then logs only allowlisted reason phrases: raw dyld errors can contain paths and personal signing subjects. Unrecognized errors are marked unclassified, not printed. No bundle paths, certificate subjects, media or raw xattrs are logged. Host Security APIs report the running host's signed sandbox and disable-library-validation entitlements, or absent/error; this is not proof of OS execution approval or every effective kernel/runtime flag.

The opted-in Debug host also reports `Bundle.main` configuration for `LSFileQuarantineEnabled` (presence only) and `LSFileQuarantineExcludedPathPatterns` (presence and array count only, never patterns or malformed values). The existing running-host entitlement query additionally reports `com.apple.security.files.quarantine` as a Boolean or absent, never an arbitrary entitlement payload. Configuration presence is not an effective process-policy determination.

Install-time quarantine localization adds **xattr-only** observations (no new signing queries), in order:

- `source.beforePrepare`: chosen ZIP or direct bundle, before `ExtensionArchive.prepare`.
- `extract.root.parent.beforeCreate`, then `extract.root.ancestor2.beforeCreate` etc.: actual temporary extraction root's lexical parent chain, before root creation (ZIP only), bounded to 16 ancestors or filesystem root; stop on EACCES/EPERM. These are role labels only, without paths or symlink resolution. All probes use size-only, no-follow xattr queries inside the opted-in host.
- `extract.root.afterCreate`: temporary extraction root immediately after Foundation directory creation (ZIP only).
- `extract.firstDirectory.afterCreate` or `extract.firstParent.afterCreate`: first non-metadata directory creation call, including implicit parents; the latter may observe an existing root/parent.
- `extract.firstFile.afterOpen.beforeWrite`: first non-metadata file immediately after successful `Darwin.open(O_CREAT | O_EXCL)`, before any content writes; `extract.firstFile.afterWrite` checks the same file after streaming and permissions, before close. These are bounded first-entry probes, not necessarily the executable.
- `prepared.bundle.beforeCopy` and `prepared.executable.beforeCopy`: after prepare and inspection, before staging copy (also used for direct bundles, which are not extracted).
- `stage.copy begin` / `stage.copy end success=…`: bracket Foundation `copyItem`; `stage.copy.bundle.afterCopy` and `stage.copy.executable.afterCopy` immediately observe a successful copy before staged inspection/signing. Existing staged/installed metadata checks remain unchanged.

Presence already at `afterOpen.beforeWrite` localizes attachment to creation or earlier, rather than streamed content writes or staging copy. An absent→present transition brackets the first **observed** attachment, not necessarily the exact OS action: quarantine can attach asynchronously, and first-entry probes do not sample every file. `unknown`/errno is not absence. To diagnose installation, start capture before **one user-initiated ZIP install/update**, not only an enable of an already-installed bundle; use the original affected source and signed sandboxed Debug host with the same trust settings. Retain that attempt UUID through extraction, copy and runtime results, then disable diagnostics. Do not remove quarantine or re-sign to reproduce.

Retrieve only this trace in Console.app using the subsystem and category above, or use:

```sh
/usr/bin/log show --last 10m --style compact \
  --predicate 'subsystem == "theboringteam.boringnotch" AND category == "extension-loading"'
```

For live capture, substitute `stream --style compact` for `show --last 10m --style compact`. Start capture before **one** enable attempt, retain the matching attempt UUID, then unset the diagnostic switch. Logs are opt-in but notice-level and may persist in the system log store. Automated package checks and unsigned app builds cannot reproduce the signed sandboxed host's Gatekeeper boundary; no automatic prompt reproduction is performed.

## ABI and lifecycle

[extension-api.h](extension-api.h) is the binary contract. All calls and callbacks run on the main thread. No Swift generics or host application types cross it.

The five base exports are `create`, `destroy`, `update`, `event`, and `settings`, each suffixed `_v1`. `create` returns an owned instance; `destroy` cancels tasks, timers, observers, and windows. The optional settings controller is borrowed and retained by the host while displayed. Set `preferredContentSize.height` for the settings panel (bounded to 200–1,400 points).

Do not send commands during `create`; the host registers the instance after it returns. Commands become available with the first update. Store local state before callbacks. The host defers activity reconciliation until the current ABI call returns. Never retain a borrowed JSON pointer beyond the documented call boundary. Never send callbacks after destruction.

Lifecycle events are `lock`, `unlock`, `sleep`, `wake`, `session-inactive`, and `session-active`. Release hidden resources on sleep and inactive sessions. `update` receives copied UTF-8 media JSON containing title, artist, album, duration, elapsed, timestamp, rate, playing, idle, bounded JPEG artwork, favorite, and canFavorite. Ignore unknown fields. Use elapsed/rate/timestamp to extrapolate rather than requiring a host display timer.

Snapshots also include `activitySurfaces: ["desktop", "lockScreen"]` and `presentationAllowed`, the current manifest/session/media-request gate. If `activitySurfaces` is missing, assume desktop support only. Check that it contains `lockScreen` before publishing locked content, because older v1 hosts ignore unknown activity fields. Initial load sends a snapshot, then establishes awake/session state before the lock event. On unlock, the event arrives while your native region is still available, before the secure surface is removed and a denied snapshot is delivered. A provider can capture its own region geometry for an independent exit animation; no guessed notch coordinates are supplied.

| Command | Value | Behavior |
| --- | --- | --- |
| `activities.changed` | ignored | Reconcile the extension's current activity snapshot |
| `tabs.changed` | ignored | Reconcile the extension's current tab metadata and membership |
| `media.toggle` | ignored | Toggle playback |
| `media.next` / `media.previous` | ignored | Change track |
| `media.favorite` | ignored | Toggle favorite when supported |
| `media.seek` | seconds | Seek within track bounds |
| `presentation.active` | 0 or 1 | Suspend/resume routine media snapshots |
| `presentation.artwork` | 0 or 1 | Opt out/in to artwork serialization |

## Live activity publication

With `liveActivities` declared, export:

```c
const char *bn_extension_activities_v1(void *instance);
void *bn_extension_activity_view_v1(
    void *instance, const char *activity_id, int32_t region,
    const char *display_id);
```

The first returns a borrowed, null-terminated UTF-8 snapshot, valid until the next extension ABI call. The host copies at most 65,536 bytes:

```json
{"activities":[{
  "id":"timer-42",
  "label":"Focus timer",
  "relevance":"active",
  "expiresAt":1800000000,
  "displays":["optional-display-uuid"]
}]}
```

Omit `expiresAt` for a persistent activity and `displays` for all eligible displays. `relevance` is `passive`, `active` (default), or `timeSensitive`; the host maps these below system notifications and reserves system interrupts for the app. Each snapshot contains at most 16 unique local IDs; IDs are 1–100 ASCII letters/digits/dots/underscores/hyphens, starting with a letter or digit. Labels are required and bounded to 256 UTF-8 bytes.

Optional `surface` is `desktop` (default) or `lockScreen`. A lock-screen activity renders only in the host's separate, noninteractive secure top-notch window. “Show notch on lock screen” (default off) gates the entire app-drawn top notch, including eligible lock-screen activities; it does not change the physical camera cutout or standalone widget enablement. With the preference on, eligible activity content takes precedence; an empty surface shows a decorative, noninteractive lock icon outside the camera clearance. Desktop activities and the opened workspace never appear there. Hiding the top host does not unregister activities, restart their lifetimes or destroy plugin state.

The top host requires a locked, awake, active session. Transitions run per display, close then open:

- **Lock:** an open desktop notch first closes, with its input already withdrawn; a closed or missing one is removed at once. The top host then mounts unseen, measures its final layout, appears at the closed notch shape and expands its sides.
- **Unlock:** session state becomes unlocked immediately, so publishers are never delayed by the animation. The top host retracts its sides to the closed shape and closes. Only then is the desktop notch recreated, and its activity sides expand from the same closed shape.

Only the side allocation animates; activity content keeps its size and the camera clearance stays fixed. Reduce Motion and the preference being off skip these animations. Sleep, session inactivity, display changes, a rapid relock and cleanup cancel them immediately. Ordinary reconciliation never replays the entrance.

While retracting on unlock, the top host keeps rendering the activity it already showed. It does not construct new content or select a different activity. It closes immediately if the publisher ends the activity, changes its surface or displays, lets it expire, or is removed.

Standalone widgets retain their separate entrance/exit animations and authorized built-in music interaction. Lock handling preserves extension/session callbacks → desktop retirement → secure hosting; unlock preserves extension callbacks while secure content exists → secure retirement → desktop restoration. No desktop ContentView is delegated into the secure context, and these separate windows do not promise a seamless desktop-to-lock morph: the lock event arrives after the system has locked, and the OS may hide the desktop notch before its close is visible. Physical SkyLight, animation and input behavior remains manually unverified.

Publishers decide which content is suitable for a locked Mac. Ordinary activities remain registered through lock transitions and retain their desktop selection.

The verified manifest ID supplies the namespace. A bundle cannot claim another provider's namespace through this publication API. Keep the local ID stable while updating progress. Remove it from the next snapshot to end it; return `{"activities":[]}` to withdraw everything. Notify with `activities.changed` whenever descriptors or membership change. Invalid snapshots withdraw that provider's activities and report an error without clearing other providers.

For each selected activity, `activity_view` receives region `0` (leading) or `1` (trailing) and an optional display UUID. Return a **new, +1 retained NSViewController for every call**; the host takes ownership. Return null for an empty region. Never reuse one controller across multiple displays. SwiftUI authors can return an `NSHostingController`; AppKit views work too. Set a finite `preferredContentSize` or intrinsic/fitting size and let the host bound it. Do not add camera spacers or outer notch padding.

Existing controllers observe your own model as payload changes. They must retain the state needed to render independently of the extension instance because SwiftUI may finish a removal transition after `destroy` returns. Avoid continuous polling for static content, honor Reduced Motion in your own animation, and stop resource work during lifecycle teardown.

The host handles camera clearance, width animation, display eligibility, selection, interruption, and resumption. See [live-activities.md](live-activities.md) for that contract. This API covers collapsed two-region activities on explicitly supported surfaces. Independent extension overlays remain owned and cleaned up by their publisher; the host does not provide a general lock-screen window API. Opting out of media snapshots with `presentation.active` does not withdraw live activities; membership follows the activity snapshot and extension lifecycle.

## Independent lower sneak peeks

**Implemented through Stage7's example and automated checks; physical UI validation remains pending.** The host advertises `sneakPeekVersion:1`, reconciles publications into `LowerSneakPeekStore.shared`, and mounts bounded native lower content. Built-in music/OSD use the same lower ownership lane, retaining their controls and timers. `bash examples/peek-runtime/smoke.sh` exercises the real runtime, exact-publication manager authorization and native clipping and direct button/slider action dispatch (not pointer input) with isolated preferences and simulated display eligibility. Package tests cover offscreen sizing, identity, cleanup and spatial input exclusion, including continuous lower-to-upper drag targeting. The [standalone Focus Timer](../examples/live-activity-extension/README.md#try-the-independent-lower-peek-no-25-minute-wait) now demonstrates publication, live model updates, replacement and explicit extension-timed withdrawal using its existing controls. **End** immediately publishes “Focus finished” with no upper Focus activity. Its README includes build/install commands and the outstanding physical-display/manual checklist; no physical UI validation is claimed.

Stage4 host policy inputs are actual hosted desktop display UUIDs (visible, nonzero-alpha ordinary windows in the current display mode), not all `NSScreen` displays. Cleanup/recreation/reposition notifications read final hosts on the next main-queue turn, avoiding false departures during incidental window replacement. Stage4 itself adds no `close()` or notch-state withdrawal hook. Fullscreen suppression matches the effective closed-notch gate used by `BoringViewModel`: detection enabled (`hideNotchOption != never`) and the detector's per-display status, including its now-playing-only filtering. Stage5 now shares lower ownership with built-ins, gates their lower rendering and hover behavior against the current slot, and consumes a display's presentation on genuine open-to-closed transitions (not incidental closes). Raw built-in inline/header state and built-in timers remain independent. Stage6 mounts native views only after checking the exact accepted owner, runtime generation, sequence, local ID and complete live snapshot (including targets); pending higher-sequence or retargeted snapshots cannot bypass deferred reconciliation.

Eligibility transitions drain the latest snapshot under the previous policy before relaxing it, then clear newly ineligible owned targets. Requests pending while unavailable/suppressed/unhosted are therefore consumed rather than replayed. A host transition is conservative: a pending publication is resolved against the pre-transition hosted set; added/reconnected hosts need a higher-sequence republication. The per-extension fullscreen preference is persisted by manifest ID, defaults off, and is shown even without an extension settings controller (also while disabled). It is independent of `presentation.active`, which remains only a media-update opt-out.

The `sneakPeeks` capability is independent of `liveActivities` and `tabs`. It supplies the below-notch presentation, not a third activity region, mirrored-notification queue, or expanded workspace. An extension may provide peeks without publishing any activity. Pairing an activity with a peek is extension behavior; withdrawing one does not automatically withdraw the other.

Declare `"sneakPeeks"` in manifest capabilities and export:

```c
const char *bn_extension_sneak_peek_v1(void *instance);
void *bn_extension_sneak_peek_view_v1(
    void *instance, const char *peek_id, const char *context_json);
```

Supporting hosts advertise `"sneakPeekVersion":1` in update JSON. Check this before using the capability: older v1 hosts accept unknown capabilities but do not provide this functionality. Both exports are required when declaring the capability on a supporting host. Existing bundles need no changes.

### Publication and withdrawal

The snapshot is a separate JSON contribution, not a field inside an activity:

```json
{"sequence":1,"sneakPeek":{"id":"agent-finished","displays":["display-uuid"]}}
```

Notify with `command(context, "sneakPeeks.changed", 0)`. As with activities/tabs, the host defers and coalesces notifications; only the latest snapshot is accepted. This is not a lossless event queue. The snapshot follows the same borrowed-pointer, main-thread and 65,536-byte rules as activities. Null pointers or malformed snapshots withdraw only this provider's current peeks and report an error.

Each runtime publishes at most one peek, optionally targeting multiple displays. IDs use the existing activity local-ID grammar and 100-byte limit. Display arrays use the existing 32-entry/128-byte-per-ID limits. Omitting `displays` targets currently hosted eligible displays; an empty array targets none. Connecting or creating a window later does not replay the publication.

`sequence` is an integer from 0 through 9,007,199,254,740,991, scoped to the runtime instance. Return `{"sequence":0,"sneakPeek":null}` initially. A nonempty publication must use a strictly higher sequence than any previously consumed sequence. Increase it even when deliberately showing the same content ID again.

- A higher sequence replaces the provider's previous publication and the current peek on each target display. Previous targets no longer included are cleared only if this provider still owns them.
- Same-sequence rereads do not show content again, reclaim a replaced slot, or change the ID/targets. Update the existing observable model or AppKit view directly for live content.
- Lower sequences are stale and ignored.
- Withdraw by returning `{"sequence":1,"sneakPeek":null}` at the current or a higher sequence, then notifying. A withdrawn or host-dismissed sequence cannot show again; intentional republication needs a higher sequence.

There is **no host-default duration, automatic expiry, or extension-peek enable toggle**. The extension owns publication and timing, including scheduling its own withdrawal. Playback-specific sneak-peek preferences remain music-only; existing OSD preferences remain unchanged. The host provides one active lower slot per display, shared with built-ins. Last accepted publication wins with no priority field, queue, cycling or restoration. Withdrawing A cannot remove B after B replaced A. Withdrawing B leaves the slot empty, not A.

Disable/uninstall/runtime teardown clears only the runtime's owned slots before destruction. Built-in peeks retain their existing timed behavior, but stale timers cannot dismiss newer extension content. The upper activity selector retains its independent priorities and fallback behavior.

The Focus Timer example returns sequence zero/null on create and waits for support
advertisement and a control action before publishing. Start/Pause/Resume/End use a
stable `focus-summary` ID and a higher sequence each time. Its native row observes
the shared timer model without changing membership/sequence on each tick. Each
publication cancels/replaces an extension-owned eight-second task; firing that task
withdraws at the current sequence. Destroy cancels the task and ticker and detaches
host callbacks. The standalone smoke drives the scheduled withdrawal action with a
deterministic manual-clock fixture seam, not elapsed-time sleeps/polling. A burst
of control actions may coalesce to only the final snapshot. Neither timer firing,
re-enabling the extension, nor eligibility returning restores an older publication.

### Native content and presentation

The factory receives the local ID and borrowed context JSON:

```json
{"displayID":"display-uuid","contentSize":{"width":200,"height":28}}
```

Dimensions are examples, not constants. The host derives finite bounds from the built-in lower-peek layout, owns outer padding/animation, and clips native content. The current one-row policy uses the existing OSD icon's 15-point row, 4/8-point side insets and 10-point bottom padding. Content width follows the current closed upper width (including selected-activity expansion), capped within the existing 640-point window after outer padding, never extension preferred size. Offscreen baseline measurements at upper widths 160/300/600 found total heights of 59 points for music and 65 for OSD with a 32-point upper region: the existing ideal GeometryReader/music row is 9 points, OSD is 15, with the existing stack spacing and bottom inset. Built-ins keep those implicit heights; the native boundary deliberately uses the larger existing one-row OSD budget, not a tab viewport. Preferred/intrinsic size cannot resize the notch. Return a fresh **+1 retained NSViewController per mount/display**, or null for no content on that display. A null result never restores older content. Use an `NSHostingController` or AppKit controller; retain model state independently of the extension instance through removal transitions. Publication, display or bounds changes may remount content; ordinary live updates do not.

Mouse controls such as buttons and sliders may receive input inside the bounds. The peek API does not add tab keyboard-focus or popover keep-open machinery. Mounting and passive updates must not activate the application.

Presentation policies:

- Desktop lower content only, while the notch is closed. No lock-screen sneak peeks.
- Active peeks block hover-to-open, preserving current behavior. Clicking/gesturing can still open the notch: opening hides the lower content, and closing consumes the presentation. An incidental close/reposition while already closed does not withdraw an extension's publication.
- Lock, sleep or inactive session clears content; requests while unavailable are consumed without replay. Wake/unlock requires a new higher-sequence publication.
- Removed/non-hosted display targets are cleared; reconnecting requires republication.
- A host-owned **Show sneak peeks in fullscreen** toggle appears in each peek-capable extension's settings section, default off. With it off, respect closed-notch fullscreen suppression; suppressed presentations are consumed, not replayed later. Enabling it permits fullscreen presentation only where a hosted display is otherwise eligible.

## Native tabs

Declare `"capabilities":["tabs"]` for tabs alone, or `["liveActivities","tabs"]` for both. Publish tab metadata and supply a view factory:

```c
const char *bn_extension_tabs_v1(void *instance);
void *bn_extension_tab_view_v2(void *instance, const char *tab_id,
                              const char *context_json);
// Optional regular-layout compatibility for hosts predating v2:
void *bn_extension_tab_view_v1(void *instance, const char *tab_id,
                              const char *display_id);
```

The snapshot uses the same main-thread, borrowed-pointer, and 65,536-byte rules as activity publication:

```json
{"tabs":[{"id":"focus","title":"Focus","symbol":"timer","presentations":["regular","compact"]}]}
```

Each provider may register up to eight tabs with unique local IDs using the activity ID grammar. Titles are nonblank, contain no control characters, and occupy at most 64 UTF-8 bytes. `symbol` is an SF Symbol name of at most 128 bytes; the host supplies a puzzle-piece fallback when the symbol is unavailable. The signed bundle ID namespaces each tab, so two developers can both use a local `focus` ID. Keep IDs stable while updating titles or icons.

An optional `iconPNG` field supplies a publisher icon as a base64 string of at most 16,384 UTF-8 bytes. It must encode one complete static PNG, from 1 × 1 through 128 × 128 pixels; APNG, other formats, trailing data, URLs, and data-URL prefixes are unsupported. Provide an alpha-mask glyph: the host renders it as a template, tinting it for selection and appearance in both the strip and overflow menu. Keep `symbol` as a fallback for older hosts. Missing or invalid custom artwork falls back to that symbol without removing the tab. The host caches decoded artwork across unchanged publications and title changes; updating an icon keeps mounted content identity. The complete tab snapshot still has a 65,536-byte limit, including base64 artwork.

`presentations` is an explicit, nonempty list containing `"regular"`, `"compact"`, or both, without duplicates. Omit it for the backward-compatible `["regular"]` behavior. A compact tab must declare `"compact"` **and** export `tab_view_v2`; the host never squeezes a regular-only extension into compact mode. Declaring compact without providing v2 leaves the tab hidden in compact mode while any valid regular presentation remains usable. A v2-only bundle works with current hosts; retain v1 when supporting older hosts, which ignore the new metadata and request regular content through v1.

Call `tabs.changed` after metadata or membership changes. The host reconciles after the ABI call returns and preserves mounted content identity when only metadata changes. Return `{"tabs":[]}` to withdraw tabs. Removing, disabling, uninstalling, or replacing the selected tab's provider returns selection to Home. Registering a tab never steals selection. Tabs appear beside Home and Shelf, with scrolling and an overflow menu for large collections. In compact mode, the same switcher floats below the opened notch and offers only tabs supporting compact presentation. Selecting compact mode while a regular-only tab is active returns to Home. The detached strip and its gap belong to the notch's hover region, so moving between content and tabs keeps it open. Extension tabs never appear on the lock screen.

The v2 factory receives borrowed JSON describing **this mount**, including the actual available content size in macOS points:

```json
{"presentation":"compact","displayID":null,"contentSize":{"width":336,"height":132}}
```

`presentation` is `"regular"` or `"compact"`. `displayID` is a display UUID string or null. Decode the context during the call, validate finite dimensions, and ignore unknown keys. The dimensions above illustrate the current compact viewport; they are not an ABI promise. Render inside the supplied bounds for the requested mode. If v2 exists, the host prefers it for both modes; a null v2 result displays unavailable content and never calls v1 as a fallback. A bundle exporting only v1 supports regular mode only.

For every `tab_view` call, return a **fresh, +1 retained NSViewController** or null for unavailable content. The host takes ownership and mounts only selected tab content, separately per display. It provides finite content bounds clear of the physical notch and clips to them; preferred size cannot resize the whole notch. Inside that area the extension owns its entire layout: buttons, text input, charts, progress, lists, and other native controls. Use an `NSHostingController` for SwiftUI or an AppKit controller. No host-defined widget schema is required.

Each declared presentation needs an intentional layout. A regular view can place detail and controls side by side; a compact view can prioritize a summary and arrange its controls below. Share model state and reusable controls between them. Do not add camera spacers or host chrome, depend on oversized preferred/intrinsic sizes, or scale a desktop layout down to fit. Use scrolling within the supplied viewport when content needs it. The tab API does not offer window creation, host resizing, or control over other tabs. These are hosting rules, not a sandbox: signed native code still runs inside the host process.

Update your observable model or AppKit views directly on the main thread to change live content. Do not republish tab descriptors for every progress tick or recreate controllers for content changes. Use native appear/disappear lifecycle to suspend hidden UI work. Switching tabs, changing presentation or content bounds, or closing the notch remounts/unmounts the controller; keep durable navigation and feature state in your plugin model so a new controller can restore it. Controllers must retain the state they need through removal transitions; destroy must silence commands, cancel work, and leave surviving views inert.

While a native tab is shown, its controls receive scrolling and drag/drop instead of the host's whole-notch pan/drop handlers. The panel becomes eligible for keyboard input when a control such as a text field requests focus; mounting a tab does not take focus from another app. Visible child windows, including native SwiftUI/AppKit popovers, and active text editing in the mounted tab keep the notch open when the pointer leaves. Native navigation controls also retain the notch while they are the key panel's first responder and declare both `acceptsFirstResponder` and `needsPanelToBecomeKey`; moving from search to results preserves the keyboard interaction. Unmounting releases input eligibility and any owned field editor, and dismisses the tab's owned presentations.

The notch is a nonactivating panel. For an explicit user action that opens a keyboard composer, activate `NSApplication.shared` before presenting a transient popover, wait for activation if necessary, then make the editor's attached window key and request focus in the control. Wait until that specific window is visible and cancel a pending focus request if the view detaches. Activating after presentation can cause AppKit to dismiss the existing popover; a SwiftUI focus binding alone does not activate the application or make its window key. Keep mounting, live model updates, and passive content presentation free of activation calls.

The separately compiled [Focus Timer example](../examples/live-activity-extension) supplies a live activity and separate regular/compact native tab layouts backed by one extension-owned model. Its smoke tests load the signed bundle, verify context delivery and shared live updates in both layouts, and install/disable/update/uninstall it through the real host manager. The example also opts out of media snapshots without withdrawing either contribution.
