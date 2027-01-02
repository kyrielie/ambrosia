// SPDX-License-Identifier: GPL-3.0-only
import AO3EPUBKit
import Foundation

/// Pure navigation and internal-link resolution helper extracted from
/// `ReaderViewController` so EPUB TOC/footnote routing, scroll-target scripts,
/// and cross-book navigation stay decoupled from AppKit view-controller state.
enum ReaderNavigationRouter {

    struct InternalLinkTarget: Equatable, Sendable {
        let targetIndex: Int
        let fragment: String?
    }

    static let debugConsoleBridgeScript: String = """
    (function() {
      if (window.__ambrosiaConsoleBridgeInstalled) return;
      window.__ambrosiaConsoleBridgeInstalled = true;
      const oldLog = console.log;
      console.log = function() {
        try { window.webkit.messageHandlers.consoleLog.postMessage(Array.from(arguments).join(" ")); } catch(e) {}
        oldLog.apply(console, arguments);
      };
    })();
    """

    /// Resolves an in-book `file://` link (from a TOC chapter, footnote, etc.)
    /// against the active work's EPUB spine by filename and optional fragment.
    static func resolveInternalLink(
        _ url: URL,
        currentSpineIndex: Int,
        spineMap: SeriesSpineMap,
        workParsers: [EPUBParser],
        workImageBaseURLs: [URL]
    ) -> InternalLinkTarget? {
        guard let ref = spineMap.ref(atGlobalIndex: currentSpineIndex),
              workParsers.indices.contains(ref.workIndex) else { return nil }
        let workParser = workParsers[ref.workIndex]
        let requestedFilename = url.lastPathComponent
        let fragment = url.fragment

        let isBaseDir: Bool = {
            guard workImageBaseURLs.indices.contains(ref.workIndex) else { return false }
            let baseURL = workImageBaseURLs[ref.workIndex]
            let basePath = baseURL.standardized.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let urlPath = url.standardized.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            return basePath == urlPath || url.path.isEmpty || url.path == "/"
        }()

        let currentLocalIndex = ref.localIndex
        let currentItemFilename = URL(fileURLWithPath: workParser.spine[currentLocalIndex].href).lastPathComponent
        let isCurrentDocument = isBaseDir || requestedFilename == currentItemFilename || requestedFilename.isEmpty

        let targetIndex: Int?
        if let localIndex = workParser.spine.firstIndex(where: {
            URL(fileURLWithPath: $0.href).lastPathComponent == requestedFilename
        }) {
            targetIndex = spineMap.globalIndex(workIndex: ref.workIndex, localIndex: localIndex)
        } else if isCurrentDocument || fragment != nil {
            targetIndex = currentSpineIndex
        } else {
            targetIndex = nil
        }

        guard let targetIndex else { return nil }
        return InternalLinkTarget(targetIndex: targetIndex, fragment: fragment)
    }

    /// Builds scroll-mode JS to jump to an internal fragment or global spine section.
    @MainActor
    static func scrollModeJumpScript(targetIndex: Int, fragment: String?) -> String {
        if let fragment {
            let escaped = ReaderWebViewBridge.jsStringLiteral(fragment)
            return """
            (function() {
                var el = document.getElementById(\(escaped));
                if (!el) el = document.querySelector('[data-spine-index="\(targetIndex)"]');
                if (el) el.scrollIntoView({ block: 'start' });
            })();
            """
        }
        return """
        (function() {
            var el = document.querySelector('[data-spine-index="\(targetIndex)"]');
            if (el) el.scrollIntoView({ block: 'start' });
        })();
        """
    }

    @MainActor
    static func openAmbrosiaBook(
        targetID: Int,
        library: CalibreLibrary?,
        openInPlace: ((CalibreBook) -> Void)?,
        openBookWindow: @escaping (CalibreBook) -> Void
    ) async {
        guard let calibre = library else { return }
        guard let book = await calibre.books(
            ids: [targetID],
            offset: 0,
            limit: 1,
            sort: .title,
            ascending: true,
            context: "series-inline-nav"
        ).first else { return }
        if let openInPlace {
            openInPlace(book)
        } else {
            openBookWindow(book)
        }
    }
}
