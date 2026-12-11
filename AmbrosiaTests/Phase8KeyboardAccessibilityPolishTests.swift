import XCTest
@testable import Ambrosia

final class Phase8KeyboardAccessibilityPolishTests: XCTestCase {

    // MARK: - EPUBFolderScanner Cancellation

    func testEPUBFolderScannerStopsImmediatelyWhenCancelled() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AmbrosiaScanCancelTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let epubA = tempDir.appendingPathComponent("work_a.epub")
        let epubB = tempDir.appendingPathComponent("work_b.epub")
        try Data("stub-a".utf8).write(to: epubA)
        try Data("stub-b".utf8).write(to: epubB)

        let discovered = EPUBFolderScanner.scan(rootURL: tempDir, isCancelled: { false })
        XCTAssertEqual(discovered.count, 2, "Expected both stub EPUBs when scan is not cancelled")

        let cancelled = EPUBFolderScanner.scan(rootURL: tempDir, isCancelled: { true })
        XCTAssertTrue(cancelled.isEmpty, "Expected empty result when scan is cancelled")
    }

    // MARK: - Reader Toolbar Dynamic Keybinding Tooltips

    @MainActor
    func testReaderToolbarTooltipTracksReboundKeyBindings() {
        let prefs = ReaderPreferences.shared
        let original = prefs.keyBindings[.showTOCSidebar]
        defer {
            if let original {
                prefs.keyBindings[.showTOCSidebar] = original
            } else {
                prefs.keyBindings.removeValue(forKey: .showTOCSidebar)
            }
        }

        let customBinding = KeyBinding(character: "t", modifiers: [.command, .shift])
        prefs.keyBindings[.showTOCSidebar] = customBinding
        let expected = "Table of Contents (\(customBinding.displayString))"
        XCTAssertEqual(
            ReaderWindowController.tooltip("Table of Contents", action: .showTOCSidebar),
            expected
        )

        prefs.keyBindings.removeValue(forKey: .showTOCSidebar)
        XCTAssertEqual(
            ReaderWindowController.tooltip("Table of Contents", action: .showTOCSidebar),
            "Table of Contents"
        )
    }

    // MARK: - ImportProgressWindowController Cancellation State

    @MainActor
    func testImportProgressWindowControllerStartsNotCancelled() {
        let controller = ImportProgressWindowController()
        XCTAssertFalse(controller.isCancelled)
    }
}
