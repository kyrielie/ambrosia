// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("LibraryDisplayControllerRowActions")
@MainActor
struct LibraryDisplayControllerRowActionsTests {

    @Test("activeCollectionFilterName returns collection only when a single equals rule is active")
    func activeCollectionFilterNameDetection() {
        let session = LibrarySession()
        let toolbar = LibraryToolbarState()
        let controller = LibraryDisplayController(session: session, toolbarState: toolbar)

        #expect(controller.activeCollectionFilterName == nil)

        var favExpr = FilterExpression()
        favExpr.groups = [
            FilterGroup(rules: [FilterRule(field: .collection, op: .equals, value: "Favorites")])
        ]
        toolbar.filterExpression = favExpr
        #expect(controller.activeCollectionFilterName == "Favorites")

        var multiExpr = FilterExpression()
        multiExpr.groups = [
            FilterGroup(rules: [
                FilterRule(field: .collection, op: .equals, value: "Favorites"),
                FilterRule(field: .collection, op: .equals, value: "Re-reads")
            ])
        ]
        toolbar.filterExpression = multiExpr
        #expect(controller.activeCollectionFilterName == nil)
    }
}
