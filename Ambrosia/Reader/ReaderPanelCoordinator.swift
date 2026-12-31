// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation

/// Pure layout and TOC-assembly helpers for floating reader panels
/// (annotation sidebar and table of contents sidebar).
@MainActor
enum ReaderPanelCoordinator {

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
}
