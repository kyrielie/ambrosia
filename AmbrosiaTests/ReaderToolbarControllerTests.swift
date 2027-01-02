// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import XCTest
@testable import Ambrosia

@MainActor
final class ReaderToolbarControllerTests: XCTestCase {

    func testToolbarIdentifierAndDefaultAllowedSetsMatchContract() {
        let controller = ReaderToolbarController()
        let toolbar = NSToolbar(identifier: ReaderToolbarController.toolbarIdentifier)

        XCTAssertEqual(ReaderToolbarController.toolbarIdentifier, "ReaderWindowToolbar")

        let defaults = controller.toolbarDefaultItemIdentifiers(toolbar)
        let allowed = controller.toolbarAllowedItemIdentifiers(toolbar)

        XCTAssertEqual(defaults, [
            .readerTOC,
            .readerSearch,
            .readerAnnotations,
            .flexibleSpace,
            .readerNavigation,
            .flexibleSpace,
            .readerLike,
            .readerReadLater,
            .readerInfo,
            .readerAppearance
        ])
        XCTAssertTrue(allowed.contains(.readerTOC))
        XCTAssertTrue(allowed.contains(.readerNavigation))
        XCTAssertTrue(allowed.contains(.readerAppearance))
        XCTAssertTrue(allowed.contains(.space))
    }

    func testNavigationItemCreationAndProgressUpdate() {
        let controller = ReaderToolbarController()
        let toolbar = NSToolbar(identifier: ReaderToolbarController.toolbarIdentifier)

        let navItem = controller.toolbar(
            toolbar,
            itemForItemIdentifier: .readerNavigation,
            willBeInsertedIntoToolbar: true
        )
        XCTAssertNotNil(navItem)
        XCTAssertNotNil(controller.pageLabel)
        XCTAssertNotNil(controller.prevButton)
        XCTAssertNotNil(controller.nextButton)

        controller.updatePageProgress("12 / 84", canGoPrev: true, canGoNext: false)
        XCTAssertEqual(controller.pageLabel?.stringValue, "12 / 84")
        XCTAssertEqual(controller.prevButton?.isEnabled, true)
        XCTAssertEqual(controller.nextButton?.isEnabled, false)
    }
}
