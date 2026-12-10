// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import Combine
import Foundation

struct LockScreenWidgetDragPayload: Codable { let token: UUID }

/// Small transaction boundary for Settings. Registry and display facts are always
/// read again at commit time; neither a drag token nor a preview authorizes a mount.
@MainActor
final class LockScreenWidgetEditor: ObservableObject {
    @Published private(set) var configuration: LockScreenWidgetConfiguration?
    @Published private(set) var error: String?
    @Published private(set) var previewAppearance = LockScreenWidgetAppearance.default
    @Published var selection: LockScreenWidgetIdentity?
    @Published private(set) var hover: LockScreenWidgetPlacementResolution?

    let registry: LockScreenWidgetRegistry
    let policy = LockScreenWidgetGeometryPolicy.provisional
    let capabilities: LockScreenWidgetMaterialCapabilities
    private let load: () throws -> LockScreenWidgetConfiguration
    private let save: (LockScreenWidgetConfiguration) throws -> Void
    private let display: () -> LockScreenWidgetDisplay?
    private var appearanceTask: Task<Void, Never>?
    let pickerPositions = LockScreenWidgetPickerPositions()

    private struct Drag {
        let token: UUID
        let placement: LockScreenWidgetPlacement
        let original: LockScreenWidgetPlacement?
        let generation: UUID?
        // Pointer minus widget center, in display points (Y up). Local only, never payload/storage.
        let pointerOffset: CGSize
        var pendingDrop = false
    }
    private var drag: Drag?

    init(registry: LockScreenWidgetRegistry,
         capabilities: LockScreenWidgetMaterialCapabilities = .current,
         display: @escaping () -> LockScreenWidgetDisplay?,
         load: @escaping () throws -> LockScreenWidgetConfiguration,
         save: @escaping (LockScreenWidgetConfiguration) throws -> Void) {
        self.registry = registry
        self.capabilities = capabilities
        self.display = display
        self.load = load
        self.save = save
        reload()
    }

    func reload() {
        do {
            let value = try load()
            try value.validate()
            if configuration != value {
                configuration = value
                scheduleAppearance(value.requestedAppearance)
                cancelDrag()
            }
            error = nil
        } catch {
            loadFailed(error)
        }
    }

    private func loadFailed(_ error: Error) {
        configuration = nil
        cancelDrag()
        self.error = "Cannot load widget configuration: \(error.localizedDescription). Stored data has not been changed."
    }

    var selectedDisplay: LockScreenWidgetDisplay? { display() }

    func snapshot(preview: Bool = false) -> LockScreenWidgetPresentationSnapshot {
        var value = configuration ?? LockScreenWidgetConfiguration()
        if preview { value.requestedAppearance = previewAppearance }
        return LockScreenWidgetPresentationResolver.resolve(configuration: value, offerings: registry.offerings,
            display: display(), policy: policy, capabilities: capabilities)
    }

    func setEnabled(_ enabled: Bool) {
        guard var value = configuration, value.enabled != enabled else { return }
        value.enabled = enabled
        if commit(value), !enabled { dismiss() }
    }

    func setAppearance(_ appearance: LockScreenWidgetAppearance) {
        guard var value = configuration, value.requestedAppearance != appearance else { return }
        value.requestedAppearance = appearance
        if commit(value) { scheduleAppearance(appearance) }
    }

    private func scheduleAppearance(_ appearance: LockScreenWidgetAppearance) {
        appearanceTask?.cancel()
        appearanceTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            self?.previewAppearance = appearance
        }
    }

    @discardableResult
    private func commit(_ value: LockScreenWidgetConfiguration) -> Bool {
        guard let current = configuration else { return false }
        let stored: LockScreenWidgetConfiguration
        do {
            stored = try load()
            try stored.validate()
        } catch {
            loadFailed(error)
            return false
        }
        // Do not overwrite a concurrent Settings/Defaults change or unreadable data.
        guard stored == current else {
            reload()
            error = "Configuration changed elsewhere. Please try again."
            return false
        }
        do {
            try save(value)
            configuration = value
            error = nil
            return true
        } catch {
            self.error = "Cannot save widget configuration: \(error.localizedDescription). No editor changes were applied."
            return false
        }
    }

    func beginDrag(identity: LockScreenWidgetIdentity, variantID: String, moving: Bool,
                   pointerOffset: CGSize = .zero) -> UUID? {
        guard let value = configuration, value.enabled else { return nil }
        let original = value.placements.first { $0.identity == identity }
        guard moving ? original?.variantID == variantID : original == nil else {
            error = "Only one placement per provider/widget is allowed."
            return nil
        }
        let offering = registry.offerings.first { $0.id == identity }
        let generation = offering?.generations[variantID]
        // An unavailable placement may still be dragged to the trash, never added.
        guard moving || generation != nil else { return nil }
        let placement = original ?? .init(providerID: identity.providerID, widgetID: identity.widgetID,
                                          variantID: variantID, center: .init(x: 0.5, y: 0.5))
        let token = UUID()
        drag = Drag(token: token, placement: placement, original: original, generation: generation,
                    pointerOffset: moving ? pointerOffset : .zero)
        hover = nil
        if moving { selection = identity }
        return token
    }

    private func authorizedDrag(_ token: UUID) -> Drag? {
        guard let drag, drag.token == token, let value = configuration, value.enabled,
              value.placements.first(where: { $0.identity == drag.placement.identity }) == drag.original,
              registry.offerings.first(where: { $0.id == drag.placement.identity })?
                .generations[drag.placement.variantID] == drag.generation else { return nil }
        return drag
    }

    var activeToken: UUID? { drag?.token }

    /// Both hover and commit use this conversion. Shelf thumbnails have a different
    /// scale from the canvas, so adds deliberately ignore the source grab and center on the pointer.
    func center(token: UUID, canvasPointer: CGPoint,
                transform: LockScreenWidgetCanvasTransform) -> LockScreenWidgetCenter? {
        guard let drag = authorizedDrag(token) else { return nil }
        let pointer = transform.globalPoint(fromCanvas: canvasPointer)
        return .init(x: (pointer.x - drag.pointerOffset.width - transform.displayFrame.minX) / transform.displayFrame.width,
                     y: (pointer.y - drag.pointerOffset.height - transform.displayFrame.minY) / transform.displayFrame.height)
    }

    func evaluate(token: UUID, center: LockScreenWidgetCenter) -> LockScreenWidgetPlacementResolution? {
        guard let drag = authorizedDrag(token), let value = configuration else { return nil }
        var candidate = drag.placement
        candidate.center = center
        return LockScreenWidgetPresentationResolver.evaluateCandidate(candidate, configuration: value,
            offerings: registry.offerings, display: display(), policy: policy, capabilities: capabilities)
    }

    func updateHover(center: LockScreenWidgetCenter) {
        hover = activeToken.flatMap { evaluate(token: $0, center: center) }
    }

    func clearHover() { hover = nil }
    func cancelDrag() { drag = nil; hover = nil }

    func cancelDrag(token: UUID) {
        guard activeToken == token else { return }
        cancelDrag()
    }

    func dragSessionEnded(token: UUID) {
        guard drag?.token == token, drag?.pendingDrop == false else { return }
        cancelDrag(token: token)
    }

    func beginDrop(token: UUID) -> Bool {
        guard drag?.token == token, drag?.pendingDrop == false else { return false }
        drag?.pendingDrop = true
        return true
    }

    /// Called exactly once by the payload callback, including load/decode failure.
    func completeDrop(token: UUID, data: Data?, error: Error?, center: LockScreenWidgetCenter, trash: Bool) {
        guard drag?.token == token, drag?.pendingDrop == true else { return }
        defer { cancelDrag(token: token) }
        guard error == nil, let data,
              let payload = try? JSONDecoder().decode(LockScreenWidgetDragPayload.self, from: data),
              payload.token == token else { return }
        if trash { _ = self.trash(token: token) }
        else { _ = drop(token: token, center: center) }
    }
    func dismiss() { selection = nil; cancelDrag() }

    @discardableResult
    func drop(token: UUID, center: LockScreenWidgetCenter) -> Bool {
        defer { cancelDrag(token: token) }
        guard let result = evaluate(token: token, center: center), result.eligible != nil,
              var value = configuration else {
            error = "Drop rejected. The source changed or this position is not valid."
            return false
        }
        if let index = value.placements.firstIndex(where: { $0.identity == result.placement.identity }) {
            value.placements[index] = result.placement
        } else {
            value.placements.append(result.placement)
        }
        guard commit(value) else { return false }
        selection = result.placement.identity
        return true
    }

    @discardableResult
    func changeVariant(identity: LockScreenWidgetIdentity, variantID: String) -> Bool {
        guard var value = configuration, value.enabled,
              let index = value.placements.firstIndex(where: { $0.identity == identity }) else { return false }
        var candidate = value.placements[index]
        guard candidate.variantID != variantID else { return true }
        candidate.variantID = variantID
        let result = LockScreenWidgetPresentationResolver.evaluateCandidate(candidate, configuration: value,
            offerings: registry.offerings, display: display(), policy: policy, capabilities: capabilities)
        guard result.eligible != nil else {
            error = "Variant rejected: \(result.reasons.map(\.editorDescription).joined(separator: ", ")). Previous variant and position retained."
            return false
        }
        value.placements[index] = candidate
        return commit(value)
    }

    @discardableResult
    func trash(token: UUID) -> Bool {
        defer { cancelDrag(token: token) }
        guard let drag = authorizedDrag(token), drag.original != nil,
              selection == drag.placement.identity, var value = configuration else { return false }
        value.placements.removeAll { $0.identity == drag.placement.identity }
        guard commit(value) else { return false }
        selection = nil
        return true
    }
}

extension LockScreenWidgetResolutionReason {
    var editorDescription: String {
        switch self {
        case .disabled: "Widgets are globally off"
        case .invalidConfiguration: "Invalid configuration"
        case .unavailable: "Provider disabled or widget unavailable"
        case .missingVariant: "Variant unavailable"
        case .noDisplay: "No selected display"
        case .invalidDisplay: "Invalid selected display"
        case .outOfBounds: "Outside permitted insets"
        case .predictedClock: "Overlaps predicted clock"
        case .predictedAuthentication: "Overlaps predicted authentication area"
        case .conflict: "Overlaps another widget or its spacing"
        }
    }
}
