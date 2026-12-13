// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Boring Notch extension ABI v1. All entry points and callbacks are main-thread
 * only. This header does not depend on the app's Swift module or compiler ABI.
 * Context belongs to the host: return it unchanged and never dereference it.
 * Stop callbacks, tasks and windows before destroy returns. Swift/AppKit view
 * state may outlive the instance during UI teardown; it must remain safe then.
 */
typedef void (*BNExtensionCommand)(void *context, const char *command, double value);

/* Required exports. The instance pointer belongs to the extension. */
void *bn_extension_create_v1(void *context, BNExtensionCommand command);
void bn_extension_destroy_v1(void *instance);
/* JSON bytes are borrowed for this call only. Unknown fields must be ignored.
 * activitySurfaces advertises the supported native surfaces, currently
 * ["desktop","lockScreen"]. If absent, assume desktop only. Check support
 * before publishing lockScreen content: older v1 hosts ignore unknown fields.
 * presentationAllowed reports the routine snapshot lifecycle gate; it does not
 * remove registered live activities.
 */
void bn_extension_update_v1(void *instance, const uint8_t *json, intptr_t byte_count);
void bn_extension_event_v1(void *instance, const char *event);
/* Borrowed NSViewController pointer, valid until destroy. Host retains it while
 * displayed. NULL is permitted when there is no settings UI. */
void *bn_extension_settings_v1(void *instance);

/* Required when manifest capabilities includes "liveActivities".
 * Borrowed, NUL-terminated UTF-8 JSON, at most 65,536 bytes excluding the NUL.
 * Host copies it before the next extension call. Return {"activities":[]} to
 * withdraw all activities; NULL is an invalid snapshot.
 *
 * {"activities":[{"id":"focus-1","label":"Focus timer",
 *   "relevance":"active","expiresAt":1790684100,"displays":["display-uuid"]}]}
 *
 * At most 16 activities. IDs are unique local IDs matching
 * [A-Za-z0-9][A-Za-z0-9._-]*, at most 100 UTF-8 bytes. The host namespaces IDs
 * with the signed manifest identity. Labels are nonempty, at most 256 bytes.
 * Optional relevance is passive, active (default), or timeSensitive; the host
 * maps it to bounded priorities. Extensions cannot claim system interruption.
 * Optional expiresAt is finite UNIX time in seconds. Optional displays is at
 * most 32 nonempty display IDs, each at most 128 bytes; omit for all displays.
 * An empty displays array means no eligible displays.
 * Optional surface is "desktop" (default) or "lockScreen". Desktop content is
 * never promoted to the secure locked window. Lock-screen regions are
 * noninteractive and hidden while asleep or the session is inactive. Publish
 * only content intended to be visible on a locked Mac.
 *
 * Publish a change by command(context, "activities.changed", 0). The host
 * reconciles on its next main runloop turn. Keep an ID stable for content
 * updates; issue a new ID for a new activity. Updating an existing observable
 * view model does not require recreating controllers.
 */
const char *bn_extension_activities_v1(void *instance);

enum BNExtensionActivityRegion {
    BN_EXTENSION_ACTIVITY_LEADING = 0,
    BN_EXTENSION_ACTIVITY_TRAILING = 1
};

/* Return a NEW +1 retained NSViewController for every call, including calls for
 * the same activity on different displays. Host consumes that retain. NULL
 * means an empty region. activity_id/display_id strings are borrowed for this
 * call only; display_id may be NULL. Controllers may be NSHostingController
 * instances and should retain their observable state independently of instance.
 * Use preferredContentSize for an ideal content size. The host owns camera safe
 * space, side margins, width limits and animations; supply only side content.
 */
void *bn_extension_activity_view_v1(void *instance, const char *activity_id,
                                   int32_t region, const char *display_id);

/* Independent lower sneak peeks: the host implements native mounting,
 * shared built-in ownership, eligibility and fullscreen settings.
 * Required when manifest capabilities includes "sneakPeeks". Independent of
 * liveActivities and tabs; never use activity region 2 for this content.
 * Hosts implementing this contract advertise sneakPeekVersion: 1 in update
 * JSON. Missing advertisement means unsupported, including on older v1 hosts.
 *
 * Borrowed NUL-terminated UTF-8 JSON, at most 65,536 bytes excluding NUL.
 * Host copies before its next extension call. NULL is an invalid snapshot.
 *
 * {"sequence":1,"sneakPeek":{"id":"agent-finished","displays":["display-uuid"]}}
 * {"sequence":1,"sneakPeek":null}
 *
 * One publication per provider. sequence is an integer in 0...9007199254740991,
 * scoped to the runtime instance. Zero is for the initial empty snapshot only.
 * Every nonempty new publication requires a strictly increasing sequence.
 * IDs follow the activity local-ID grammar/limit. Optional displays follows
 * the activity count/string limits; omit for currently hosted eligible displays.
 * An empty array targets none. No duration, expiresAt, priority or surface.
 *
 * Notify with command(context, "sneakPeeks.changed", 0). Host defers/coalesces
 * reconciliation; only the latest snapshot is accepted, not every callback.
 * Higher sequence replaces this provider's previous publication and competing
 * peeks on its target displays. Same-sequence rereads never replay a displaced,
 * withdrawn or host-dismissed peek, or change its ID/targets. Lower sequences
 * are stale. Update live content through the controller's own observable state.
 * To withdraw, return sneakPeek:null at the current or a higher sequence and
 * notify. Withdrawal clears only this runtime's owned presentation; it cannot
 * remove a newer provider's content. A withdrawn sequence cannot reactivate.
 *
 * No host timeout: extension code owns timing and explicit withdrawal. One
 * active lower peek per display, shared with built-ins, latest acceptance wins.
 * No queue, cycling, precedence or restoration of overwritten content. Invalid
 * snapshots withdraw only this provider's current peeks. Disable/destroy clears
 * ownership before instance teardown; callbacks after destroy are forbidden.
 *
 * Desktop closed-notch only. An active peek blocks hover-to-open; clicking or
 * gesturing can still open. Opening hides the content; closing consumes it.
 * Incidental close/reposition while already closed is not an unpublish request.
 * Lock/sleep/session inactivity clears peeks and consumes unavailable requests.
 * Disconnected/non-hosted targets are cleared. No automatic replay on wake,
 * unlock, display reconnect, or fullscreen becoming eligible: publish a higher
 * sequence. Playback-specific preferences do not gate extension peeks.
 * A host per-extension fullscreen toggle defaults off; unless enabled, respect
 * closed-notch fullscreen suppression and consume suppressed requests.
 */
const char *bn_extension_sneak_peek_v1(void *instance);

/* Native lower-peek factory.
 * NEW +1 retained NSViewController for each
 * mount/display. Host consumes that retain. NULL means no content on that
 * display; it does not restore an older peek. Strings are borrowed for this
 * call only. Controllers retain their model independently of instance and must
 * remain safe/inert through removal/destroy transitions.
 *
 * {"displayID":"display-uuid","contentSize":{"width":200,"height":28}}
 *
 * displayID is a display UUID string or null, following tab context conventions.
 * Dimensions above are illustrative, not ABI constants. Host supplies finite
 * positive macOS-point bounds derived from built-in lower-peek layout, clips
 * content and owns outer padding/transitions. Preferred size cannot resize the
 * notch. Host may remount on bounds/display/publication changes; ordinary live
 * updates do not remount. Keep durable state in the extension model.
 * Native mouse controls are supported within bounds. This is not the tab
 * keyboard-focus, popover keep-open, or window-resizing API.
 */
void *bn_extension_sneak_peek_view_v1(void *instance, const char *peek_id,
                                    const char *context_json);

/* Required when manifest capabilities includes "tabs". Tabs are independent of
 * liveActivities; a bundle can provide either capability or both.
 * Borrowed NUL-terminated UTF-8 JSON, at most 65,536 bytes. Same lifetime and
 * main-thread rules as activities_v1. Return {"tabs":[]} to withdraw all tabs.
 *
 * {"tabs":[{"id":"focus","title":"Focus","symbol":"timer",
 *   "presentations":["regular","compact"]}]}
 *
 * At most 8 tabs per provider. IDs follow the activity local-ID grammar.
 * title is nonblank and at most 64 UTF-8 bytes. symbol is an SF Symbol name at
 * most 128 UTF-8 bytes; unavailable symbols render a host fallback icon.
 * Optional iconPNG is base64-encoded static PNG artwork, at most 16,384 UTF-8
 * bytes encoded and 128x128 pixels (both dimensions must be positive). Exactly
 * one complete PNG is allowed: no APNG, trailing data, URLs or data-URL prefix.
 * The host renders its alpha mask as a template in the tab strip and overflow,
 * tinting it for selection/appearance. Keep symbol for older-host compatibility.
 * Missing, malformed, oversized or unsupported artwork falls back to symbol
 * without removing the tab. Decoded icons are cached; icon metadata changes
 * preserve mounted controller identity. The entire snapshot still fits 65,536
 * bytes, including base64 artwork. No binary ABI version change is needed.
 * Optional presentations is a nonempty, unique array of "regular"/"compact".
 * Omitting it means ["regular"], preserving existing bundles. Compact support
 * requires both explicit declaration and tab_view_v2 below; it is never inferred
 * from a preferred size or supplied by scaling a regular controller. The host
 * hides unsupported tabs in the current presentation and falls back to Home if
 * the selected tab becomes unavailable. Tabs never appear on the lock screen.
 * The signed manifest ID supplies the namespace. Keep IDs stable across title
 * and icon changes. command(context, "tabs.changed", 0) requests reconciliation
 * on the next main runloop turn. Registration never steals the selected tab.
 */
const char *bn_extension_tabs_v1(void *instance);

/* NEW +1 retained NSViewController for every request/display. NULL produces an
 * unavailable-content placeholder. The host consumes the retain and owns tab
 * chrome, navigation, and available bounds. The extension owns the complete
 * native content layout, controls, state, and live updates. Views may use AppKit
 * or SwiftUI and must remain safe through removal/destroy transitions. The host
 * mounts selected content only; use native visibility lifecycle to suspend work.
 * This legacy factory supplies REGULAR desktop content only. It remains useful
 * for bundles supporting hosts predating tab_view_v2. A new host prefers v2 when
 * present and does not fall back to v1 after a v2 NULL result. Export at least
 * one of tab_view_v1 or tab_view_v2 when declaring the tabs capability.
 * No host Swift module, extension source, or static linking is required.
 */
void *bn_extension_tab_view_v1(void *instance, const char *tab_id,
                              const char *display_id);

/* Optional context-aware factory, REQUIRED to opt in to compact tabs. Same
 * main-thread and NEW +1 controller ownership rules as tab_view_v1. context_json
 * is borrowed NUL-terminated UTF-8 JSON; copy/decode during this call and ignore
 * unknown fields. NULL means unavailable content, not a request for v1 fallback.
 *
 * {"presentation":"compact","displayID":null,
 *  "contentSize":{"width":336,"height":132}}
 *
 * presentation is "regular" or "compact"; displayID is a string or null.
 * contentSize supplies the actual finite content bounds in macOS points. Decode
 * and validate these values. The dimensions above are an example, not a fixed
 * ABI constant. Author intentional layouts for every declared presentation.
 * Both may share one observable model; returning a controller for another mode
 * or scaling the regular UI is not a compact implementation.
 *
 * Host-owned chrome and camera clearance sit outside these bounds. The host
 * clips the native view and ignores preferred size for tab sizing. This factory
 * has no API for resizing the notch or detaching content into another window.
 * It remounts content when presentation, display, or available bounds change;
 * ordinary metadata updates preserve the current controller. Retain navigation,
 * progress, and other durable state in the extension model across remounts.
 */
void *bn_extension_tab_view_v2(void *instance, const char *tab_id,
                              const char *context_json);

/* Standalone lock-screen widget publication (loaded and validated by host).
 * Separate from collapsed lock-screen activities, sneak peeks and tabs.
 * apiVersion remains 1. Supporting hosts advertise lockScreenWidgetVersion: 1
 * in update JSON; providers must check that advertisement before relying on
 * support. The current host implements native previews and internal secure
 * panels gated by lock/awake/active-session state and explicit activation after
 * desktop lock cleanup. External support remains UNADVERTISED; physical
 * lock-screen presentation, materials and input verification is incomplete.
 * Both publication and native view factory exports below are required when
 * manifest capabilities includes "lockScreenWidgets". These declarations alone
 * do not provide rendering support.
 *
 * Borrowed NUL-terminated UTF-8 JSON, at most 65,536 bytes excluding NUL.
 * Host copies before its next extension call. All calls are main-thread only.
 *
 * {"lockScreenWidgets":[{"id":"focus-timer","title":"Focus Timer",
 *   "variants":[{"id":"compact","title":"Compact",
 *     "width":220,"height":100}]}]}
 *
 * lockScreenWidgets is required and contains 0...4 widgets. Each widget requires
 * id, title and variants; variants contains 1...4 entries, even for a widget
 * with one size. Each variant requires id, title, width and height.
 * Widget and variant IDs match [A-Za-z0-9][A-Za-z0-9._-]* and are at most
 * 100 UTF-8 bytes. Widget IDs are unique within the provider; variant IDs are
 * unique within their widget. Keep IDs stable across title changes. The host
 * namespaces widget IDs with the provider identity.
 * Widget and variant titles are nonblank and at most 64 UTF-8 bytes.
 * Dimensions are finite numbers in AppKit points: 0 < width <= 480 and
 * 0 < height <= 280. Fractional points are allowed. Dimensions describe the
 * total footprint, including provider background and padding.
 * Unknown fields are ignored. Publication does not specify placement,
 * selected variant, display targeting, enabled state or user appearance;
 * these belong to the host.
 *
 * Validate the entire publication atomically. A valid snapshot replaces this
 * provider's accepted offerings. {"lockScreenWidgets":[]} intentionally
 * withdraws all offerings. NULL, malformed/oversized JSON, missing required
 * fields, duplicate IDs or invalid values reject the entire snapshot and
 * withdraw this provider's current offerings, with a validation diagnostic.
 * Never partially accept a snapshot or retain its previous catalogue after
 * rejection. Withdrawal/rejection does not delete saved placements. A later
 * valid publication restores offering availability.
 *
 * Notify changes with command(context, "lockScreenWidgets.changed", 0).
 * Host defers reconciliation until the current extension call returns and
 * coalesces notifications, reading the latest snapshot rather than every
 * intermediate publication. Host reads an initial snapshot when an enabled
 * provider becomes available; no command during create is needed or supported.
 * Only callbacks from the active instance's command context are authorized.
 * Pending work from old, disabled or destroyed instances must not change the
 * current catalogue.
 *
 * Disable/removal withdraws offerings; re-enable creates a fresh instance and
 * reads its current publication. Saved placements survive withdrawal, invalid
 * publication, disablement and removal. Their identity is provider ID + widget
 * ID; selected variant belongs to that placement. If a saved widget or selected
 * variant is missing, mark it unavailable in Settings and suppress its mount.
 * Never silently substitute another widget/variant. It becomes eligible again
 * if its saved identity returns, subject to presentation gates.
 * Unavailable offerings cannot supply new mounts. Detach provider-owned UI
 * before destroying its instance. Revocation synchronously detaches content and
 * closes active/retiring secure hosts. Ordinary unlock disables input immediately
 * and may briefly retain passive visuals for a host-owned fade; sleep, inactive
 * session and stop close hosts synchronously.
 */
const char *bn_extension_lock_screen_widgets_v1(void *instance);

/* Standalone lock-screen widget native factory (preview and internal secure host).
 * Main-thread only. Return a NEW +1 retained NSViewController for every request,
 * including separate previews and displays. Host consumes that retain using
 * takeRetainedValue(). Never share controllers across requests. SwiftUI content
 * can be supplied in an NSHostingController; do not return a SwiftUI View value
 * or a bare NSView pointer.
 *
 * widget_id identifies a currently published widget. context_json is borrowed,
 * NUL-terminated UTF-8 JSON; both strings are valid only for this call. Copy any
 * needed values. Decode/validate context and ignore unknown fields.
 *
 * {"variantID":"compact","purpose":"lockScreen","displayID":"display-uuid",
 *  "contentSize":{"width":220,"height":100},"appearance":{"material":"blur",
 *  "tint":{"red":0.2,"green":0.4,"blue":0.8,"alpha":0.3}}}
 *
 * All context fields are required. variantID identifies a currently published
 * variant of widget_id. purpose is "preview" or "lockScreen"; it is context,
 * not a security boundary. displayID is the target display UUID string, or null
 * for an unassigned preview; lockScreen requests have a target display UUID.
 * contentSize contains finite positive width/height matching that variant's
 * published total footprint in AppKit points. No position or preview scale is
 * supplied. A scaled preview still lays out at the full published dimensions.
 *
 * appearance is an object containing host-resolved user background preferences
 * for this mount, using the same schema for preview and lockScreen. It requires
 * material ("liquidGlass", "frostedGlass", "blur", "solid" or "clear") and
 * tint (red, green, blue and alpha). All tint values remain required, finite
 * numbers in 0...1; RGB uses sRGB. For glass/blur, alpha affects background
 * tint only, not material or content opacity. "solid" means a tint-only
 * background with no glass/blur and fixed effective tint alpha 0.95, ignoring
 * requested alpha. "clear" means no background at all (no material or tint),
 * ignoring tint without fading or hiding widget content. Requested preferences
 * retain their tint/alpha when switching materials; effective values are derived.
 * Optional liquidGlassVariant is an integer named preset: 5 (Tinted), 11 (Liquid),
 * or 19 (Soft). Missing/null means effective 11; reject unsupported/wrong-type
 * values, never clamp saved intent. Retain it across non-glass/fallback materials.
 * Legacy encoding omits an unset key. Configuration stays version 1; older hosts
 * may erase the optional field on resave. Corner treatment is provider-owned.
 * It is a snapshot: copy/decode during the factory call. No appearance update
 * callbacks or subscriptions are part of v1. Changed appearance context recreates
 * mounts through deliberate identity, including variant-only changes. Settings
 * uses the same native appearance context without a host glass wrapper.
 * A provider-side Swift helper constructs a composable background from this
 * data for .background {} or a ZStack. Helper use is optional; providers can
 * ignore appearance and supply their own styling. No SwiftUI value crosses the
 * C ABI, no host appearance accessor is required, and no mandatory host wrapper
 * is applied. The optional WidgetAppearance.swift source helper is compiled
 * into Swift providers; see docs/extensions.md for integration and mapping.
 * Pass decoded appearance.effectiveLiquidGlassVariant to its liquidGlassVariant
 * renderer argument to honor the host request. Generic renderer values 0...19
 * and default 11 remain source-compatible, independent of wire presets 5/11/19.
 * Old copied SDKs ignore the optional field: update the source and rebuild to
 * consume it. Providers may still ignore appearance. The
 * Atoll-derived Liquid renderer uses private variant/backdrop APIs with
 * compatibility risks; missing class uses blur, missing setter retains default
 * native glass. Other materials and pre-macOS 26 fallback remain unchanged.
 * The host resolves OS availability before supplying appearance,
 * falling back to "blur" when a requested glass treatment is unsupported.
 * Secure-window material behavior still requires physical verification;
 * OS availability alone
 * is insufficient.
 *
 * Provider creates the complete UI, including optional appearance-helper
 * composition, and owns layout, styling and live content updates. Host owns
 * mounting, placement, display targeting, bounds, clipping and presentation
 * eligibility. Preferred/intrinsic size cannot enlarge the footprint. Actual
 * extension lock-screen mounts remain passive; all previews are passive and
 * do not grant control over the host arrangement canvas. The built-in Now
 * Playing secure mouse-button exception is host-internal registration policy,
 * not an extension capability or context field, and grants no keyboard focus.
 *
 * NULL produces a host-owned unavailable placeholder in preview; on the lock
 * screen it suppresses that mount without an empty background panel. Keep the
 * saved placement and do not automatically fall back to another variant.
 *
 * Before presenting a mount with changed variant, purpose, target display or
 * dimensions, provider generation or appearance context, host must request a
 * fresh controller. NULL results retry only on deliberate remount, not layout
 * or frame-only refresh. Secure suppression tracks only the current eligible
 * identity; a new eligible lifecycle, generation or context permits retry.
 * Title-only changes must
 * preserve controller identity. Ordinary content updates use provider models
 * without republishing. Keep durable state outside the controller so recreation
 * does not lose it.
 * Controllers retain required models independently of instance and must remain
 * safe through removal/provider teardown, following the base ABI lifetime rules.
 */
void *bn_extension_lock_screen_widget_view_v1(void *instance, const char *widget_id,
                                            const char *context_json);

#ifdef __cplusplus
}
#endif
