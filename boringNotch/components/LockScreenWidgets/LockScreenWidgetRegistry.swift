// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import Combine

/// Native and extension providers share the same validated catalogue and factory seam.
@MainActor
protocol LockScreenWidgetProvider: AnyObject {
    func lockScreenWidgetController(id: String, context: LockScreenWidgetContext,
                                    expected: LockScreenWidgetDescriptor) -> NSViewController?
}

enum LockScreenWidgetProvenance: String {
    case builtIn, `extension`
}

struct LockScreenWidgetOffering: Identifiable, Equatable {
    var provenance: LockScreenWidgetProvenance = .builtIn
    let id: LockScreenWidgetIdentity
    let descriptor: LockScreenWidgetDescriptor
    let generations: [String: UUID]
}

struct LockScreenWidgetMountID: Hashable {
    let widget: LockScreenWidgetIdentity
    let generation: UUID
    let context: LockScreenWidgetContext
    var allowsSecureMouseButtons: Bool = false
}

@MainActor
final class LockScreenWidgetRegistry: ObservableObject {
    static let shared = LockScreenWidgetRegistry()
    @Published private(set) var offerings: [LockScreenWidgetOffering] = []

    private struct Entry {
        let provenance: LockScreenWidgetProvenance
        let allowsSecureMouseButtons: Bool
        let descriptor: LockScreenWidgetDescriptor
        let source: any LockScreenWidgetProvider
        let variants: [String: UUID]
    }
    private struct Mount {
        let identity: LockScreenWidgetMountID
        weak var container: LockScreenWidgetContainer?
    }
    private var entries: [LockScreenWidgetIdentity: Entry] = [:]
    private var mounts: [Mount] = []

    func replace(providerID: String, snapshot: LockScreenWidgetSnapshot,
                 source: any LockScreenWidgetProvider, provenance: LockScreenWidgetProvenance = .builtIn,
                 allowsSecureMouseButtons: Bool = false) {
        // Host-only registration metadata, never a provider manifest/context capability.
        let mouseButtons = provenance == .builtIn && allowsSecureMouseButtons
        guard !providerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (try? snapshot.validate()) != nil else {
            remove(providerID: providerID)
            return
        }
        var next = entries.filter { $0.key.providerID != providerID }
        for descriptor in snapshot.lockScreenWidgets {
            let id = LockScreenWidgetIdentity(providerID: providerID, widgetID: descriptor.id)
            let old = entries[id]
            var variants: [String: UUID] = [:]
            for variant in descriptor.variants {
                let previous = old?.descriptor.variants.first { $0.id == variant.id }
                // Titles are metadata, not native layout identity.
                let unchanged = old?.source === source && previous?.width == variant.width
                    && previous?.height == variant.height
                    && old?.allowsSecureMouseButtons == mouseButtons
                    && old?.provenance == provenance
                variants[variant.id] = unchanged ? old?.variants[variant.id] ?? UUID() : UUID()
            }
            next[id] = Entry(provenance: provenance, allowsSecureMouseButtons: mouseButtons,
                             descriptor: descriptor, source: source, variants: variants)
        }
        entries = next
        detachInvalidMounts()
        publish()
    }

    /// Synchronously detach native UI before the caller destroys its runtime.
    /// Saved configuration is deliberately not owned or modified by this registry.
    func remove(providerID: String) {
        entries = entries.filter { $0.key.providerID != providerID }
        detachInvalidMounts()
        publish()
    }

    func mountIdentity(for id: LockScreenWidgetIdentity,
                       context: LockScreenWidgetContext) -> LockScreenWidgetMountID? {
        guard let entry = entries[id],
              let variant = entry.descriptor.variants.first(where: { $0.id == context.variantID }),
              (try? context.validate(for: variant)) != nil,
              let generation = entry.variants[variant.id] else { return nil }
        return LockScreenWidgetMountID(widget: id, generation: generation, context: context,
                                       allowsSecureMouseButtons: context.purpose == .lockScreen && entry.allowsSecureMouseButtons)
    }

    func mount(_ identity: LockScreenWidgetMountID) -> LockScreenWidgetContainer {
        let container = LockScreenWidgetContainer(size: identity.context.contentSize,
                                                  preview: identity.context.purpose == .preview)
        guard mountIdentity(for: identity.widget, context: identity.context) == identity,
              let entry = entries[identity.widget] else { return container }
        let controller = entry.source.lockScreenWidgetController(id: identity.widget.widgetID,
                                                                 context: identity.context,
                                                                 expected: entry.descriptor)
        // A cooperative factory can synchronously withdraw or replace its publication.
        guard mountIdentity(for: identity.widget, context: identity.context) == identity else { return container }
        // Track the pending owner before loading or inserting provider-native UI.
        mounts.removeAll { $0.container == nil }
        mounts.append(Mount(identity: identity, container: container))
        container.authorizeMouseButtons(identity.allowsSecureMouseButtons)
        container.install(controller)
        if mountIdentity(for: identity.widget, context: identity.context) != identity {
            container.unmount()
        }
        return container
    }

    private func detachInvalidMounts() {
        // Do not hold an inout access to mounts across native teardown callbacks.
        let invalid = mounts.filter {
            mountIdentity(for: $0.identity.widget, context: $0.identity.context) != $0.identity
        }
        mounts.removeAll { mount in
            mount.container == nil || invalid.contains { $0.container === mount.container }
        }
        for mount in invalid { mount.container?.unmount() }
    }

    private func publish() {
        let next = entries.map {
            LockScreenWidgetOffering(provenance: $0.value.provenance, id: $0.key,
                                     descriptor: $0.value.descriptor, generations: $0.value.variants)
        }
            .sorted { ($0.id.providerID, $0.id.widgetID) < ($1.id.providerID, $1.id.widgetID) }
        if offerings != next { offerings = next }
    }
}
