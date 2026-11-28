import AppKit
import SwiftUI

/// Unified AppKit sheet presentation for SwiftUI views hosted inside `NSWindowController`s.
extension NSWindowController {
    @MainActor
    func presentSwiftUISheet<Content: View>(
        _ content: Content,
        size: NSSize? = nil,
        minSize: NSSize? = nil,
        resizable: Bool = false,
        onEnd: (() -> Void)? = nil
    ) {
        guard let window, window.attachedSheet == nil else { return }
        let wrapped = content
            .preferredColorScheme(ReaderPreferences.shared.resolvedLibraryColorScheme)
            .appAccentTint()
            .preventInitialButtonFocus()
        let host = NSHostingController(rootView: wrapped)
        let sheetWindow = NSWindow(contentViewController: host)
        sheetWindow.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
        sheetWindow.styleMask = resizable ? [.titled, .closable, .resizable] : [.titled, .closable]
        if let size {
            sheetWindow.setContentSize(size)
        }
        if let minSize {
            sheetWindow.minSize = minSize
        }
        sheetWindow.initialFirstResponder = nil
        window.beginSheet(sheetWindow) { _ in
            onEnd?()
        }
    }

    @MainActor
    func dismissAttachedSheet() {
        guard let window, let sheet = window.attachedSheet else { return }
        window.endSheet(sheet)
    }
}

/// Shared presenter for `BookInfoViewController` across Library and Reader windows.
enum BookInfoPresenter {
    @MainActor
    static func present(
        book: CalibreBook,
        ao3Record: AO3MetadataRecord?,
        session: LibrarySession?,
        in window: NSWindow
    ) {
        guard window.attachedSheet == nil else { return }
        let libraryRoot = session?.activePath.map(URL.init(fileURLWithPath:))
        let epubURL = libraryRoot.flatMap { book.epubURL(libraryRoot: $0) }

        if let ao3Record {
            let infoVC = BookInfoViewController(book: book, ao3: ao3Record, epubURL: epubURL)
            window.contentViewController?.presentAsSheet(infoVC)
            return
        }

        Task { @MainActor [weak window] in
            guard let window else { return }
            let metaDB = session?.metaDB
            let fetchedAO3 = (try? await metaDB?.ao3Metadata(for: [book.id]))?[book.id]
            guard window.attachedSheet == nil else { return }
            let infoVC = BookInfoViewController(book: book, ao3: fetchedAO3, epubURL: epubURL)
            window.contentViewController?.presentAsSheet(infoVC)
        }
    }
}
