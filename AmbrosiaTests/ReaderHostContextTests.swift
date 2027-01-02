import Foundation
import XCTest
@testable import Ambrosia

@MainActor
final class ReaderHostContextTests: XCTestCase {
    func testDetachedContextHasNilDependenciesAndNoOpCallbacks() {
        let context = ReaderHostContext.detached
        XCTAssertNil(context.session)
        XCTAssertNil(context.metaDB)
        XCTAssertNil(context.library)
        XCTAssertNil(context.collectionStore)
        XCTAssertNil(context.libraryRootURL)
        XCTAssertNil(context.libraryPath)
        context.updateReaderMenuState()
    }

    func testReaderViewControllerRetainsInjectedContextMetaDB() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReaderHostContextTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let metaDB = try AmbrosiaMetaDB(libraryURL: tempDir)
        var menuUpdated = false
        let context = ReaderHostContext(
            metaDB: metaDB,
            libraryRootURL: tempDir,
            updateReaderMenuState: { menuUpdated = true }
        )
        let book = CalibreBook(
            id: 42,
            title: "Test Work",
            relativePath: "Author/Test Work (42)",
            authors: ["Author"]
        )
        let readerVC = ReaderViewController(book: book, hostContext: context)

        XCTAssertTrue(readerVC.hostContext.metaDB === metaDB)
        XCTAssertEqual(readerVC.hostContext.libraryPath, tempDir.path)
        readerVC.hostContext.updateReaderMenuState()
        XCTAssertTrue(menuUpdated)
    }

    func testDetachedAndIsolatedHostContextsProvideInjectedDependencies() {
        let detached = ReaderHostContext.detached
        XCTAssertNil(detached.activeLibraryPath())
        XCTAssertTrue(detached.preferences === ReaderHostContext.defaultPreferences)
        XCTAssertTrue(detached.themePaletteStore === ReaderHostContext.defaultThemePaletteStore)

        let tempURL = URL(fileURLWithPath: "/tmp/ambrosia-isolated-test")
        let isolated = ReaderHostContext.isolated(libraryRootURL: tempURL)
        XCTAssertEqual(isolated.libraryRootURL, tempURL)
        XCTAssertEqual(isolated.activeLibraryPath(), "/tmp/ambrosia-isolated-test")
    }
}
