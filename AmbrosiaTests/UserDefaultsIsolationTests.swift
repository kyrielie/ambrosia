// SPDX-License-Identifier: GPL-3.0-only
import AmbrosiaShared
import XCTest
@testable import Ambrosia

final class UserDefaultsIsolationTests: XCTestCase {

    func testWidgetPreferencesUsesIsolatedSuiteDuringTests() {
        XCTAssertFalse(
            WidgetPreferences.userDefaults === UserDefaults.standard,
            "WidgetPreferences must use an isolated UserDefaults suite during tests"
        )
        let originalStandard = UserDefaults.standard.object(forKey: "widget.onThisDayOnly")
        let savedTestValue = WidgetPreferences.onThisDayOnly
        defer { WidgetPreferences.onThisDayOnly = savedTestValue }

        WidgetPreferences.onThisDayOnly = !savedTestValue
        XCTAssertEqual(WidgetPreferences.onThisDayOnly, !savedTestValue)
        XCTAssertEqual(
            UserDefaults.standard.object(forKey: "widget.onThisDayOnly") as? Bool,
            originalStandard as? Bool,
            "UserDefaults.standard must not be modified by WidgetPreferences during tests"
        )
    }

    func testWidgetRatingAndStylePreferencesUseIsolatedSuiteDuringTests() {
        XCTAssertFalse(
            WidgetRatingCeilingPreference.userDefaults === UserDefaults.standard,
            "WidgetRatingCeilingPreference must use an isolated suite during tests"
        )
        XCTAssertFalse(
            WidgetDefaultStylePreference.userDefaults === UserDefaults.standard,
            "WidgetDefaultStylePreference must use an isolated suite during tests"
        )

        let originalCeiling = UserDefaults.standard.string(forKey: WidgetAppGroup.ratingCeilingKey)
        let originalStyle = UserDefaults.standard.string(forKey: WidgetAppGroup.defaultStyleKey)
        let savedCeiling = WidgetRatingCeilingPreference.current()
        let savedStyle = WidgetDefaultStylePreference.current()
        defer {
            WidgetRatingCeilingPreference.set(savedCeiling)
            WidgetDefaultStylePreference.set(savedStyle)
        }

        WidgetRatingCeilingPreference.set(.general)
        WidgetDefaultStylePreference.set(.ao3)

        XCTAssertEqual(WidgetRatingCeilingPreference.current(), .general)
        XCTAssertEqual(WidgetDefaultStylePreference.current(), .ao3)
        XCTAssertEqual(
            UserDefaults.standard.string(forKey: WidgetAppGroup.ratingCeilingKey),
            originalCeiling
        )
        XCTAssertEqual(
            UserDefaults.standard.string(forKey: WidgetAppGroup.defaultStyleKey),
            originalStyle
        )
    }

    func testWidgetSnapshotCursorUsesIsolatedSuiteDuringTests() {
        XCTAssertFalse(
            WidgetSnapshotStore.cursorDefaults === UserDefaults.standard,
            "WidgetSnapshotStore.cursorDefaults must use an isolated suite during tests"
        )
        let key = "test.isolation.cursor.\(UUID().uuidString)"
        defer { WidgetSnapshotStore.cursorDefaults.removeObject(forKey: key) }

        let next = WidgetSnapshotStore.incrementCursor(forKey: key, by: 3)
        XCTAssertEqual(next, 3)
        XCTAssertEqual(WidgetSnapshotStore.cursor(forKey: key), 3)
        XCTAssertNil(UserDefaults.standard.object(forKey: key))
    }

    func testLocalFeedServerAndSearchSnapshotUseIsolatedSuitesDuringTests() {
        XCTAssertFalse(
            LocalFeedServer.preferencesDefaults === UserDefaults.standard,
            "LocalFeedServer.preferencesDefaults must use an isolated suite during tests"
        )
        XCTAssertFalse(
            CurrentSearchSnapshot.userDefaults === UserDefaults.standard,
            "CurrentSearchSnapshot must use an isolated suite during tests"
        )

        let hash = "test_hash_\(UUID().uuidString)"
        let key = CurrentSearchSnapshot.defaultsKey(libraryHash: hash)
        defer { CurrentSearchSnapshot.userDefaults.removeObject(forKey: key) }

        let snapshot = CurrentSearchSnapshot(
            calibreIDs: [1, 2, 3],
            publishedAt: "2026-12-11T00:00:00Z",
            label: "Test"
        )
        snapshot.save(libraryHash: hash)
        XCTAssertEqual(CurrentSearchSnapshot.load(libraryHash: hash)?.calibreIDs, [1, 2, 3])
        XCTAssertNil(UserDefaults.standard.data(forKey: key))
    }

    @MainActor
    func testFilterPopupAndCalibreCLIBridgeUseIsolatedSuitesDuringTests() {
        XCTAssertFalse(
            AO3FilterPopupWindowController.userDefaults === UserDefaults.standard,
            "AO3FilterPopupWindowController must use an isolated suite during tests"
        )
        XCTAssertFalse(
            CalibreCLIBridge.userDefaults === UserDefaults.standard,
            "CalibreCLIBridge must use an isolated suite during tests"
        )
    }
}
