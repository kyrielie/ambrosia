// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

@MainActor
final class TaskSlotRegistryTests: XCTestCase {

    func testReplacingSlotCancelsPreviousTask() async {
        let registry = NamedTaskSlotRegistry()
        let first = registry.replace(slot: "load") {
            try? await Task.sleep(for: .seconds(60))
        }
        let second = registry.replace(slot: "load") {
            try? await Task.sleep(for: .seconds(60))
        }

        XCTAssertTrue(first.isCancelled)
        XCTAssertFalse(second.isCancelled)
        XCTAssertEqual(registry.activeSlots, ["load"])

        registry.cancelAll()
        XCTAssertTrue(second.isCancelled)
        XCTAssertTrue(registry.activeSlots.isEmpty)
    }

    func testCancelSingleSlotLeavesOtherSlotsActive() async {
        let registry = NamedTaskSlotRegistry()
        let load = registry.replace(slot: "load") {
            try? await Task.sleep(for: .seconds(60))
        }
        let search = registry.replace(slot: "searchDebounce") {
            try? await Task.sleep(for: .seconds(60))
        }

        registry.cancel(slot: "load")
        XCTAssertTrue(load.isCancelled)
        XCTAssertFalse(search.isCancelled)
        XCTAssertEqual(registry.activeSlots, ["searchDebounce"])

        registry.cancelAll()
        XCTAssertTrue(search.isCancelled)
    }

    func testDeinitCancelsRemainingTasks() async {
        var task: Task<Void, Never>?
        do {
            let registry = NamedTaskSlotRegistry()
            task = registry.replace(slot: "render") {
                try? await Task.sleep(for: .seconds(60))
            }
            XCTAssertFalse(task?.isCancelled ?? true)
        }
        XCTAssertTrue(task?.isCancelled ?? false)
    }
}
