import Foundation

/// Pure Swift helper for non-destructive text-edit overlap pre-flight and
/// descending-offset shifting of downstream annotations.
enum TextReplacementOffsetShift {

    struct ShiftedRange: Equatable, Sendable {
        let id: UUID
        let startChar: Int
        let endChar: Int
    }

    /// Returns `true` if `[startChar, endChar)` overlaps any other annotation in the same spine item.
    static func hasOverlap(
        startChar: Int,
        endChar: Int,
        spineIndex: Int,
        annotations: [Annotation],
        excludingID: UUID
    ) -> Bool {
        annotations.contains { other in
            guard other.id != excludingID,
                  other.spineIndex == spineIndex else { return false }
            if other.isPointAnnotation {
                return other.startChar > startChar && other.startChar < endChar
            }
            return startChar < other.endChar && endChar > other.startChar
        }
    }

    /// Computes shifted ranges for all annotations strictly downstream of `editEnd`
    /// in the same spine item, sorted in descending `startChar` order so database
    /// updates never collide.
    static func downstreamShifts(
        editEnd: Int,
        delta: Int,
        spineIndex: Int,
        annotations: [Annotation],
        excludingID: UUID
    ) -> [ShiftedRange] {
        guard delta != 0 else { return [] }
        return annotations
            .filter { $0.id != excludingID && $0.spineIndex == spineIndex && $0.startChar >= editEnd }
            .sorted { $0.startChar > $1.startChar }
            .map { ann in
                ShiftedRange(
                    id: ann.id,
                    startChar: max(0, ann.startChar + delta),
                    endChar: max(0, ann.endChar + delta)
                )
            }
    }

    /// Maps a live-DOM UTF-16 range `[liveStart, liveEnd)` back into canonical
    /// unmodified-DOM coordinates by subtracting the cumulative length delta of
    /// active text replacements strictly preceding `liveStart` in the same spine item.
    static func toUnmodifiedRange(
        liveStart: Int,
        liveEnd: Int,
        spineIndex: Int,
        annotations: [Annotation]
    ) -> (startChar: Int, endChar: Int) {
        let edits = annotations
            .filter { !$0.isPointAnnotation && $0.spineIndex == spineIndex && $0.replacementText != nil }
            .sorted { $0.startChar < $1.startChar }
        var cumulativeDelta = 0
        for edit in edits {
            guard let repl = edit.replacementText else { continue }
            let renderedEnd = edit.startChar + cumulativeDelta + repl.utf16.count
            if renderedEnd <= liveStart {
                cumulativeDelta += repl.utf16.count - (edit.endChar - edit.startChar)
            } else {
                break
            }
        }
        return (
            startChar: max(0, liveStart - cumulativeDelta),
            endChar: max(0, liveEnd - cumulativeDelta)
        )
    }
}
