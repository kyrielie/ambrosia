// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

@MainActor
final class Pass4LibraryUIFunctionalTests: XCTestCase {

    func testConsumeExportTriggerAlwaysResetsFlagWhenNoLibraryOpen() {
        let session = LibrarySession()
        let toolbar = LibraryToolbarState()
        toolbar.triggerEPUBExport = true

        let root = LibraryEPUBExportCoordinator.consumeExportTrigger(toolbarState: toolbar, session: session)
        XCTAssertNil(root)
        XCTAssertFalse(toolbar.triggerEPUBExport)
    }

    func testRowContentEpochIncrementsOnRebuildItems() {
        let session = LibrarySession()
        let toolbar = LibraryToolbarState()
        let controller = LibraryDisplayController(session: session, toolbarState: toolbar)

        let before = controller.rowContentEpoch
        controller.rebuildItems()
        let after = controller.rowContentEpoch

        XCTAssertGreaterThan(after, before)
    }
}
