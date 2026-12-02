import Foundation

/// Loads bundled JavaScript assets from `Ambrosia/Resources/Reader/js/` once and caches them.
enum ReaderScriptBundle {
    static let pagination: String = loadJS("pagination")
    static let annotationEngine: String = loadJS("annotation-engine")
    static let selectionListener: String = loadJS("selection-listener")
    static let scrollTracker: String = loadJS("scroll-tracker")

    static func loadJS(_ name: String) -> String {
        let bundles = [Bundle.main, Bundle(for: ReaderViewController.self)]
        for bundle in bundles {
            if let url = bundle.url(forResource: name, withExtension: "js"),
               let contents = try? String(contentsOf: url, encoding: .utf8) {
                return contents
            }
        }
        assertionFailure("Missing bundled reader script: \(name).js")
        return ""
    }
}
