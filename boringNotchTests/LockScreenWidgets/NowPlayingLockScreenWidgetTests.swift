// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).

import AppKit
import Combine
import SwiftUI
import XCTest
@testable import boringNotch

@MainActor
final class NowPlayingLockScreenWidgetTests: XCTestCase {
    private final class Music: NowPlayingLockScreenWidgetModel {
        @Published var songTitle = "A Track"
        @Published var artistName = "An Artist"
        @Published var albumArt = NSImage(size: .init(width: 80, height: 80))
        @Published var isPlaying = true
        @Published var isPlayerIdle = false
        var songDuration: TimeInterval = 200
        var elapsed: TimeInterval = 50
        var actions: [String] = []
        func estimatedPlaybackPosition(at date: Date) -> TimeInterval { elapsed }
        func playPause() { actions.append("playPause") }
        func previousTrack() { actions.append("previous") }
        func nextTrack() { actions.append("next") }
    }
    private typealias Provider = NowPlayingLockScreenWidgetProvider<Music>
    private typealias Controller = NSHostingController<NowPlayingLockScreenWidgetView<Music>>

    private func context(purpose: LockScreenWidgetContext.Purpose = .preview) -> LockScreenWidgetContext {
        .init(variantID: "standard", purpose: purpose,
              displayID: purpose == .lockScreen ? UUID().uuidString : nil,
              contentSize: .init(width: 400, height: 168), appearance: .default)
    }

    func testOneQualifiedOfferingAndFixedVariantWithRetainedProvider() throws {
        let registry = LockScreenWidgetRegistry()
        weak var provider: Provider?
        do {
            let source = Provider(music: Music())
            provider = source
            source.register(in: registry)
        }
        XCTAssertNotNil(provider)
        let offering = try XCTUnwrap(registry.offerings.first)
        XCTAssertEqual(registry.offerings.count, 1)
        XCTAssertEqual(offering.provenance, .builtIn)
        XCTAssertEqual(offering.id, .init(providerID: "builtin.now-playing", widgetID: "now-playing"))
        XCTAssertEqual(offering.descriptor.variants, [
            .init(id: "standard", title: "Standard", width: 400, height: 168)
        ])
        try offering.descriptor.validate()
        let identity = try XCTUnwrap(registry.mountIdentity(for: offering.id, context: context()))
        provider?.register(in: registry)
        XCTAssertEqual(registry.mountIdentity(for: offering.id, context: context()), identity)
        let wrongSize = LockScreenWidgetContext(variantID: "standard", purpose: .preview, displayID: nil,
                                                contentSize: .init(width: 400, height: 112), appearance: .default)
        XCTAssertNil(registry.mountIdentity(for: offering.id, context: wrongSize))
        XCTAssertNil(provider?.lockScreenWidgetController(id: "other", context: context(), expected: Provider.descriptor))
        registry.remove(providerID: offering.id.providerID)
        XCTAssertNil(provider)
    }

    func testNamedAppearanceReachesBuiltInPreviewAndSecureControllers() throws {
        let registry = LockScreenWidgetRegistry()
        Provider(music: Music()).register(in: registry)
        for purpose in [LockScreenWidgetContext.Purpose.preview, .lockScreen] {
            for variant in [5, 11, 19] {
                let request = LockScreenWidgetContext(variantID: "standard", purpose: purpose,
                    displayID: purpose == .lockScreen ? UUID().uuidString : nil,
                    contentSize: .init(width: 400, height: 168),
                    appearance: .init(material: .liquidGlass, tint: LockScreenWidgetAppearance.default.tint,
                                      liquidGlassVariant: variant))
                let identity = try XCTUnwrap(registry.mountIdentity(for: Provider.identity, context: request))
                let controller = try XCTUnwrap(registry.mount(identity).content as? Controller)
                XCTAssertEqual(controller.rootView.appearance.effectiveLiquidGlassVariant.rawValue, variant)
                XCTAssertEqual(controller.rootView.appearance, try request.appearance.swiftUIAppearance())
            }
        }
    }

    func testTransportDispatchAndIdlePreviewSuppression() throws {
        let music = Music()
        let appearance = try LockScreenWidgetAppearance.default.swiftUIAppearance()
        let secure = NowPlayingLockScreenWidgetView(music: music, appearance: appearance, interactive: true)
        let preview = NowPlayingLockScreenWidgetView(music: music, appearance: appearance, interactive: false)
        for action in [NowPlayingLockScreenWidgetView<Music>.Transport.previous, .playPause, .next] {
            preview.dispatch(action)
            secure.dispatch(action)
        }
        XCTAssertEqual(music.actions, ["previous", "playPause", "next"])
        XCTAssertEqual(secure.progress(at: .now).fraction, 0.25)
        music.isPlaying = false
        music.isPlayerIdle = true
        secure.dispatch(.playPause)
        XCTAssertEqual(music.actions.count, 3)
        XCTAssertEqual(secure.artist, "")
        XCTAssertEqual(secure.progress(at: .now).elapsed, 0)
        XCTAssertEqual(secure.progress(at: .now).duration, 0)
    }

    func testInvalidProgressClampsOnlyDisplayAndFormatsHours() {
        typealias Progress = NowPlayingLockScreenWidgetProgress
        for duration in [Double(0), -1, .nan, .infinity, -.infinity] {
            let progress = Progress(duration: duration, elapsed: 50, hasPlayback: true)
            XCTAssertEqual(progress.fraction, 0)
            XCTAssertEqual(progress.elapsed, 0)
            XCTAssertEqual(progress.duration, 0)
        }
        for elapsed in [Double(-1), .nan, .infinity, -.infinity] {
            XCTAssertEqual(Progress(duration: 100, elapsed: elapsed, hasPlayback: true).elapsed, 0)
        }
        XCTAssertEqual(Progress(duration: 100, elapsed: 120, hasPlayback: true).fraction, 1)
        XCTAssertEqual(Progress(duration: 100, elapsed: 50, hasPlayback: false).fraction, 0)
        XCTAssertEqual(Progress.time(59.9), "0:59")
        XCTAssertEqual(Progress.time(3631), "1:00:31")
        for time in [Double.nan, .infinity, -.infinity, -1, 0] {
            XCTAssertEqual(Progress.time(time), "0:00")
        }
        XCTAssertFalse(Progress.time(Double.greatestFiniteMagnitude).isEmpty)
    }

    func testIndependentPreviewAndSecureMountsReadLiveModelWithoutRemountAndHideIdleCache() throws {
        let registry = LockScreenWidgetRegistry(), music = Music()
        Provider(music: music).register(in: registry)
        let previewID = try XCTUnwrap(registry.mountIdentity(for: Provider.identity, context: context()))
        let secureID = try XCTUnwrap(registry.mountIdentity(for: Provider.identity, context: context(purpose: .lockScreen)))
        let preview = registry.mount(previewID), secure = registry.mount(secureID)
        let first = try XCTUnwrap(preview.content as? Controller)
        let second = try XCTUnwrap(secure.content as? Controller)
        XCTAssertFalse(first === second)
        XCTAssertFalse(preview.allowsSecureMouseButtons)
        XCTAssertTrue(secure.allowsSecureMouseButtons)
        XCTAssertFalse(previewID.allowsSecureMouseButtons)
        XCTAssertTrue(secureID.allowsSecureMouseButtons)
        XCTAssertTrue(first.rootView.music === music)
        XCTAssertTrue(second.rootView.music === music)
        XCTAssertEqual(first.rootView.title, "A Track")
        XCTAssertEqual(first.rootView.playbackState, "Playing")
        let newArt = NSImage(size: .init(width: 32, height: 32))
        music.songTitle = "Next Track"
        music.artistName = "Next Artist"
        music.albumArt = newArt
        music.isPlaying = false
        for controller in [first, second] {
            XCTAssertEqual(controller.rootView.title, "Next Track")
            XCTAssertEqual(controller.rootView.artist, "Next Artist")
            XCTAssertTrue(controller.rootView.music.albumArt === newArt)
            XCTAssertEqual(controller.rootView.playbackState, "Paused")
        }
        music.isPlayerIdle = true
        for controller in [first, second] {
            XCTAssertFalse(controller.rootView.hasPlayback)
            XCTAssertEqual(controller.rootView.title, "Not Playing")
            XCTAssertEqual(controller.rootView.playbackState, "No active playback")
        }
        music.isPlaying = true
        music.songTitle = " "
        music.artistName = ""
        XCTAssertEqual(first.rootView.title, "Unknown Title")
        XCTAssertEqual(first.rootView.artist, "Unknown Artist")
        XCTAssertTrue(first.rootView.hasPlayback)
        XCTAssertEqual(registry.mountIdentity(for: Provider.identity, context: context()), previewID)
        XCTAssertTrue(preview.content === first)
        XCTAssertTrue(secure.content === second)
        registry.remove(providerID: Provider.identity.providerID)
        XCTAssertNil(preview.content)
        XCTAssertNil(secure.content)
    }
}
