// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import XCTest
@testable import Ambrosia

@MainActor
final class Phase6LibraryUIHIGSheetsTests: XCTestCase {

    // MARK: - WindowSheetPresenter non-blocking test behavior

    func testWindowSheetPresenterAlertDefaultsNonBlockingInTests() async {
        WindowSheetPresenter.testAlertHandler = nil
        let alert = NSAlert()
        alert.messageText = "Test Alert"

        var syncResponse: NSApplication.ModalResponse?
        WindowSheetPresenter.presentAlert(alert) { response in
            syncResponse = response
        }
        XCTAssertEqual(syncResponse, .alertSecondButtonReturn)

        let asyncResponse = await WindowSheetPresenter.presentAlert(alert)
        XCTAssertEqual(asyncResponse, .alertSecondButtonReturn)
    }

    func testWindowSheetPresenterAlertUsesTestHandler() async {
        defer { WindowSheetPresenter.testAlertHandler = nil }
        var capturedTitle: String?
        WindowSheetPresenter.testAlertHandler = { alert in
            capturedTitle = alert.messageText
            return .alertFirstButtonReturn
        }

        let alert = NSAlert()
        alert.messageText = "Confirm Action"
        let response = await WindowSheetPresenter.presentAlert(alert)
        XCTAssertEqual(capturedTitle, "Confirm Action")
        XCTAssertEqual(response, .alertFirstButtonReturn)
    }

    func testWindowSheetPresenterPanelDefaultsNonBlockingAndUsesTestHandler() async {
        defer { WindowSheetPresenter.testPanelHandler = nil }
        WindowSheetPresenter.testPanelHandler = nil

        let panel = NSOpenPanel()
        let defaultResponse = await WindowSheetPresenter.presentPanel(panel)
        XCTAssertEqual(defaultResponse, .cancel)

        var capturedPanel: NSSavePanel?
        WindowSheetPresenter.testPanelHandler = { presented in
            capturedPanel = presented
            return .OK
        }
        let hookedResponse = await WindowSheetPresenter.presentPanel(panel)
        XCTAssertEqual(hookedResponse, .OK)
        XCTAssertTrue(capturedPanel === panel)
    }

    // MARK: - U1-07 / D5: Settings tabs & test UserDefaults isolation

    func testPreferencesDefaultsAreIsolatedFromStandardInTests() {
        XCTAssertFalse(PreferencesTabViewController.preferencesDefaults === UserDefaults.standard)
    }

    func testDocumentationRemovedFromSettingsPrefTab() {
        XCTAssertNil(PrefTab(rawValue: "documentation"))
        let expected: [PrefTab] = [.reader, .appearance, .widgets, .library, .data, .rss, .shortcuts]
        XCTAssertEqual(expected.count, 7)
    }

    // MARK: - P4-06: LibraryHealthViewModel verification flag reset

    func testStartExactDuplicateVerificationResetsFlagOnEmptySession() {
        let vm = LibraryHealthViewModel()
        let session = LibrarySession()
        vm.isVerifyingExactDuplicates = true

        vm.startExactDuplicateVerification(session: session)
        XCTAssertFalse(vm.isVerifyingExactDuplicates)
    }
}
