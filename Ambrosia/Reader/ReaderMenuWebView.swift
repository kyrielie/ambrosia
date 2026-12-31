import AppKit
import WebKit

// MARK: - WeakScriptMessageHandler
//
// WKUserContentController.add(_:name:) retains its handler strongly. Registering
// `self` (a view controller) directly creates a closed reference cycle:
// ReaderViewController -> WKWebView -> configuration -> userContentController -> self.
// Registering this weak-referencing proxy instead avoids that cycle regardless of
// whether every future registration site remembers to call
// removeScriptMessageHandler(forName:) during teardown.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?

    init(target: WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(controller, didReceive: message)
    }
}

// MARK: - ReaderMenuWebView

class ReaderMenuWebView: WKWebView {

    weak var viewController: ReaderViewController?

    // Arrow keys and spacebar are consumed by WKWebView for its own scrolling
    // before keyDown ever reaches the view controller. In scroll mode we want
    // Up/Down for vertical paging, so we intercept them here. In paginated
    // mode, page turns are handled by ReaderViewController's local
    // NSEvent keyDown monitor (installKeyDownMonitor) instead of here — that
    // monitor runs before WebKit's own default keyboard-scroll action fires,
    // which this override alone cannot prevent (see keyDownMonitor's doc
    // comment). Do not duplicate that handling here.
    override func keyDown(with event: NSEvent) {
        guard let vc = viewController else {
            super.keyDown(with: event)
            return
        }
        if vc.currentMode == .scroll {
            switch event.keyCode {
            case 126:
                scrollPageVertically(multiplier: -0.9)
                return
            case 125:
                scrollPageVertically(multiplier: 0.9)
                return
            case 123: // ← Left Arrow: previous page (matches toolbar arrow)
                vc.goToPreviousPage()
                return
            case 124: // → Right Arrow: next page (matches toolbar arrow)
                vc.goToNextPage()
                return
            default:
                super.keyDown(with: event)
                return
            }
        }
        super.keyDown(with: event)
    }

    func scrollPageVertically(multiplier: CGFloat) {
        let distance = max(80, bounds.height * abs(multiplier))
        let direction = multiplier < 0 ? -distance : distance
        ReaderWebBridge.ephemeral(for: self).evaluate("window.scrollBy({ top: \(Int(direction)), left: 0, behavior: 'auto' });")
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        let titlesToStrip: Set<String> = ["Copy Link with Highlight", "Share\u{2026}", "Share..."]
        for item in menu.items where titlesToStrip.contains(item.title) {
            menu.removeItem(item)
        }

        guard let vc = viewController else { super.willOpenMenu(menu, with: event); return }
        let menuPoint = convert(event.locationInWindow, from: nil)
        vc.setPendingMenuAnchorPoint(menuPoint)

        let prefs = ReaderPreferences.shared.contextMenu
        var idx = 0

        if prefs.showSearchInBrowser {
            let item = NSMenuItem(title: "Search in Browser",
                                  action: #selector(ReaderViewController.searchInBrowser),
                                  keyEquivalent: "")
            item.target = vc
            menu.insertItem(item, at: idx); idx += 1
        }

        if prefs.showAddAnnotation {
            let item = NSMenuItem(title: "Add Annotation\u{2026}",
                                  action: #selector(ReaderViewController.addAnnotationFromSelection),
                                  keyEquivalent: "")
            item.target = vc
            menu.insertItem(item, at: idx); idx += 1
        }

        let shareItem = NSMenuItem(title: "Copy Quote",
                                   action: #selector(ReaderViewController.shareSelection),
                                   keyEquivalent: "")
        shareItem.target = vc
        menu.insertItem(shareItem, at: idx); idx += 1

        if idx > 0 { menu.insertItem(.separator(), at: idx) }

        super.willOpenMenu(menu, with: event)
    }
}
