// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("BookRowDisplayModel & Shared Row Stats")
struct BookRowDisplayModelTests {

    @Test("LibraryStats.chipItems emits canonical ordered chips and deduplicates identical updatedDate")
    func statsChipItems() {
        let complete = LibraryStats(
            chapterText: "10/10 ch",
            isComplete: true,
            wordText: "50k words",
            publishedText: "2026-01-01",
            updatedText: "2026-01-01"
        )
        #expect(complete.chipItems == [
            LibraryStatChipItem(label: "10/10 ch", systemImage: "checkmark.circle"),
            LibraryStatChipItem(label: "50k words", systemImage: "text.word.spacing"),
            LibraryStatChipItem(label: "Pub 2026-01-01", systemImage: "calendar")
        ])

        let wip = LibraryStats(
            chapterText: "3/? ch",
            isComplete: false,
            wordText: "12k words",
            publishedText: "2026-01-01",
            updatedText: "2026-02-15"
        )
        #expect(wip.chipItems == [
            LibraryStatChipItem(label: "3/? ch", systemImage: "clock"),
            LibraryStatChipItem(label: "12k words", systemImage: "text.word.spacing"),
            LibraryStatChipItem(label: "Pub 2026-01-01", systemImage: "calendar"),
            LibraryStatChipItem(label: "Upd 2026-02-15", systemImage: "arrow.triangle.2.circlepath")
        ])
    }

    @Test("TagPillDisplay classifies platonic vs romantic relationships and caps overflow cleanly")
    func tagPillClassificationAndCapping() {
        #expect(TagPillDisplay.relationshipRole(for: "Alice & Bob") == .platonicRelationship)
        #expect(TagPillDisplay.relationshipRole(for: "Alice/Bob") == .relationship)

        let pills = (1...35).map {
            TagPillDisplay(label: "Tag \($0)", field: .tag, role: .freeform)
        }
        let capped = TagPillDisplay.capped(pills, max: 30)
        #expect(capped.shown.count == 30)
        #expect(capped.hiddenCount == 5)
    }

    @Test("RowClickPolicy only handles single clicks and RowDescriptionLimit truncates with ellipsis")
    func clickPolicyAndDescriptionCap() {
        #expect(RowClickPolicy.shouldHandle(clickCount: 0))
        #expect(RowClickPolicy.shouldHandle(clickCount: 1))
        #expect(!RowClickPolicy.shouldHandle(clickCount: 2))

        let capped = RowDescriptionLimit.capped("abcdefghij", limit: 6)
        #expect(capped == "abcde\u{2026}")
    }
}
