// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import Testing
@testable import Ambrosia

@Suite("ReaderPanelCoordinator")
@MainActor
struct ReaderPanelCoordinatorTests {

    @Test("clampedPanelFrame clamps origin and height within visibleFrame bounds")
    func panelFrameClamping() {
        let visible = NSRect(x: 0, y: 0, width: 1200, height: 700)
        let frame = ReaderPanelCoordinator.clampedPanelFrame(
            preferredX: 1500,
            preferredY: -200,
            width: 320,
            contentHeight: 900,
            styleMask: [.titled, .closable],
            visibleFrame: visible
        )
        #expect(frame.height <= visible.height)
        #expect(frame.minX >= visible.minX)
        #expect(frame.maxX <= visible.maxX)
        #expect(frame.minY >= visible.minY)
        #expect(frame.maxY <= visible.maxY)
    }

    @Test("buildGlobalTOC returns empty array when no parsers are loaded")
    func emptyParsersTOC() {
        let book = CalibreBook(id: 1, title: "Empty", relativePath: "A/Empty", authors: ["Author"])
        let toc = ReaderPanelCoordinator.buildGlobalTOC(
            target: .singleBook(book),
            workParsers: [],
            spineMap: SeriesSpineMap(workIDs: [], spineCounts: [])
        )
        #expect(toc.isEmpty)
    }
}
