import JavaScriptCore
import XCTest
@testable import Ambrosia

final class ReaderScriptBundleTests: XCTestCase {
    func testAllBundledReaderScriptsLoadAndParseInJavaScriptCore() {
        let scripts: [(String, String)] = [
            ("pagination", ReaderScriptBundle.pagination),
            ("annotation-engine", ReaderScriptBundle.annotationEngine),
            ("selection-listener", ReaderScriptBundle.selectionListener),
            ("scroll-tracker", ReaderScriptBundle.scrollTracker)
        ]

        for (name, source) in scripts {
            XCTAssertFalse(source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, "\(name).js should not be empty")
            let context = JSContext()
            var syntaxError: String?
            context?.exceptionHandler = { _, value in
                syntaxError = value?.toString()
            }
            // Wrap in a function expression so top-level `window`/`document` accesses don't execute at parse time.
            context?.evaluateScript("(function() {\n\(source)\n});")
            XCTAssertNil(syntaxError, "\(name).js failed JavaScriptCore parse: \(syntaxError ?? "")")
        }
    }
}
