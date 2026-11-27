// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 Harsh Vardhan Goswami (@theboringhumane).
// Attribution applies to the extension platform contributions.

import XCTest
@testable import boringNotch

final class LowerMusicLabelTests: XCTestCase {
    func testTitleAndArtist() {
        XCTAssertEqual(LowerMusicLabel.format(title: "Song", artist: "Artist"), "Song - Artist")
    }

    func testTitleOnlyAndWhitespaceArtist() {
        XCTAssertEqual(LowerMusicLabel.format(title: "Song", artist: ""), "Song")
        XCTAssertEqual(LowerMusicLabel.format(title: "Song", artist: " \n\t"), "Song")
    }

    func testArtistOnly() {
        XCTAssertEqual(LowerMusicLabel.format(title: "", artist: "Artist"), "Artist")
        XCTAssertEqual(LowerMusicLabel.format(title: " \n", artist: "Artist"), "Artist")
    }

    func testEmpty() {
        XCTAssertEqual(LowerMusicLabel.format(title: "", artist: ""), "")
        XCTAssertEqual(LowerMusicLabel.format(title: " \n", artist: "\t"), "")
    }
}
