import AppKit
import SwiftUI

enum SheetSizingMode {
    case intrinsic
    case fixed(NSSize)
    case resizable(min: NSSize?, initial: NSSize?)
}

/// Unified AppKit sheet presentation for SwiftUI views hosted inside `NSWindowController`s.
extension NSWindowController {
    @MainActor
    func presentSwiftUISheet<Content: View>(
        _ content: Content,
        sizing: SheetSizingMode,
        onEnd: (() -> Void)? = nil
    ) {
        guard let window, window.attachedSheet == nil else { return }
        let wrapped = content
            .ambrosiaWindowStyling(role: .window, scope: .library)
            .preventInitialButtonFocus()
        let host = NSHostingController(rootView: wrapped)
        switch sizing {
        case .intrinsic:
            host.sizingOptions = [.preferredContentSize]
        case .fixed:
            host.sizingOptions = []
        case .resizable:
            host.sizingOptions = [.minSize]
        }
        let sheetWindow = NSWindow(contentViewController: host)
        let appearanceSync = AmbrosiaWindowAppearanceSync(window: sheetWindow, scope: .library)
        switch sizing {
        case .intrinsic:
            sheetWindow.styleMask = [.titled, .closable]
        case .fixed(let size):
            sheetWindow.styleMask = [.titled, .closable]
            sheetWindow.setContentSize(size)
        case .resizable(let minSize, let initialSize):
            sheetWindow.styleMask = [.titled, .closable, .resizable]
            if let initialSize {
                sheetWindow.setContentSize(initialSize)
            }
            if let minSize {
                sheetWindow.minSize = minSize
            }
        }
        sheetWindow.initialFirstResponder = nil
        window.beginSheet(sheetWindow) { _ in
            appearanceSync.stop()
            onEnd?()
        }
    }

    @MainActor
    func presentSwiftUISheet<Content: View>(
        _ content: Content,
        size: NSSize? = nil,
        minSize: NSSize? = nil,
        resizable: Bool = false,
        onEnd: (() -> Void)? = nil
    ) {
        let sizing: SheetSizingMode
        if resizable {
            sizing = .resizable(min: minSize, initial: size)
        } else if let size {
            sizing = .fixed(size)
        } else {
            sizing = .intrinsic
        }
        presentSwiftUISheet(content, sizing: sizing, onEnd: onEnd)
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
    private static var inFlightTask: Task<Void, Never>?

    @MainActor
    static func present(
        book: CalibreBook,
        ao3Record: AO3MetadataRecord?,
        session: LibrarySession?,
        in window: NSWindow,
        onFilterTag: ((String, FilterField) -> Void)? = nil,
        onOpenInReader: (() -> Void)? = nil
    ) {
        guard window.attachedSheet == nil else { return }
        let libraryRoot = session?.activePath.map(URL.init(fileURLWithPath:))
        let epubURL = libraryRoot.flatMap { book.epubURL(libraryRoot: $0) }

        if let ao3Record {
            inFlightTask?.cancel()
            inFlightTask = nil
            let infoVC = BookInfoViewController(
                book: book,
                ao3: ao3Record,
                epubURL: epubURL,
                session: session,
                onFilterTag: onFilterTag,
                onOpenInReader: onOpenInReader
            )
            window.contentViewController?.presentAsSheet(infoVC)
            return
        }

        inFlightTask?.cancel()
        inFlightTask = Task { @MainActor [weak window] in
            defer { inFlightTask = nil }
            guard let window, !Task.isCancelled else { return }
            let metaDB = session?.metaDB
            let fetchedAO3 = (try? await metaDB?.ao3MetadataStore.ao3Metadata(for: [book.id]))?[book.id]
            guard !Task.isCancelled, window.attachedSheet == nil else { return }
            let infoVC = BookInfoViewController(
                book: book,
                ao3: fetchedAO3,
                epubURL: epubURL,
                session: session,
                onFilterTag: onFilterTag,
                onOpenInReader: onOpenInReader
            )
            window.contentViewController?.presentAsSheet(infoVC)
        }
    }
}

extension BookInfoPresenter {
    /// Standard library-window entry point that wires tag-filter navigation and
    /// reader opening through `LibraryWindowController` and `LibraryRouter`.
    @MainActor
    static func presentFromLibrary(
        book: CalibreBook,
        ao3Record: AO3MetadataRecord? = nil,
        session: LibrarySession?,
        in window: NSWindow?
    ) {
        guard let targetWindow = window ?? LibraryRouter.shared.libraryWindowController?.window ?? NSApp.keyWindow else {
            return
        }
        let libraryWC = targetWindow.windowController as? LibraryWindowController
        present(
            book: book,
            ao3Record: ao3Record,
            session: session,
            in: targetWindow,
            onFilterTag: libraryWC.map { wc in
                { [weak wc] tag, field in
                    wc?.filterLibraryByTag(tag, field: field)
                }
            },
            onOpenInReader: {
                LibraryRouter.shared.openReaderWindow(book: book)
            }
        )
    }
}
