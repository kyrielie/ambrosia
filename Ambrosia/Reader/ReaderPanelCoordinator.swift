// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation
import SwiftUI

/// Layout, floating-panel lifecycle, and TOC-assembly helpers for reader sidebars
/// (annotation sidebar and table of contents sidebar).
@MainActor
enum ReaderPanelCoordinator {

    enum DockEdge {
        case leading
        case trailing

        func preferredX(screenRect: NSRect, width: CGFloat) -> CGFloat {
            switch self {
            case .leading:
                return screenRect.minX - width
            case .trailing:
                return screenRect.maxX
            }
        }
    }

    struct FloatingPanelHandles<Content: View> {
        let panel: NSPanel
        let hostingView: NSHostingView<Content>
        let appearanceSync: AmbrosiaWindowAppearanceSync
        let observers: [NSObjectProtocol]
    }

    static let defaultPanelWidth: CGFloat = 280
    static let defaultStyleMask: NSWindow.StyleMask = [.titled, .closable, .resizable]

    // swiftlint:disable:next function_parameter_count
    static func clampedPanelFrame(
        preferredX: CGFloat,
        preferredY: CGFloat,
        width: CGFloat,
        contentHeight: CGFloat,
        styleMask: NSWindow.StyleMask,
        visibleFrame: NSRect?
    ) -> NSRect {
        let initialContent = CGRect(x: preferredX, y: preferredY, width: width, height: contentHeight)
        var frame = NSPanel.frameRect(forContentRect: initialContent, styleMask: styleMask)
        guard let visibleFrame else { return frame }
        frame.size.height = min(frame.height, visibleFrame.height)
        frame.origin.x = min(
            max(frame.origin.x, visibleFrame.minX),
            max(visibleFrame.minX, visibleFrame.maxX - frame.width)
        )
        frame.origin.y = min(
            max(frame.origin.y, visibleFrame.minY),
            max(visibleFrame.minY, visibleFrame.maxY - frame.height)
        )
        return frame
    }

    // swiftlint:disable:next function_parameter_count
    static func openFloatingPanel<Content: View>(
        title: String,
        rootView: Content,
        edge: DockEdge,
        width: CGFloat = defaultPanelWidth,
        styleMask: NSWindow.StyleMask = defaultStyleMask,
        screenRect: NSRect,
        parentWindow: NSWindow,
        visibleFrame: NSRect?,
        onSync: @escaping @MainActor (NSPanel) -> Void,
        onWillClose: @escaping @MainActor () -> Void
    ) -> FloatingPanelHandles<Content> {
        let hosting = NSHostingView(rootView: rootView)
        // Invariant 9: sizingOptions = [] lets Auto Layout (the panel's content
        // layout pass) own the hosting view's size. Without this NSHostingView
        // reports its SwiftUI intrinsic size, fights the window layout, and
        // collapses the panel.
        hosting.sizingOptions = []

        let frame = clampedPanelFrame(
            preferredX: edge.preferredX(screenRect: screenRect, width: width),
            preferredY: screenRect.minY,
            width: width,
            contentHeight: screenRect.height,
            styleMask: styleMask,
            visibleFrame: visibleFrame
        )
        let contentRect = NSPanel.contentRect(forFrameRect: frame, styleMask: styleMask)

        let panel = NSPanel(
            contentRect: contentRect,
            styleMask: styleMask,
            backing: .buffered,
            defer: false
        )
        panel.title = title
        panel.isFloatingPanel = true
        panel.contentView = hosting
        let appearanceSync = AmbrosiaWindowAppearanceSync(window: panel, scope: .reader)
        parentWindow.addChildWindow(panel, ordered: .above)
        panel.orderFront(nil)

        let nc = NotificationCenter.default
        let move = nc.addObserver(forName: NSWindow.didMoveNotification, object: parentWindow, queue: .main) { [weak panel] _ in
            MainActor.assumeIsolated {
                guard let panel else { return }
                onSync(panel)
            }
        }
        let resize = nc.addObserver(forName: NSWindow.didResizeNotification, object: parentWindow, queue: .main) { [weak panel] _ in
            MainActor.assumeIsolated {
                guard let panel else { return }
                onSync(panel)
            }
        }
        let close = nc.addObserver(forName: NSWindow.willCloseNotification, object: panel, queue: .main) { _ in
            MainActor.assumeIsolated {
                onWillClose()
            }
        }

        return FloatingPanelHandles(
            panel: panel,
            hostingView: hosting,
            appearanceSync: appearanceSync,
            observers: [move, resize, close]
        )
    }

    static func syncFloatingPanel(
        _ panel: NSPanel?,
        edge: DockEdge,
        screenRect: NSRect?,
        visibleFrame: NSRect?
    ) {
        guard let panel, panel.isVisible, let screenRect else { return }
        let newFrame = clampedPanelFrame(
            preferredX: edge.preferredX(screenRect: screenRect, width: panel.frame.width),
            preferredY: screenRect.minY,
            width: panel.frame.width,
            contentHeight: screenRect.height,
            styleMask: panel.styleMask,
            visibleFrame: visibleFrame
        )
        if panel.frame != newFrame {
            panel.setFrame(newFrame, display: panel.frame.size != newFrame.size)
        }
    }

    static func detachPanel(_ panel: NSPanel?) {
        guard let panel, panel.isVisible else { return }
        panel.parent?.removeChildWindow(panel)
        panel.orderOut(nil)
    }

    static func removeObservers(_ observers: [NSObjectProtocol]) {
        observers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    static func buildGlobalTOC(
        target: ReadingTarget,
        workParsers: [EPUBParser],
        spineMap: SeriesSpineMap
    ) -> [TOCPanelEntry] {
        guard !workParsers.isEmpty else { return [] }
        var seriesWorks: [CalibreBook]?
        if case .series(let series) = target { seriesWorks = series.works }

        var result: [TOCPanelEntry] = []
        for (workIndex, parser) in workParsers.enumerated() {
            let workTitle = seriesWorks.flatMap { works in
                works.indices.contains(workIndex) ? works[workIndex].displayTitle : nil
            }
            for entry in parser.toc {
                guard let globalIndex = spineMap.globalIndex(
                    workIndex: workIndex,
                    localIndex: entry.spineIndex
                ) else { continue }
                result.append(TOCPanelEntry(
                    id: "\(workIndex)-\(entry.id)",
                    title: entry.title,
                    spineIndex: globalIndex,
                    depth: entry.depth,
                    workTitle: workTitle,
                    fragment: entry.fragment
                ))
            }
        }
        return result
    }

    static func scrollModeTOCJumpScript(spineIndex: Int, fragmentLiteral: String?) -> String {
        if let fragmentLiteral {
            return """
            (function() {
                var frag = \(fragmentLiteral);
                var el = document.getElementById(frag) ||
                         document.getElementsByName(frag)[0] ||
                         document.querySelector('[data-spine-index=\"\(spineIndex)\"]');
                if (el) {
                    el.scrollIntoView({ behavior: 'smooth', block: 'start' });
                }
            })();
            """
        }
        return """
        (function() {
            var el = document.querySelector('[data-spine-index=\"\(spineIndex)\"]');
            if (el) {
                el.scrollIntoView({ behavior: 'smooth', block: 'start' });
            }
        })();
        """
    }
}
