// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import AppKit
import Defaults
import OpenDirectory
import SwiftUI
import UniformTypeIdentifiers

private let widgetDragType = UTType(exportedAs: "me.boringnotch.lock-screen-widget-drag")

/// Named glass choices share one material and persist their requested variant.
private enum SettingsWidgetTheme: CaseIterable {
    case tintedGlass, liquidGlass, softGlass, frostedGlass, blur, solid, clear

    var glassStyle: LiquidGlassStyle? {
        switch self {
        case .tintedGlass: .tinted
        case .liquidGlass: .liquid
        case .softGlass: .soft
        default: nil
        }
    }

    var material: LockScreenWidgetMaterial {
        switch self {
        case .tintedGlass, .liquidGlass, .softGlass: .liquidGlass
        case .frostedGlass: .frostedGlass
        case .blur: .blur
        case .solid: .solid
        case .clear: .clear
        }
    }

    var title: String {
        switch self {
        case .tintedGlass: "Tinted Glass"
        case .liquidGlass: "Liquid Glass"
        case .softGlass: "Soft Glass"
        default: material.title
        }
    }
}

@MainActor
struct LockScreenSettingsView: View {
    @Default(.lockScreenWidgetConfiguration) private var storedConfiguration
    @ObservedObject private var registry = LockScreenWidgetRegistry.shared
    @StateObject private var editor = LockScreenWidgetEditor(
        registry: .shared, display: { LockScreenWidgetDisplayAdapter.selectedDisplay() },
        load: { try LockScreenWidgetConfigurationStore.load() },
        save: { try LockScreenWidgetConfigurationStore.save($0) })
    @ObservedObject private var extensions = ExtensionManager.shared
    @State private var providerID: String?
    @State private var showingPicker = false
    @State private var addHovered = false
    @State private var pickerError: String?
    @State private var displayRevision = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var trashHoverToken: UUID?
    @State private var trashFeedbackToken: UUID?
    @State private var gridFeedback = LockScreenWidgetGridFeedback()

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .showOnLockScreen) {
                    Text("Show notch on lock screen")
                }
                Text("Show a passive top notch with eligible lock-screen activities, or a decorative lock icon when empty. Turning this off hides the app-drawn top notch, not the camera cutout or standalone widgets.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section {
                Toggle("Enable lock screen widgets", isOn: Binding(
                    get: { editor.configuration?.enabled ?? false }, set: { editor.setEnabled($0) }))
                    .disabled(editor.configuration == nil)
                Text("Arrange widget previews for the selected display. This editor does not reproduce the system lock screen.")
                    .font(.caption).foregroundStyle(.secondary)
                if editor.configuration?.enabled != true, let error = editor.error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red).font(.caption)
                }
            }
            if editor.configuration?.enabled == true {
                Section {
                    canvas
                    Text("Live clock and local account are passive visual references, not authentication controls or exact system positions. Reserved areas and inset limits still apply, even though their outlines are hidden.")
                        .font(.caption).foregroundStyle(.secondary)
                    Text("Drag to position. Select a widget, then drag it to Trash to remove it. Escape or an empty canvas click dismisses selection. Widget centers snap to the dots; red positions cannot be placed.")
                        .font(.caption).foregroundStyle(.secondary)
                    selectionControls
                } header: { Text("Arrangement") }
                appearanceSection
            }
        }
        .navigationTitle("Lock Screen")
        .sheet(isPresented: $showingPicker) { widgetPicker }
        .onChange(of: storedConfiguration) { _, _ in editor.reload() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            displayRevision += 1
            editor.cancelDrag()
        }
        .onChange(of: editor.activeToken) { _, token in
            trashHoverToken = nil
            gridFeedback = .init()
            if token != nil { trashFeedbackToken = nil }
        }
        .task(id: trashFeedbackToken) {
            guard let token = trashFeedbackToken else { return }
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            if trashFeedbackToken == token { trashFeedbackToken = nil }
        }
        .onExitCommand { editor.dismiss() }
        .onDisappear {
            editor.dismiss()
            gridFeedback = .init()
            trashHoverToken = nil
            trashFeedbackToken = nil
        }
    }

    private func updateGridFeedback(token: UUID?, center: LockScreenWidgetCenter?) {
        // A stale callback must neither emit feedback nor clear a newer session's baseline.
        guard token == nil || token == editor.activeToken else { return }
        if gridFeedback.update(token: token, center: center, time: ProcessInfo.processInfo.systemUptime) {
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        }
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
                    ForEach(SettingsWidgetTheme.allCases, id: \.self) { theme in
                        Button {
                            guard var appearance = editor.configuration?.requestedAppearance else { return }
                            appearance.material = theme.material
                            if let style = theme.glassStyle { appearance.liquidGlassVariant = style.variant.rawValue }
                            editor.setAppearance(appearance)
                        } label: {
                            VStack(spacing: 4) {
                                ZStack {
                                    Image(nsImage: LockScreenPreviewTemplate.image).resizable().scaledToFill()
                                    appearanceSample(theme)
                                }.frame(width: 88, height: 60).clipped()
                                Text(theme.title).font(.caption2)
                            }
                            .padding(3)
                            .background(RoundedRectangle(cornerRadius: 6).stroke(
                                editor.configuration?.requestedAppearance.material == theme.material &&
                                    (theme.glassStyle == nil || theme.glassStyle?.variant.rawValue ==
                                        (editor.configuration?.requestedAppearance.liquidGlassVariant ?? 11))
                                    ? Color.accentColor : .clear, lineWidth: 2))
                        }.buttonStyle(.plain)
                        .accessibilityLabel("Request \(theme.title)")
                    }
                }.padding(3)
            }
            Text("Appearance is a persistent host request for previews and actual widgets. Providers may override it. Solid uses 95% tint alpha; Clear has no background.")
                .font(.caption).foregroundStyle(.secondary)
            if let requested = editor.configuration?.requestedAppearance,
               editor.capabilities.resolve(requested).material != requested.material {
                Text("Requested \(requested.material.title) is retained. Preview uses Blur on this OS.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        } header: { Text("Theme preferences") }
    }

    @ViewBuilder
    private func appearanceSample(_ theme: SettingsWidgetTheme) -> some View {
        let tint = editor.configuration?.requestedAppearance.tint ?? LockScreenWidgetAppearance.default.tint
        let requested = LockScreenWidgetAppearance(material: theme.material, tint: tint)
        if let appearance = try? editor.capabilities.resolve(requested).swiftUIAppearance() {
            WidgetAppearanceView(material: appearance.material, tint: appearance.tint,
                                 shape: RoundedRectangle(cornerRadius: 10),
                                 liquidGlassVariant: theme.glassStyle?.variant ?? .defaultVariant,
                                 liquidGlassCornerRadius: 10) {
                Text("Aa").font(.headline).foregroundStyle(.white)
                    .frame(width: 64, height: 36)
            }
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
                    LockScreenPreviewGrid(transform: transform)
                        .allowsHitTesting(false).accessibilityHidden(true)
                    LockScreenPreviewReferences(policy: editor.policy)
                        .allowsHitTesting(false).accessibilityHidden(true)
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
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .strokeBorder(.white.opacity(0.12), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .onDrop(of: [widgetDragType], delegate: WidgetEditorDrop(
                    editor: editor, transform: transform, trash: false, gridFeedbackChanged: updateGridFeedback))
                .overlay(alignment: .bottomLeading) {
                    Button {
                        editor.cancelDrag()
                        pickerError = nil
                        showingPicker = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(addHovered ? Color.accentColor : .white.opacity(0.9))
                            .frame(width: 44, height: 44)
                            .background {
                                SettingsWidgetGlassBackground(
                                    shape: RoundedRectangle(cornerRadius: 10),
                                    tint: addHovered ? Color.accentColor.opacity(0.2) : .white.opacity(0.12),
                                    cornerRadius: 10)
                            }
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Add widget")
                    .help("Choose a widget to add in the nearest available position")
                    .onHover { hovering in
                        guard hovering != addHovered else { return }
                        addHovered = hovering
                        if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
                    }
                    .onChange(of: showingPicker) { _, showing in
                        if showing && addHovered {
                            NSCursor.pop()
                            addHovered = false
                        }
                    }
                    .onDisappear {
                        if addHovered {
                            NSCursor.pop()
                            addHovered = false
                        }
                    }
                    .padding(12)
                }
                .overlay(alignment: .bottomTrailing) {
                    let tilted = trashHoverToken == editor.activeToken && trashHoverToken != nil
                    Image(systemName: "trash")
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.red.opacity(0.9))
                        .rotationEffect(.degrees(tilted && !reduceMotion ? -12 : 0))
                        .animation(reduceMotion ? nil : .easeInOut(duration: 0.15), value: tilted)
                        .keyframeAnimator(initialValue: CGFloat.zero, trigger: trashFeedbackToken) { [reduceMotion] content, offset in
                            content.offset(x: reduceMotion ? 0 : offset)
                        } keyframes: { _ in
                            let distance: CGFloat = trashFeedbackToken == nil ? 0 : 3
                            LinearKeyframe(-distance, duration: 0.06)
                            LinearKeyframe(distance, duration: 0.06)
                            LinearKeyframe(-distance * 0.66, duration: 0.06)
                            LinearKeyframe(distance * 0.66, duration: 0.06)
                            LinearKeyframe(0, duration: 0.06)
                        }
                        .frame(width: 44, height: 44)
                        .background {
                            SettingsWidgetGlassBackground(
                                shape: RoundedRectangle(cornerRadius: 10),
                                tint: .red.opacity(tilted ? 0.22 : 0.12), cornerRadius: 10)
                        }
                        .contentShape(Rectangle())
                        .accessibilityLabel("Trash")
                        .help("Drag the selected placed widget here to delete it")
                        .onDrop(of: [widgetDragType], delegate: WidgetEditorDrop(
                            editor: editor, transform: transform, trash: true,
                            gridFeedbackChanged: updateGridFeedback,
                            trashHoverChanged: { token, hovering in
                                if hovering, editor.activeToken == token { trashHoverToken = token }
                                else if trashHoverToken == token { trashHoverToken = nil }
                            },
                            trashDeleted: { token in trashFeedbackToken = token }))
                        .padding(12)
                }
            }
            .aspectRatio(frame.width / frame.height, contentMode: .fit)
            .id(displayRevision)
            if let hover = editor.hover {
                Text(hover.reasons.isEmpty ? "Valid position" : hover.reasons.map(\.editorDescription).joined(separator: ", "))
                    .font(.caption).foregroundStyle(hover.eligible == nil ? .red : .green)
            } else if let error = editor.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red).font(.caption)
            }
        }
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
                SettingsWidgetPreview(identity: mount, registry: registry)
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
                Text("\(providerName(selected.providerID)) / \(offering?.descriptor.title ?? selected.widgetID)").font(.caption)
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

    private var pickerProviders: [String] {
        Array(Set(registry.offerings.map { $0.id.providerID })).sorted {
            let lhs = providerName($0), rhs = providerName($1)
            return lhs == rhs ? $0 < $1 : lhs.localizedStandardCompare(rhs) == .orderedAscending
        }
    }

    private func providerName(_ id: String) -> String {
        let offerings = registry.offerings.filter { $0.id.providerID == id }
        if offerings.first?.provenance == .extension,
           let name = extensions.installed.first(where: { $0.id == id })?.name
            .trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if id == "builtin.now-playing" { return "Now Playing" }
        // Descriptor titles are validated human-readable metadata; never promote raw IDs.
        return offerings.first?.descriptor.title ?? "Unavailable provider"
    }

    private var widgetPicker: some View {
        let providers = pickerProviders
        let selected = providers.contains(providerID ?? "") ? providerID : providers.first
        return VStack(spacing: 0) {
            HStack {
                Text("Add Widgets").font(.title2.weight(.semibold))
                Spacer()
            }.padding(20)
            Divider()
            HStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(providers, id: \.self) { provider in
                            Button { providerID = provider } label: {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(providerName(provider)).font(.headline).lineLimit(2)
                                    Text(registry.offerings.first { $0.id.providerID == provider }?.provenance == .extension ? "Extension" : "Built-in")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(selected == provider ? Color.accentColor.opacity(0.18) : .clear,
                                            in: RoundedRectangle(cornerRadius: 10))
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            .accessibilityAddTraits(selected == provider ? .isSelected : [])
                        }
                    }.padding(12)
                }.frame(width: 200)
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        if let selected {
                            Text(providerName(selected)).font(.title2.weight(.semibold))
                            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 28) {
                                ForEach(registry.offerings.filter { $0.id.providerID == selected }) { offering in
                                    ForEach(offering.descriptor.variants, id: \.id) { variant in
                                        pickerCard(offering: offering, variant: variant)
                                    }
                                }
                            }
                        } else {
                            Text("No widgets available").font(.headline)
                            Text("Enabled providers appear here when they publish widgets.")
                                .foregroundStyle(.secondary)
                        }
                    }.padding(24)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Use + to add at the center or nearest available grid position. One placement per widget.")
                        .foregroundStyle(.secondary)
                    if let pickerError {
                        Label(pickerError, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    }
                }.font(.caption).frame(maxWidth: .infinity, alignment: .leading)
                Button("Done") { showingPicker = false }
                    .keyboardShortcut(.defaultAction)
            }.padding(20)
        }
        .frame(width: 820, height: 560)
        .background {
            SettingsWidgetGlassBackground(
                shape: RoundedRectangle(cornerRadius: 16, style: .continuous),
                fallback: AnyShapeStyle(.ultraThinMaterial), tint: .white.opacity(0.04),
                cornerRadius: 16)
        }
        // Remove the default sheet fill, not the native sheet/window boundary.
        .presentationBackground(.clear)
        .onAppear { stabilizePickerSelection() }
        .onChange(of: providers) { _, _ in stabilizePickerSelection() }
    }

    private func stabilizePickerSelection() {
        if !pickerProviders.contains(providerID ?? "") { providerID = pickerProviders.first }
    }

    private func pickerCard(offering: LockScreenWidgetOffering, variant: LockScreenWidgetVariant) -> some View {
        let added = editor.configuration?.placements.contains { $0.identity == offering.id } == true
        return VStack(spacing: 10) {
            nativePreview(identity: offering.id, variant: variant,
                          scale: min(1, 220 / variant.width, 150 / variant.height))
                .frame(width: 220, height: 150)
                .overlay(alignment: .topTrailing) {
                    Button {
                        pickerError = LockScreenWidgetPicker.add(identity: offering.id, variantID: variant.id, editor: editor)
                        if pickerError == nil { showingPicker = false }
                    } label: {
                        Image(systemName: added ? "checkmark" : "plus")
                            .font(.system(size: 16, weight: .medium))
                    }
                    .buttonStyle(SettingsWidgetPickerAddStyle(added: added))
                    .disabled(added || editor.configuration?.enabled != true)
                    .accessibilityLabel("\(added ? "Already added" : "Add") \(offering.descriptor.title), \(variant.title)")
                    .accessibilityValue(added ? "Added" : "Not added")
                    .help(added ? "Already placed. Move it or change its variant in the arrangement." : "Add at the center or nearest available grid position")
                    .padding(6)
                }
            Text("\(offering.descriptor.title) · \(variant.title)").font(.headline)
            Text(added ? "Already added" : "\(Int(variant.width)) × \(Int(variant.height)) pt")
                .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder
    private func nativePreview(identity: LockScreenWidgetIdentity, variant: LockScreenWidgetVariant, scale: Double) -> some View {
        let context = LockScreenWidgetContext(variantID: variant.id, purpose: .preview,
            displayID: editor.selectedDisplay?.isValid == true ? editor.selectedDisplay?.displayUUID : nil,
            contentSize: .init(width: variant.width, height: variant.height),
            appearance: editor.capabilities.resolve(editor.previewAppearance))
        if let mount = registry.mountIdentity(for: identity, context: context) {
            SettingsWidgetPreview(identity: mount, registry: registry)
                .scaleEffect(scale)
                .frame(width: variant.width * scale, height: variant.height * scale)
        }
    }

    private func color(_ tint: LockScreenWidgetTint) -> Color {
        Color(.sRGB, red: tint.red, green: tint.green, blue: tint.blue, opacity: tint.alpha)
    }
}

/// Match the canvas + highlight, keeping added widgets highlighted without disabled dimming.
private struct SettingsWidgetPickerAddStyle: ButtonStyle {
    let added: Bool
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovered = false

    func makeBody(configuration: Configuration) -> some View {
        let highlighted = added || (isEnabled && hovered)
        configuration.label
            .foregroundStyle(highlighted ? Color.accentColor : .white.opacity(0.9))
            .frame(width: 44, height: 44)
            .background {
                SettingsWidgetGlassBackground(
                    shape: Circle(), fallback: AnyShapeStyle(.regularMaterial),
                    tint: highlighted ? Color.accentColor.opacity(0.2) : .white.opacity(0.12),
                    cornerRadius: .infinity)
            }
            .contentShape(Circle())
            .onHover { updateHover($0 && isEnabled) }
            .onChange(of: isEnabled) { _, enabled in
                if !enabled { updateHover(false) }
            }
            .onDisappear { updateHover(false) }
    }

    private func updateHover(_ hovering: Bool) {
        guard hovering != hovered else { return }
        hovered = hovering
        if hovering { NSCursor.pointingHand.push() } else { NSCursor.pop() }
    }
}

/// Passive provider-native preview at published dimensions, before either caller scales it.
private struct SettingsWidgetPreview: View {
    let identity: LockScreenWidgetMountID
    let registry: LockScreenWidgetRegistry

    var body: some View {
        LockScreenWidgetContent(identity: identity, registry: registry)
            .frame(width: identity.context.contentSize.width, height: identity.context.contentSize.height)
            .clipped()
            .allowsHitTesting(false)
    }
}

/// Fixed Settings chrome only; never apply this to the canvas or widget content.
private struct SettingsWidgetGlassBackground<S: Shape>: View {
    let shape: S
    var fallback = AnyShapeStyle(Color.clear)
    var tint: Color = .clear
    var cornerRadius: CGFloat = 12

    var body: some View {
        Group {
            if #available(macOS 26.0, *) {
                WidgetLiquidGlassBackground(tint: tint, variant: .v15, cornerRadius: cornerRadius)
                    .clipShape(shape)
            } else {
                shape.fill(fallback)
                    .overlay(shape.fill(tint))
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Own the native source so Escape and releases outside our drop targets retire the token.
@MainActor
struct WidgetDragSource: NSViewRepresentable {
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
        // Settings allows background window dragging. A transparent NSView defaults
        // to true here, letting AppKit move the window instead of delivering our drag.
        override var mouseDownCanMoveWindow: Bool { false }
        private var mouseDownPoint: NSPoint?
        private var token: UUID?
        private var sessionEditor: LockScreenWidgetEditor?
        // Opt in only while diagnosing Settings input. Bound output per native source,
        // including layout churn; never install global event monitors or intercept events.
        private static let diagnoseInput = ProcessInfo.processInfo.environment["BORING_NOTCH_WIDGET_INPUT_DEBUG"] == "1"
        private var diagnosticBudget = 16
        private var diagnosedBounds: NSRect?

        private func diagnose(_ message: @autoclosure () -> String) {
            guard Self.diagnoseInput, diagnosticBudget > 0 else { return }
            diagnosticBudget -= 1
            NSLog("[WidgetInput] %@/%@ moving=%@ %@", source.identity.providerID,
                  source.identity.widgetID, String(source.moving), message())
        }

        override func layout() {
            super.layout()
            guard Self.diagnoseInput, diagnosedBounds != bounds else { return }
            diagnosedBounds = bounds
            // hitTest takes the receiver's *superview* coordinates. Query the entire
            // hosting boundary, not just this view (which can mask ancestor failures).
            let root = window?.contentView
            let point = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: root?.superview)
            let receiver = root?.hitTest(point)
            diagnose("layout frame=\(frame) bounds=\(bounds) window=\(window != nil) hidden=\(isHiddenOrHasHiddenAncestor) rootHit=\(receiver.map { String(describing: type(of: $0)) } ?? "nil") sourceHit=\(receiver === self)")
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            let receiver = super.hitTest(point)
            if receiver === self { diagnose("hitTest reached source") }
            return receiver
        }

        init(source: WidgetDragSource) {
            self.source = source
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func mouseDown(with event: NSEvent) {
            diagnose("mouseDown")
            mouseDownPoint = convert(event.locationInWindow, from: nil)
        }
        override func mouseUp(with event: NSEvent) {
            diagnose("mouseUp selecting=\(mouseDownPoint != nil)")
            if mouseDownPoint != nil { source.select() }
            mouseDownPoint = nil
        }
        override func mouseDragged(with event: NSEvent) {
            guard let start = mouseDownPoint, token == nil else { return }
            let point = convert(event.locationInWindow, from: nil)
            guard hypot(point.x - start.x, point.y - start.y) >= 3 else { return }
            diagnose("mouseDragged crossed threshold")
            mouseDownPoint = nil
            // The hit target is Y-down like the canvas; the session stores display-point Y-up offsets.
            let offset = CGSize(width: (start.x - bounds.midX) / source.canvasScale,
                                height: (bounds.midY - start.y) / source.canvasScale)
            guard let token = source.editor.beginDrag(identity: source.identity, variantID: source.variantID,
                                                      moving: source.moving, pointerOffset: offset) else {
                diagnose("beginDrag rejected; error=\(source.editor.error ?? "none")")
                return
            }
            diagnose("beginDrag accepted")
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
            // Placed-widget moves retain the grab, including threshold movement.
            let anchor = source.moving ? start : CGPoint(x: bounds.midX, y: bounds.midY)
            draggingItem.setDraggingFrame(bounds.offsetBy(dx: point.x - anchor.x, dy: point.y - anchor.y), contents: image)
            diagnose("starting native dragging session")
            beginDraggingSession(with: [draggingItem], event: event, source: self)
        }
        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            context == .withinApplication ? .move : []
        }
        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            diagnose("native session ended operation=\(operation.rawValue)")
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
    var gridFeedbackChanged: ((UUID?, LockScreenWidgetCenter?) -> Void)?
    var trashHoverChanged: ((UUID, Bool) -> Void)?
    var trashDeleted: ((UUID) -> Void)?

    // Evaluate only to identify the authorized moving source; trash bypasses geometry.
    private func selectedPlacement(token: UUID) -> LockScreenWidgetPlacement? {
        guard let selected = editor.selection,
              let placement = editor.configuration?.placements.first(where: { $0.identity == selected }),
              editor.evaluate(token: token, center: placement.center)?.placement.identity == selected else { return nil }
        return placement
    }

    func validateDrop(info: DropInfo) -> Bool { editor.activeToken != nil && info.hasItemsConforming(to: [widgetDragType]) }
    func dropEntered(info: DropInfo) {
        gridFeedbackChanged?(editor.activeToken, nil)
        updateTrashHover()
    }
    private func updateTrashHover() {
        guard trash, let token = editor.activeToken else { return }
        editor.clearHover()
        trashHoverChanged?(token, selectedPlacement(token: token) != nil)
    }
    func dropUpdated(info: DropInfo) -> DropProposal? {
        updateTrashHover()
        if !trash, let token = editor.activeToken,
           let center = LockScreenWidgetSnapping.center(editor: editor, token: token, canvasPointer: info.location,
                                                       transform: transform, trash: trash) {
            editor.updateHover(center: center)
            gridFeedbackChanged?(token, editor.hover?.eligible != nil ? center : nil)
        } else {
            gridFeedbackChanged?(editor.activeToken, nil)
        }
        return DropProposal(operation: .move)
    }
    func dropExited(info: DropInfo) {
        gridFeedbackChanged?(editor.activeToken, nil)
        editor.clearHover()
        if trash, let token = editor.activeToken { trashHoverChanged?(token, false) }
    }
    func performDrop(info: DropInfo) -> Bool {
        gridFeedbackChanged?(editor.activeToken, nil)
        if trash, let token = editor.activeToken { trashHoverChanged?(token, false) }
        guard let provider = info.itemProviders(for: [widgetDragType]).first,
              let expected = editor.activeToken,
              let location = LockScreenWidgetSnapping.center(editor: editor, token: expected, canvasPointer: info.location,
                                                            transform: transform, trash: trash),
              editor.beginDrop(token: expected) else { return false }
        provider.loadDataRepresentation(forTypeIdentifier: widgetDragType.identifier) { data, error in
            Task { @MainActor in
                // A late payload must neither clear hover nor animate a newer drag.
                guard editor.activeToken == expected else { return }
                let before = trash ? selectedPlacement(token: expected) : nil
                editor.completeDrop(token: expected, data: data, error: error, center: location, trash: trash)
                if let before, editor.error == nil, let after = editor.configuration,
                   !after.placements.contains(where: { $0.identity == before.identity }) {
                    trashDeleted?(expected)
                }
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

/// Passive dots use exactly the same display-point grid as drag quantization.
private struct LockScreenPreviewGrid: View {
    let transform: LockScreenWidgetCanvasTransform

    var body: some View {
        Canvas { context, size in
            var dots = Path()
            for point in LockScreenWidgetGrid(transform: transform).canvasPoints() {
                dots.addEllipse(in: CGRect(x: point.x - 0.8, y: point.y - 0.8, width: 1.6, height: 1.6))
            }
            context.fill(dots, with: .color(.white.opacity(0.18)))
            var axes = Path()
            axes.move(to: CGPoint(x: size.width / 2, y: 0))
            axes.addLine(to: CGPoint(x: size.width / 2, y: size.height))
            axes.move(to: CGPoint(x: 0, y: size.height / 2))
            axes.addLine(to: CGPoint(x: size.width, y: size.height / 2))
            context.stroke(axes, with: .color(.white.opacity(0.28)), lineWidth: 1)
        }
    }
}

@MainActor
private struct LockScreenPreviewReferences: View {
    let policy: LockScreenWidgetGeometryPolicy
    // The local directory is queried once, never from the clock's timeline closure.
    private let account = LockScreenPreviewAccount.current

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            let scale = size.height / 900
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                VStack(spacing: 0) {
                    Text(timeline.date, format: .dateTime.weekday(.wide).month(.wide).day())
                        .font(.system(size: 30 * scale, weight: .medium))
                    Text(timeline.date, format: .dateTime.hour().minute())
                        .font(.system(size: 126 * scale, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                }
                .position(x: size.width * policy.predictedClock.midX,
                          y: size.height * policy.predictedClock.midY)
            }
            VStack(spacing: 12 * scale) {
                Group {
                    if let image = account.image {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: "person.crop.circle.fill")
                            .resizable().scaledToFit().foregroundStyle(.white.opacity(0.75))
                    }
                }
                .frame(width: 90 * scale, height: 90 * scale)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.2), lineWidth: 1))
                Text(account.name)
                    .font(.system(size: 24 * scale, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.6)
                    .frame(maxWidth: size.width * policy.predictedAuthentication.width)
            }
            .position(x: size.width * policy.predictedAuthentication.midX,
                      y: size.height * policy.predictedAuthentication.midY)
        }
        .foregroundStyle(.white.opacity(0.92))
        .shadow(color: .black.opacity(0.2), radius: 2, y: 1)
    }
}

/// Supported local account APIs only; no shell, network or desktop wallpaper lookup.
@MainActor
private struct LockScreenPreviewAccount {
    let name: String
    let image: NSImage?

    static let current: Self = {
        let fullName = NSFullUserName().trimmingCharacters(in: .whitespacesAndNewlines)
        let loginName = NSUserName()
        var image: NSImage?
        if let node = try? ODNode(session: ODSession.default(), type: UInt32(kODNodeTypeLocalNodes)),
           let record = try? node.record(withRecordType: kODRecordTypeUsers, name: loginName,
                                        attributes: [kODAttributeTypeJPEGPhoto, kODAttributeTypePicture]) {
            if let photos = try? record.values(forAttribute: kODAttributeTypeJPEGPhoto),
               let data = photos.first as? Data {
                image = NSImage(data: data)
            }
            if image == nil,
               let pictures = try? record.values(forAttribute: kODAttributeTypePicture),
               let path = pictures.first as? String, path.hasPrefix("/"), !path.hasPrefix("/Network/") {
                image = NSImage(contentsOfFile: path)
            }
        }
        return Self(name: fullName.isEmpty ? (loginName.isEmpty ? String(localized: "Local user") : loginName) : fullName,
                    image: image)
    }()
}

/// Self-contained template image, drawn once without assets, network or providers.
@MainActor
private enum LockScreenPreviewTemplate {
    static let image = NSImage(size: NSSize(width: 720, height: 450), flipped: false) { rect in
        let top = NSColor(srgbRed: 56 / 255, green: 63 / 255, blue: 75 / 255, alpha: 1)
        let bottom = NSColor(srgbRed: 19 / 255, green: 20 / 255, blue: 29 / 255, alpha: 1)
        NSGradient(starting: top, ending: bottom)?.draw(in: rect, angle: -90)
        return true
    }
}
