// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).

import AppKit
import SwiftUI

/// MusicManager conforms in the app; no additional observer or metadata cache.
@MainActor
protocol NowPlayingLockScreenWidgetModel: ObservableObject {
    var songTitle: String { get }
    var artistName: String { get }
    var albumArt: NSImage { get }
    var isPlaying: Bool { get }
    var isPlayerIdle: Bool { get }
    var songDuration: TimeInterval { get }
    func estimatedPlaybackPosition(at date: Date) -> TimeInterval
    func playPause()
    func previousTrack()
    func nextTrack()
}

/// Display-only values. Never writes back to the player or offers seeking.
struct NowPlayingLockScreenWidgetProgress {
    let duration: TimeInterval
    let elapsed: TimeInterval
    var fraction: Double { duration > 0 ? elapsed / duration : 0 }

    init(duration: TimeInterval, elapsed: TimeInterval, hasPlayback: Bool) {
        self.duration = hasPlayback && duration.isFinite && duration > 0 ? duration : 0
        self.elapsed = hasPlayback && elapsed.isFinite && elapsed > 0
            ? min(elapsed, self.duration) : 0
    }

    static func time(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds > 0 else { return "0:00" }
        let whole = floor(seconds)
        let minutes = Int((whole / 60).truncatingRemainder(dividingBy: 60))
        let remainder = Int(whole.truncatingRemainder(dividingBy: 60))
        if whole >= 3600 {
            return String(format: "%.0f:%02d:%02d", floor(whole / 3600), minutes, remainder)
        }
        return String(format: "%d:%02d", minutes, remainder)
    }
}

@MainActor
final class NowPlayingLockScreenWidgetProvider<Model: NowPlayingLockScreenWidgetModel>: LockScreenWidgetProvider {
    static var identity: LockScreenWidgetIdentity {
        .init(providerID: "builtin.now-playing", widgetID: "now-playing")
    }
    static var descriptor: LockScreenWidgetDescriptor {
        .init(id: identity.widgetID, title: "Now Playing", variants: [
            .init(id: "standard", title: "Standard", width: 400, height: 168)
        ])
    }

    private let music: Model
    init(music: Model) { self.music = music }

    func register(in registry: LockScreenWidgetRegistry) {
        registry.replace(providerID: Self.identity.providerID,
                         snapshot: .init(lockScreenWidgets: [Self.descriptor]), source: self,
                         allowsSecureMouseButtons: true)
    }

    func lockScreenWidgetController(id: String, context: LockScreenWidgetContext,
                                    expected: LockScreenWidgetDescriptor) -> NSViewController? {
        guard id == Self.identity.widgetID, expected == Self.descriptor,
              let variant = Self.descriptor.variants.first,
              (try? context.validate(for: variant)) != nil,
              let appearance = try? context.appearance.swiftUIAppearance() else { return nil }
        return NowPlayingLockScreenWidgetHostingController(rootView: NowPlayingLockScreenWidgetView(
            music: music, appearance: appearance, interactive: context.purpose == .lockScreen))
    }
}

/// First mouse is accepted without activating the application or requesting focus.
private final class NowPlayingLockScreenWidgetHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { false }
    override var mouseDownCanMoveWindow: Bool { false }
}

final class NowPlayingLockScreenWidgetHostingController<Model: NowPlayingLockScreenWidgetModel>:
    NSHostingController<NowPlayingLockScreenWidgetView<Model>> {
    override func loadView() {
        view = NowPlayingLockScreenWidgetHostingView(rootView: rootView)
    }
}

@MainActor
struct NowPlayingLockScreenWidgetView<Model: NowPlayingLockScreenWidgetModel>: View {
    @ObservedObject var music: Model
    let appearance: WidgetAppearance
    let interactive: Bool

    var hasPlayback: Bool { music.isPlaying || !music.isPlayerIdle }
    var title: String { hasPlayback ? nonempty(music.songTitle, fallback: "Unknown Title") : "Not Playing" }
    var artist: String { hasPlayback ? nonempty(music.artistName, fallback: "Unknown Artist") : "" }
    var playbackState: String { hasPlayback ? (music.isPlaying ? "Playing" : "Paused") : "No active playback" }

    enum Transport { case previous, playPause, next }
    func dispatch(_ action: Transport) {
        guard interactive, hasPlayback else { return }
        switch action {
        case .previous: music.previousTrack()
        case .playPause: music.playPause()
        case .next: music.nextTrack()
        }
    }

    func progress(at date: Date) -> NowPlayingLockScreenWidgetProgress {
        .init(duration: music.songDuration, elapsed: music.estimatedPlaybackPosition(at: date),
              hasPlayback: hasPlayback)
    }

    var body: some View {
        HStack(spacing: 18) {
            Group {
                if hasPlayback {
                    Image(nsImage: music.albumArt).resizable().scaledToFill()
                } else {
                    RoundedRectangle(cornerRadius: 12).fill(.white.opacity(0.1))
                        .overlay { Image(systemName: "music.note").font(.system(size: 32)) }
                }
            }
            .frame(width: 104, height: 104)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(artist).font(.system(size: 11)).foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1).padding(.top, 3)
                Spacer(minLength: 10)
                TimelineView(.periodic(from: .now, by: 1)) { timeline in
                    let value = progress(at: timeline.date)
                    VStack(spacing: 5) {
                        GeometryReader { geometry in
                            Capsule().fill(.white.opacity(0.25))
                                .overlay(alignment: .leading) {
                                    Capsule().fill(.white.opacity(0.9))
                                        .frame(width: geometry.size.width * value.fraction)
                                }
                        }
                        .frame(height: 4)
                        .accessibilityHidden(true)
                        HStack {
                            Text(NowPlayingLockScreenWidgetProgress.time(value.elapsed))
                            Spacer()
                            Text(NowPlayingLockScreenWidgetProgress.time(value.duration))
                        }
                        .font(.system(size: 10, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white.opacity(0.75))
                    }
                }
                HStack {
                    transport("backward.fill", label: "Previous track", action: .previous)
                    Spacer(minLength: 0)
                    transport(music.isPlaying && hasPlayback ? "pause.fill" : "play.fill",
                              label: music.isPlaying && hasPlayback ? "Pause" : "Play", action: .playPause)
                    Spacer(minLength: 0)
                    transport("forward.fill", label: "Next track", action: .next)
                }
                .padding(.top, 4)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(20)
        .frame(width: 400, height: 168)
        .foregroundStyle(.white)
        .widgetAppearance(material: appearance.material, tint: appearance.tint,
                          shape: RoundedRectangle(cornerRadius: 24),
                          liquidGlassVariant: appearance.effectiveLiquidGlassVariant,
                          liquidGlassCornerRadius: 24)
        .clipShape(RoundedRectangle(cornerRadius: 24))
    }

    private func transport(_ symbol: String, label: String, action: Transport) -> some View {
        Button { dispatch(action) } label: {
            Image(systemName: symbol).font(.system(size: 20, weight: .semibold))
                .frame(width: 44, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!interactive || !hasPlayback)
        .focusable(false)
        .accessibilityLabel(label)
    }

    private func nonempty(_ value: String, fallback: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? fallback : value
    }
}
