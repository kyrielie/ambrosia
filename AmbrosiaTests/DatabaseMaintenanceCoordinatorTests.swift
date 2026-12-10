import os
import XCTest
@testable import Ambrosia

@MainActor
final class DatabaseMaintenanceCoordinatorTests: XCTestCase {

    func testInitialState() {
        let coordinator = DatabaseMaintenanceCoordinator()
        XCTAssertFalse(coordinator.isMaintenanceInProgress)
        XCTAssertFalse(coordinator.isCompacting)
        XCTAssertFalse(coordinator.isIndexingFTS)
        XCTAssertFalse(coordinator.isIndexingSemantic)
        XCTAssertNil(coordinator.currentSummary)
        XCTAssertTrue(coordinator.activeOperations.isEmpty)
    }

    func testBeginAndEndOperation() async {
        let coordinator = DatabaseMaintenanceCoordinator()

        await coordinator.withMaintenance(kind: .compactAndVacuum, detail: "Calibre Library") {
            XCTAssertTrue(coordinator.isMaintenanceInProgress)
            XCTAssertTrue(coordinator.isCompacting)
            XCTAssertFalse(coordinator.isIndexingFTS)
            XCTAssertFalse(coordinator.isIndexingSemantic)
            XCTAssertEqual(coordinator.currentSummary, "Compacting and vacuuming databases")
        }

        XCTAssertFalse(coordinator.isMaintenanceInProgress)
        XCTAssertFalse(coordinator.isCompacting)
        XCTAssertNil(coordinator.currentSummary)
    }

    func testMultipleConcurrentOperations() async {
        let coordinator = DatabaseMaintenanceCoordinator()

        await coordinator.withMaintenance(kind: .compactAndVacuum, detail: "Lib1") {
            await coordinator.withMaintenance(kind: .indexingFTS, detail: "Lib2") {
                XCTAssertTrue(coordinator.isMaintenanceInProgress)
                XCTAssertTrue(coordinator.isCompacting)
                XCTAssertTrue(coordinator.isIndexingFTS)
                XCTAssertFalse(coordinator.isIndexingSemantic)

                guard let summary = coordinator.currentSummary else {
                    XCTFail("Expected non-nil currentSummary")
                    return
                }
                XCTAssertTrue(summary.contains("Compacting and vacuuming databases"))
                XCTAssertTrue(summary.contains("Indexing full-text search"))
            }

            XCTAssertTrue(coordinator.isMaintenanceInProgress)
            XCTAssertTrue(coordinator.isCompacting)
            XCTAssertFalse(coordinator.isIndexingFTS)
        }

        XCTAssertFalse(coordinator.isMaintenanceInProgress)
        XCTAssertFalse(coordinator.isIndexingFTS)
        XCTAssertNil(coordinator.currentSummary)
    }

    func testCancelAllTriggersRegisteredCallbacks() async {
        let coordinator = DatabaseMaintenanceCoordinator()

        let cancelledFlags = OSAllocatedUnfairLock(initialState: (first: false, second: false))

        await coordinator.withMaintenance(kind: .compactAndVacuum, detail: "Lib1", onCancel: {
            cancelledFlags.withLock { $0.first = true }
        }, work: {
            await coordinator.withMaintenance(kind: .indexingFTS, detail: "Lib2", onCancel: {
                cancelledFlags.withLock { $0.second = true }
            }, work: {
                coordinator.cancelAll()
            })
        })

        let flags = cancelledFlags.withLock { $0 }
        XCTAssertTrue(flags.first)
        XCTAssertTrue(flags.second)
    }

    func testWithMaintenanceScope() async {
        let coordinator = DatabaseMaintenanceCoordinator()

        await coordinator.withMaintenance(kind: .indexingFTS, detail: "Test") {
            XCTAssertTrue(coordinator.isMaintenanceInProgress)
            XCTAssertTrue(coordinator.isIndexingFTS)
        }

        XCTAssertFalse(coordinator.isMaintenanceInProgress)
        XCTAssertFalse(coordinator.isIndexingFTS)
    }

    func testWithMaintenanceScopeRethrows() async {
        let coordinator = DatabaseMaintenanceCoordinator()

        struct DummyError: Error {}

        do {
            try await coordinator.withMaintenance(kind: .compactAndVacuum, detail: "Test") {
                XCTAssertTrue(coordinator.isMaintenanceInProgress)
                throw DummyError()
            }
            XCTFail("Should have thrown error")
        } catch {
            XCTAssertTrue(error is DummyError)
        }

        XCTAssertFalse(coordinator.isMaintenanceInProgress)
        XCTAssertFalse(coordinator.isCompacting)
    }
}
