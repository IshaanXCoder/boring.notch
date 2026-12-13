// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

//
//  FileShareView.swift
//  boringNotch
//
//  Created by Alexander on 2025-09-24.
//

import AppKit
import Defaults
import SwiftUI
import UniformTypeIdentifiers

struct FileShareView: View {
    let dropInteraction: DropInteractionState
    var compact: Bool = false
    @StateObject private var quickShare = QuickShareService.shared
    @Default(.quickShareProvider) var quickShareProvider: String

    @State private var hostView: NSView?
    @State private var interactionNonce: UUID = .init()
    @State private var isProcessing = false

    private var selectedProvider: QuickShareProvider {
        quickShare.availableProviders.first(where: { $0.id == quickShareProvider }) ?? .systemShareMenu
    }

    var body: some View {
        @Bindable var interaction = dropInteraction

        dropArea
            .background(NSViewHost(view: $hostView))
            .onDrop(of: [.fileURL, .url, .utf8PlainText, .plainText, .data, .image], isTargeted: $interaction.dropZoneTargeting) { providers in
                interactionNonce = .init()
                interaction.dropEvent = true
                Task { await handleDrop(providers) }
                return true
            }
            .onTapGesture {
                Task {
                    await handleClick()
                }
            }
    }

    private var dropArea: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16)
                .fill(
                    LinearGradient(colors: [Color.black.opacity(0.35), Color.black.opacity(0.20)], startPoint: .topLeading, endPoint: .bottomTrailing)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16)
                        .stroke(
                            dropInteraction.dropZoneTargeting
                                ? Color.accentColor.opacity(0.9)
                                : Color.white.opacity(0.1),
                            style: StrokeStyle(lineWidth: 3, lineCap: .round, dash: [10])
                        )
                )
                .shadow(color: Color.black.opacity(0.6), radius: 6, x: 0, y: 2)

            // Content
            VStack(spacing: compact ? 6 : 10) {
                ZStack {
                    if selectedProvider.id != QuickShareProvider.airDropId {
                        Circle()
                            .fill(Color.white.opacity(
                                dropInteraction.dropZoneTargeting ? 0.11 : 0.09
                            ))
                            .frame(width: compact ? 40 : 55, height: compact ? 40 : 55)
                    }
                    Group {
                        if selectedProvider.id == QuickShareProvider.airDropId {
                            GeometryReader { geometry in
                                let center = CGPoint(x: geometry.size.width / 2, y: geometry.size.height / 2)
                                let unit = min(geometry.size.width, geometry.size.height) / 34
                                Path { path in
                                    for radius in [6.0, 10.5, 15.0] {
                                        path.move(to: CGPoint(x: center.x + radius * unit / sqrt(2), y: center.y + radius * unit / sqrt(2)))
                                        path.addArc(center: center, radius: radius * unit, startAngle: .degrees(45), endAngle: .degrees(135), clockwise: true)
                                    }
                                }
                                .stroke(Color.blue, style: StrokeStyle(lineWidth: 2 * unit, lineCap: .round))
                                Circle()
                                    .fill(Color.blue)
                                    .frame(width: 4 * unit, height: 4 * unit)
                                    .position(center)
                            }
                            .accessibilityLabel("AirDrop")
                        } else if let icon = quickShare.icon(for: selectedProvider.id, size: 34) {
                            Image(nsImage: icon)
                                .resizable().scaledToFit()
                        } else {
                            Image(systemName: "square.and.arrow.up")
                        }
                    }
                    .frame(
                        width: selectedProvider.id == QuickShareProvider.airDropId ? 22 : (compact ? 24 : 34),
                        height: selectedProvider.id == QuickShareProvider.airDropId ? 22 : (compact ? 24 : 34)
                    )
                        .foregroundStyle(
                            dropInteraction.dropZoneTargeting ? Color.accentColor : Color.gray
                        )
                        .scaleEffect(
                            dropInteraction.dropZoneTargeting ? 1.06 : 1.0
                        )
                        .animation(.spring(response: 0.36, dampingFraction: 0.7), value: dropInteraction.dropZoneTargeting)
                }

                Text(selectedProvider.id)
                    .font(.system(compact ? .callout : .title3, design: .rounded))
                    .fontWeight(.medium)
                    .foregroundStyle(.gray)
                    .multilineTextAlignment(.center)
                    .lineLimit(compact ? 2 : nil)
            }
            .padding(compact ? 6 : 18)

            // Loading overlay
            if isProcessing || quickShare.isPickerOpen {
                RoundedRectangle(cornerRadius: 16)
                    .fill(.black.opacity(0.3))
                    .overlay(
                        ProgressView()
                            .progressViewStyle(CircularProgressViewStyle(tint: .white))
                            .scaleEffect(0.8)
                    )
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: 16))
    }

    // MARK: - Actions

    private func handleDrop(_ providers: [NSItemProvider]) async {
        isProcessing = true
        defer { isProcessing = false }
        await quickShare.shareDroppedFiles(providers, using: selectedProvider, from: hostView)
    }

    private func handleClick() async {
        await quickShare.showFilePicker(for: selectedProvider, from: hostView)
    }
}

// MARK: - Host NSView extractor for anchoring share sheet

private struct NSViewHost: NSViewRepresentable {
    @Binding var view: NSView?

    func makeNSView(context: Context) -> NSView {
        let v = NSView(frame: .zero)
        DispatchQueue.main.async { self.view = v }
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async { self.view = nsView }
    }
}
