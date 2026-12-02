// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import Defaults
import SwiftUI
import UniformTypeIdentifiers

private let widgetDragType = UTType(exportedAs: "me.boringnotch.lock-screen-widget-drag")

@MainActor
struct LockScreenSettingsView: View {
    @Default(.lockScreenWidgetConfiguration) private var storedConfiguration
    @ObservedObject private var registry = LockScreenWidgetRegistry.shared
    @StateObject private var editor = LockScreenWidgetEditor(
        registry: .shared, display: { LockScreenWidgetDisplayAdapter.selectedDisplay() },
        load: { try LockScreenWidgetConfigurationStore.load() },
        save: { try LockScreenWidgetConfigurationStore.save($0) })
    @State private var providerID: String?
    @State private var displayRevision = 0

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .showOnLockScreen) {
                    Text("Show notch on lock screen")
                }
            }
            Section {
                Toggle("Enable lock screen widgets", isOn: Binding(
                    get: { editor.configuration?.enabled ?? false }, set: { editor.setEnabled($0) }))
                    .disabled(editor.configuration == nil)
                Text("Arrange previews here. Standalone widgets are not yet presented on the secure lock screen.")
                    .font(.caption).foregroundStyle(.secondary)
                if let error = editor.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red).font(.caption)
                }
            }
            if editor.configuration?.enabled == true {
                appearanceSection
                Section {
                    canvas
                    Text("Predicted clock, authentication and inset guides are provisional, not measured system UI or a safety guarantee. Drag to position; select a widget to reveal the trash target, then drag it there to remove it. Escape or empty canvas dismisses selection.")
                        .font(.caption).foregroundStyle(.secondary)
                    selectionControls
                } header: { Text("Arrangement") }
                Section { shelf } header: { Text("Registered offerings") }
            }
        }
        .navigationTitle("Lock Screen")
        .onChange(of: storedConfiguration) { _, _ in editor.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displayRevision += 1
            editor.cancelDrag()
        }
        .onExitCommand { editor.dismiss() }
        .onDisappear { editor.dismiss() }
    }

    private var appearanceSection: some View {
        Section {
            ColorPicker("Tint (including alpha)", selection: Binding(get: {
                color(editor.configuration?.requestedAppearance.tint ?? .init(red: 1, green: 1, blue: 1, alpha: 0))
            }, set: { value in
                guard let rgb = NSColor(value).usingColorSpace(.sRGB),
                      var appearance = editor.configuration?.requestedAppearance else { return }
                appearance.tint = .init(red: rgb.redComponent, green: rgb.greenComponent,
                                        blue: rgb.blueComponent, alpha: rgb.alphaComponent)
                editor.setAppearance(appearance)
            }), supportsOpacity: true)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(LockScreenWidgetMaterial.allCases, id: \.self) { material in
                        Button {
                            guard var appearance = editor.configuration?.requestedAppearance else { return }
                            appearance.material = material
                            editor.setAppearance(appearance)
                        } label: {
                            VStack(spacing: 4) {
                                ZStack {
                                    Image(nsImage: LockScreenPreviewTemplate.image).resizable().scaledToFill()
                                    sampleBackground(material)
                                        .padding(12)
                                    Text("Aa").font(.headline).foregroundStyle(.white)
                                }.frame(width: 88, height: 60).clipped()
                                Text(material.title).font(.caption2)
                            }
                            .padding(3)
                            .background(RoundedRectangle(cornerRadius: 6).stroke(
                                editor.configuration?.requestedAppearance.material == material ? Color.accentColor : .clear, lineWidth: 2))
                        }.buttonStyle(.plain)
                        .accessibilityLabel("Request \(material.title)")
                    }
                }.padding(3)
            }
            Text("Approximate host samples, not a promise of physical material rendering. Providers own their content and may override appearance requirements. Solid uses 95% tint alpha; Clear has no background.")
                .font(.caption).foregroundStyle(.secondary)
            if let requested = editor.configuration?.requestedAppearance,
               editor.capabilities.resolve(requested).material != requested.material {
                Text("Requested \(requested.material.title) is retained. Preview uses Blur on this OS.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Theme preferences") }
    }

    @ViewBuilder
    private func sampleBackground(_ material: LockScreenWidgetMaterial) -> some View {
        let tint = editor.configuration?.requestedAppearance.tint ?? LockScreenWidgetAppearance.default.tint
        if material != .clear {
            RoundedRectangle(cornerRadius: 10)
                .fill(material == .solid ? AnyShapeStyle(color(.init(red: tint.red, green: tint.green, blue: tint.blue, alpha: 0.95))) : AnyShapeStyle(material == .frostedGlass ? .regularMaterial : material == .blur ? .thinMaterial : .ultraThinMaterial))
                .overlay {
                    if material != .solid {
                        RoundedRectangle(cornerRadius: 10).fill(color(tint))
                    }
                }
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(.white.opacity(material == .liquidGlass ? 0.7 : 0.15)))
        }
    }

    private var canvas: some View {
        let display = editor.selectedDisplay
        let valid = display?.isValid == true
        let frame = valid ? display!.frame : CGRect(x: 0, y: 0, width: 1440, height: 900)
        return VStack(alignment: .leading, spacing: 6) {
            Text(valid ? "Selected display · \(Int(frame.width)) × \(Int(frame.height)) pt" : "Illustrative canvas — no valid selected display; drops unavailable")
                .font(.caption).foregroundStyle(.secondary)
            GeometryReader { geometry in
                let scale = geometry.size.width / frame.width
                let transform = LockScreenWidgetCanvasTransform(displayFrame: frame, canvasOrigin: .zero, scale: scale)!
                ZStack(alignment: .topLeading) {
                    Image(nsImage: LockScreenPreviewTemplate.image).resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height).clipped()
                        .contentShape(Rectangle()).onTapGesture { editor.dismiss() }
                    if let display, valid {
                        guide(editor.policy.allowedFrame(on: display), transform: transform, title: "Permitted insets", color: .white)
                        ForEach(Array(editor.policy.predictedExclusions(on: display).enumerated()), id: \.offset) { index, rect in
                            guide(rect, transform: transform, title: index == 0 ? "9:41 · Predicted clock" : "Predicted authentication", color: .yellow)
                        }
                    }
                    ForEach(editor.snapshot().placements, id: \.placement.identity) { result in
                        placed(result, transform: transform)
                    }
                    if let hover = editor.hover, let presentation = hover.presentation {
                        let rect = transform.canvasRect(fromGlobal: presentation.globalFrame)
                        Rectangle().fill(hover.eligible == nil ? Color.red.opacity(0.3) : Color.green.opacity(0.3))
                            .overlay(Rectangle().stroke(hover.eligible == nil ? .red : .green, lineWidth: 2))
                            .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
                            .allowsHitTesting(false)
                    }
                }
                .clipped()
                .onDrop(of: [widgetDragType], delegate: WidgetEditorDrop(editor: editor, transform: transform, trash: false))
                .overlay(alignment: .trailing) {
                    if editor.selection != nil {
                        Label("Trash", systemImage: "trash")
                            .font(.caption).padding(10).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                            .help("Drag the selected placed widget here to delete it")
                            .onDrop(of: [widgetDragType], delegate: WidgetEditorDrop(editor: editor, transform: transform, trash: true))
                    }
                }
            }
            .aspectRatio(frame.width / frame.height, contentMode: .fit)
            .id(displayRevision)
            if let hover = editor.hover {
                Text(hover.reasons.isEmpty ? "Valid position" : hover.reasons.map(\.editorDescription).joined(separator: ", "))
                    .font(.caption).foregroundStyle(hover.eligible == nil ? .red : .green)
            }
        }
    }

    private func guide(_ frame: CGRect, transform: LockScreenWidgetCanvasTransform, title: String, color: Color) -> some View {
        let rect = transform.canvasRect(fromGlobal: frame)
        return Rectangle().stroke(color.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [3]))
            .overlay(Text(title).font(.system(size: 9)).foregroundStyle(color))
            .frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
            .allowsHitTesting(false).accessibilityLabel(title)
    }

    private func placed(_ result: LockScreenWidgetPlacementResolution, transform: LockScreenWidgetCanvasTransform) -> some View {
        let placement = result.placement
        let offering = registry.offerings.first { $0.id == placement.identity }
        let variant = offering?.descriptor.variants.first { $0.id == placement.variantID }
        // Editor-only placeholder size; never supplied to the resolver or native factory.
        let size = CGSize(width: variant?.width ?? 180, height: variant?.height ?? 80)
        let center = CGPoint(x: transform.displayFrame.minX + placement.center.x * transform.displayFrame.width,
                             y: transform.displayFrame.minY + placement.center.y * transform.displayFrame.height)
        let point = transform.canvasPoint(fromGlobal: center)
        let reasons = result.reasons.filter { $0 != .disabled }
        let unavailable = reasons.contains(.unavailable) || reasons.contains(.missingVariant)
        let warning: Color = reasons.isEmpty ? .clear : unavailable ? .yellow : .red
        let message = reasons.map(\.editorDescription).joined(separator: ", ")
        return ZStack {
            if let presentation = editor.snapshot(preview: true).placements.first(where: { $0.placement.identity == placement.identity })?.presentation,
               let mount = presentation.mountIdentity(in: registry, purpose: .preview) {
                LockScreenWidgetContent(identity: mount, registry: registry)
                    .scaleEffect(transform.scale)
                    .frame(width: size.width * transform.scale, height: size.height * transform.scale)
            } else {
                Text("Unavailable · editor placeholder").font(.system(size: 9)).foregroundStyle(.yellow)
                    .frame(width: size.width * transform.scale, height: size.height * transform.scale)
                    .background(.black.opacity(0.5))
            }
        }
        .frame(width: size.width * transform.scale, height: size.height * transform.scale)
        .overlay(Rectangle().stroke(warning, lineWidth: 2))
        .overlay(Rectangle().stroke(editor.selection == placement.identity ? Color.accentColor : .clear, lineWidth: 3).padding(-3))
        .contentShape(Rectangle())
        .overlay {
            WidgetDragSource(editor: editor, identity: placement.identity, variantID: placement.variantID,
                             moving: true, canvasScale: transform.scale, select: { editor.selection = placement.identity })
        }
        .help(message.isEmpty ? "Select or drag \(offering?.descriptor.title ?? placement.widgetID)" : message)
        .accessibilityLabel("\(offering?.descriptor.title ?? placement.widgetID). \(message)")
        .position(point)
    }

    @ViewBuilder
    private var selectionControls: some View {
        if let selected = editor.selection,
           let placement = editor.configuration?.placements.first(where: { $0.identity == selected }) {
            let offering = registry.offerings.first { $0.id == selected }
            VStack(alignment: .leading) {
                Text("\(selected.providerID) / \(offering?.descriptor.title ?? selected.widgetID)").font(.caption)
                if let offering {
                    Picker("Variant", selection: Binding(get: { placement.variantID }, set: {
                        _ = editor.changeVariant(identity: selected, variantID: $0)
                    })) {
                        if !offering.descriptor.variants.contains(where: { $0.id == placement.variantID }) {
                            Text("Unavailable: \(placement.variantID)").tag(placement.variantID)
                        }
                        ForEach(offering.descriptor.variants, id: \.id) { variant in
                            Text("\(variant.title) · \(Int(variant.width)) × \(Int(variant.height)) pt").tag(variant.id)
                        }
                    }
                } else {
                    Text("Unavailable provider/widget. Drag this placeholder to Trash to remove it.")
                        .font(.caption).foregroundStyle(.yellow)
                }
            }
        }
    }

    private var shelf: some View {
        let providers = Array(Set(registry.offerings.map { $0.id.providerID })).sorted()
        let selected = providers.contains(providerID ?? "") ? providerID : providers.first
        return VStack(alignment: .leading) {
            if providers.isEmpty {
                Text("No registered widget offerings. Enabled providers appear here when they publish widgets.")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                GeometryReader { geometry in
                    HStack(alignment: .top, spacing: 8) {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 8) {
                                ForEach(providers, id: \.self) { provider in
                                    Button { providerID = provider } label: {
                                        VStack(alignment: .leading) {
                                            Text(provider).lineLimit(2)
                                            Text(registry.offerings.first { $0.id.providerID == provider }?.provenance == .extension ? "Extension" : "Built-in")
                                                .foregroundStyle(.secondary)
                                        }.font(.caption2)
                                    }.buttonStyle(.plain).foregroundStyle(selected == provider ? Color.accentColor : .primary)
                                }
                            }
                        }.frame(width: geometry.size.width * 0.15)
                        ScrollView(.horizontal) {
                            LazyHStack(alignment: .top, spacing: 10) {
                                ForEach(registry.offerings.filter { $0.id.providerID == selected }) { offering in
                                    ForEach(offering.descriptor.variants, id: \.id) { variant in
                                        VStack(spacing: 5) {
                                            nativePreview(identity: offering.id, variant: variant, scale: min(1, 130 / variant.width, 72 / variant.height))
                                                .frame(width: 130, height: 72)
                                                .background(.black.opacity(0.15))
                                            Text("\(offering.descriptor.title) · \(variant.title)").lineLimit(1)
                                            Text("\(Int(variant.width)) × \(Int(variant.height)) pt").foregroundStyle(.secondary)
                                        }.font(.caption2).frame(width: 140)
                                        .contentShape(Rectangle())
                                        .overlay {
                                            WidgetDragSource(editor: editor, identity: offering.id,
                                                             variantID: variant.id, moving: false, select: {})
                                        }
                                        .help("Drag to add. One placement per provider/widget.")
                                    }
                                }
                            }
                        }
                    }
                }.frame(height: 125)
            }
        }
    }

    @ViewBuilder
    private func nativePreview(identity: LockScreenWidgetIdentity, variant: LockScreenWidgetVariant, scale: Double) -> some View {
        let context = LockScreenWidgetContext(variantID: variant.id, purpose: .preview,
            displayID: editor.selectedDisplay?.isValid == true ? editor.selectedDisplay?.displayUUID : nil,
            contentSize: .init(width: variant.width, height: variant.height),
            appearance: editor.capabilities.resolve(editor.previewAppearance))
        if let mount = registry.mountIdentity(for: identity, context: context) {
            LockScreenWidgetContent(identity: mount, registry: registry)
                .scaleEffect(scale)
                .frame(width: variant.width * scale, height: variant.height * scale)
        }
    }

    private func color(_ tint: LockScreenWidgetTint) -> Color {
        Color(.sRGB, red: tint.red, green: tint.green, blue: tint.blue, opacity: tint.alpha)
    }
}

/// Own the native source so Escape and releases outside our drop targets retire the token.
@MainActor
private struct WidgetDragSource: NSViewRepresentable {
    let editor: LockScreenWidgetEditor
    let identity: LockScreenWidgetIdentity
    let variantID: String
    let moving: Bool
    var canvasScale: Double = 1
    let select: () -> Void

    func makeNSView(context: Context) -> SourceView { SourceView(source: self) }
    func updateNSView(_ view: SourceView, context: Context) { view.source = self }

    final class SourceView: NSView, NSDraggingSource {
        var source: WidgetDragSource
        override var isFlipped: Bool { true }
        private var mouseDownPoint: NSPoint?
        private var token: UUID?
        private var sessionEditor: LockScreenWidgetEditor?

        init(source: WidgetDragSource) {
            self.source = source
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func mouseDown(with event: NSEvent) {
            mouseDownPoint = convert(event.locationInWindow, from: nil)
        }
        override func mouseUp(with event: NSEvent) {
            if mouseDownPoint != nil { source.select() }
            mouseDownPoint = nil
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start = mouseDownPoint, token == nil else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
            mouseDownPoint = nil
            // The hit target is Y-down like the canvas; the session stores display-point Y-up offsets.
            let offset = CGSize(width: (start.x - bounds.midX) / source.canvasScale,
                                height: (bounds.midY - start.y) / source.canvasScale)
            guard let token = source.editor.beginDrag(identity: source.identity, variantID: source.variantID,
                                                      moving: source.moving, pointerOffset: offset) else { return }
            guard let data = try? JSONEncoder().encode(LockScreenWidgetDragPayload(token: token)) else {
                source.editor.cancelDrag(token: token)
                return
            }
            self.token = token
            sessionEditor = source.editor
            let item = NSPasteboardItem()
            item.setData(data, forType: NSPasteboard.PasteboardType(widgetDragType.identifier))
            let draggingItem = NSDraggingItem(pasteboardWriter: item)
            let image = NSImage(size: bounds.size)
            // The source is a transparent hit target; snapshot the SwiftUI content behind it.
            if let content = superview {
                let rect = convert(bounds, to: content)
                if let bitmap = content.bitmapImageRepForCachingDisplay(in: rect) {
                    content.cacheDisplay(in: rect, to: bitmap)
                    image.addRepresentation(bitmap)
                }
            }
            // Moves retain the grab, including threshold movement. Shelf adds instead
            // center the thumbnail under the pointer (its size is not the canvas widget size).
            let anchor = source.moving ? start : CGPoint(x: bounds.midX, y: bounds.midY)
            draggingItem.setDraggingFrame(bounds.offsetBy(dx: point.x - anchor.x, dy: point.y - anchor.y), contents: image)
            beginDraggingSession(with: [draggingItem], event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .move : []
        }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            if let token { sessionEditor?.dragSessionEnded(token: token) }
            token = nil
            sessionEditor = nil
        }
    }
}

@MainActor
private struct WidgetEditorDrop: DropDelegate {
    let editor: LockScreenWidgetEditor
    let transform: LockScreenWidgetCanvasTransform
    let trash: Bool

    func validateDrop(info: DropInfo) -> Bool { editor.activeToken != nil && info.hasItemsConforming(to: [widgetDragType]) }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        if !trash, let token = editor.activeToken,
           let center = editor.center(token: token, canvasPointer: info.location, transform: transform) {
            editor.updateHover(center: center)
        }
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) { editor.clearHover() }
    func performDrop(info: DropInfo) -> Bool {
        guard let provider = info.itemProviders(for: [widgetDragType]).first,
              let expected = editor.activeToken,
              let location = editor.center(token: expected, canvasPointer: info.location, transform: transform),
              editor.beginDrop(token: expected) else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: widgetDragType.identifier) { data, error in
            Task { @MainActor in
                editor.completeDrop(token: expected, data: data, error: error, center: location, trash: trash)
            }
        }
        return true
    }
}

private extension LockScreenWidgetMaterial {
    var title: String {
        switch self {
        case .liquidGlass: "Liquid Glass"
        case .frostedGlass: "Frosted Glass"
        case .blur: "Blur"
        case .solid: "Solid"
        case .clear: "Clear"
        }
    }
}

/// Self-contained template image, drawn once without assets, network or providers.
@MainActor
private enum LockScreenPreviewTemplate {
    static let image = NSImage(size: NSSize(width: 720, height: 450), flipped: false) { rect in
        NSGradient(colors: [NSColor.systemIndigo, .systemTeal, .systemOrange])!.draw(in: rect, angle: -30)
        NSColor.white.withAlphaComponent(0.2).setFill()
        NSBezierPath(ovalIn: CGRect(x: 320, y: -130, width: 500, height: 450)).fill()
        NSColor.black.withAlphaComponent(0.15).setFill()
        NSBezierPath(ovalIn: CGRect(x: -180, y: -100, width: 650, height: 330)).fill()
        return true
    }
}
