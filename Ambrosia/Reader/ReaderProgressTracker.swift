// SPDX-License-Identifier: GPL-3.0-only
import Foundation

/// Pure progress, navigation-bound, spine-href, scroll-tracking JS, and
/// reading-session persistence helpers extracted from `ReaderViewController+Progress.swift`.
enum ReaderProgressTracker {

    static func normalizedSpineHref(_ href: String) -> String {
        let trimmed = href.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        var components: [String] = []
        for part in trimmed.split(separator: "/") {
            if part == "." || part.isEmpty { continue }
            if part == ".." {
                if !components.isEmpty { components.removeLast() }
            } else {
                components.append(String(part))
            }
        }
        return components.joined(separator: "/")
    }

    static func canGoPrevious(
        mode: ReadingMode,
        currentColumn: Int,
        currentSpineIndex: Int
    ) -> Bool {
        switch mode {
        case .paginated:
            return currentColumn > 0 || currentSpineIndex > 0
        case .scroll:
            return true
        }
    }

    static func canGoNext(
        mode: ReadingMode,
        currentColumn: Int,
        totalColumns: Int,
        currentSpineIndex: Int,
        totalSpineCount: Int
    ) -> Bool {
        switch mode {
        case .paginated:
            return currentColumn + 1 < totalColumns || currentSpineIndex + 1 < totalSpineCount
        case .scroll:
            return true
        }
    }

    // swiftlint:disable:next function_parameter_count
    static func makePageProgress(
        mode: ReadingMode,
        currentColumn: Int,
        totalColumns: Int,
        currentSpineIndex: Int,
        totalSpineCount: Int,
        totalReadPercent: Double?
    ) -> ReaderPageProgress {
        ReaderPageProgress(
            mode: mode,
            currentColumn: currentColumn,
            totalColumns: totalColumns,
            currentSpineIndex: currentSpineIndex,
            totalSpineCount: totalSpineCount,
            totalPercent: totalReadPercent ?? 0.0
        )
    }

    static func estimatedWholeBookPercent(
        globalIndex: Int,
        fraction: Double,
        spineMap: SeriesSpineMap
    ) -> Double {
        let clampedFraction = min(max(fraction, 0), 1)
        guard let ref = spineMap.ref(atGlobalIndex: globalIndex),
              let spineCount = spineMap.spineCount(forWorkIndex: ref.workIndex),
              spineCount > 0 else {
            return clampedFraction
        }
        let overallPercent = (Double(ref.localIndex) + clampedFraction) / Double(spineCount)
        return min(max(overallPercent, 0), 1)
    }

    static func restoreScrollPositionScript(globalIndex: Int, fraction: Double) -> String {
        let clampedFraction = max(0.0, min(1.0, fraction))
        return """
        (function() {
            var el = document.querySelector('section[data-spine-index="\(globalIndex)"]');
            if (!el) return;
            var targetY = el.offsetTop + \(clampedFraction) * (el.offsetHeight || 1);
            window.scrollTo(0, targetY);
        })();
        """
    }

    static func scrollToChapterScript(spineIndex: Int) -> String {
        """
        (function() {
            var el = document.querySelector('section[data-spine-index="\(spineIndex)"]');
            if (el) el.scrollIntoView({ behavior: 'smooth', block: 'start' });
        })();
        """
    }

    static func scrollTrackerInjectionScript(spineFractionJS: String) -> String {
        """
        (function() {
            \(spineFractionJS)
            var lastSentAt = 0;
            var lastSpine = -1;
            var lastPercentInt = -1;
            var trailingTimer = null;
            function sendPosition(force) {
                var doc = document.documentElement;
                var maxScroll = Math.max(1, doc.scrollHeight - window.innerHeight);
                var globalPercent = Math.max(0, Math.min(1, window.scrollY / maxScroll));
                var spine = ambrosiaSpineFraction(window.scrollY);
                var bestSection = spine.element || document.querySelector('section[data-spine-index="' + spine.spineIndex + '"]');
                var workEl = bestSection ? bestSection.closest('.ambrosia-work') : null;
                var reportedPercent = globalPercent;
                if (workEl) {
                    var workTop = workEl.offsetTop;
                    var workMax = Math.max(1, workEl.offsetHeight - window.innerHeight);
                    reportedPercent = Math.max(0, Math.min(1, (window.scrollY - workTop) / workMax));
                }
                var percentInt = Math.round(reportedPercent * 100);
                var now = Date.now();
                if (!force && spine.spineIndex === lastSpine && percentInt === lastPercentInt && (now - lastSentAt) < 200) {
                    return;
                }
                lastSentAt = now;
                lastSpine = spine.spineIndex;
                lastPercentInt = percentInt;
                window.webkit.messageHandlers.positionUpdate.postMessage(
                    JSON.stringify({
                        scrollY: window.scrollY,
                        percent: reportedPercent,
                        spineIndex: spine.spineIndex,
                        fraction: spine.fraction
                    })
                );
            }
            var ticking = false;
            window.addEventListener('scroll', function() {
                if (!ticking) {
                    window.requestAnimationFrame(function() {
                        sendPosition(false);
                        ticking = false;
                    });
                    ticking = true;
                }
                clearTimeout(trailingTimer);
                trailingTimer = setTimeout(function() { sendPosition(true); }, 200);
            }, { passive: true });
            sendPosition(true);
        })();
        """
    }

    static func saveScrollPositionScript(spineFractionJS: String) -> String {
        """
        (function() {
            \(spineFractionJS)
            var targetY = window.scrollY + 20;
            var spine = ambrosiaSpineFraction(targetY);
            var bestSection = spine.element || document.querySelector('section[data-spine-index="' + spine.spineIndex + '"]');
            var workRoot = ambrosiaWorkRootFor(bestSection || document.body);
            var indexObj = (window.ambrosiaAnnotationEngine && window.ambrosiaAnnotationEngine.buildTextIndex)
                ? window.ambrosiaAnnotationEngine.buildTextIndex(workRoot)
                : null;
            var allNodes = indexObj ? indexObj.nodes : null;
            var allOffsets = indexObj ? indexObj.offsets : null;
            var cumulative = indexObj ? indexObj.length : 0;
            if (!allNodes) {
                allNodes = [];
                allOffsets = [];
                var walker = document.createTreeWalker(workRoot, NodeFilter.SHOW_TEXT, null);
                var node;
                while ((node = walker.nextNode()) !== null) {
                    if (node.length === 0) continue;
                    allNodes.push(node);
                    allOffsets.push(cumulative);
                    cumulative += node.length;
                }
            }
            var nodes = [];
            var cumStarts = [];
            if (bestSection && workRoot !== bestSection) {
                for (var si = 0; si < allNodes.length; si++) {
                    if (bestSection.contains(allNodes[si])) {
                        nodes.push(allNodes[si]);
                        cumStarts.push(allOffsets[si]);
                    }
                }
            }
            if (nodes.length === 0) {
                nodes = allNodes;
                cumStarts = allOffsets;
            }
            if (nodes.length === 0) {
                return { spineIndex: spine.spineIndex, fraction: spine.fraction, charOffset: 0 };
            }
            function nodeBottom(n) {
                var r = document.createRange();
                r.selectNodeContents(n);
                var rect = r.getBoundingClientRect();
                return rect.bottom + window.scrollY;
            }
            function offsetBottom(n, lo) {
                var r = document.createRange();
                var clamped = Math.max(0, Math.min(lo, n.length));
                r.setStart(n, clamped);
                r.setEnd(n, clamped);
                var rect = r.getBoundingClientRect();
                return rect.bottom + window.scrollY;
            }
            var nLo = 0, nHi = nodes.length - 1;
            while (nLo < nHi) {
                var nMid = Math.floor((nLo + nHi) / 2);
                if (nodeBottom(nodes[nMid]) < targetY) nLo = nMid + 1; else nHi = nMid;
            }
            var sectionOrigin = cumStarts.length > 0 ? cumStarts[0] : 0;
            var targetNode = nodes[nLo];
            var baseCum = cumStarts[nLo];
            if (nodeBottom(targetNode) < targetY) {
                return {
                    spineIndex: spine.spineIndex,
                    fraction: spine.fraction,
                    charOffset: cumulative,
                    sectionCharOffset: Math.max(0, cumulative - sectionOrigin)
                };
            }
            var lo = 0, hi = targetNode.length;
            while (lo < hi) {
                var mid = Math.floor((lo + hi) / 2);
                if (offsetBottom(targetNode, mid) < targetY) lo = mid + 1; else hi = mid;
            }
            return {
                spineIndex: spine.spineIndex,
                fraction: spine.fraction,
                charOffset: baseCum + lo,
                sectionCharOffset: Math.max(0, (baseCum - sectionOrigin) + lo)
            };
        })();
        """
    }

    static func persistReadingPositions(_ states: [BookState], metaDB: AmbrosiaMetaDB) async {
        for state in states {
            do {
                try await metaDB.readingHistoryStore.updateReadingPosition(
                    calibreID: state.calibreID,
                    spineIndex: state.lastSpineIndex,
                    characterOffset: state.lastCharacterOffset,
                    scrollOffset: state.lastScrollOffset,
                    readPercent: state.totalReadPercent
                )
            } catch {
                try? await metaDB.maintenanceStore.logError(
                    subsystem: "Reader",
                    operation: "updateReadingPosition",
                    message: error.localizedDescription,
                    calibreID: state.calibreID
                )
            }
        }
    }

    static func syncReadingCollections(
        percent: Double,
        calibreID: Int,
        collectionStore: CollectionStore?
    ) async throws -> Bool {
        var collectionChanged = false
        if percent >= 1.0 {
            if try await collectionStore?.syncAutomatedCollection(
                collectionID: SystemCollectionID.finished,
                calibreID: calibreID,
                shouldBeMember: true
            ) == true { collectionChanged = true }
            if try await collectionStore?.syncAutomatedCollection(
                collectionID: SystemCollectionID.inProgress,
                calibreID: calibreID,
                shouldBeMember: false
            ) == true { collectionChanged = true }
        } else if percent > 0 {
            if try await collectionStore?.syncAutomatedCollection(
                collectionID: SystemCollectionID.inProgress,
                calibreID: calibreID,
                shouldBeMember: true
            ) == true { collectionChanged = true }
        }
        return collectionChanged
    }
}
