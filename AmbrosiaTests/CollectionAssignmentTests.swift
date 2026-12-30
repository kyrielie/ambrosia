import XCTest
@testable import Ambrosia

@MainActor
final class CollectionAssignmentTests: XCTestCase {

    private var libraryRoot: URL!
    private var session: LibrarySession!

    override func setUp() async throws {
        libraryRoot = try CalibreTestFixture.makeTempLibraryRoot()
        session = LibrarySession()
        await session.open(url: libraryRoot)
    }

    override func tearDown() async throws {
        await session?.closeAndDrain()
        session = nil
        if let root = libraryRoot {
            try? FileManager.default.removeItem(at: root)
        }
        libraryRoot = nil
    }

    func testRapidTogglingReadLaterLeavesConsistentFinalState() async throws {
        guard let store = session.collectionStore else {
            XCTFail("CollectionStore was nil")
            return
        }

        let bookID = 1

        // Rapid click 1: add to Read Later
        CollectionAssignment.toggleReadLater(calibreIDs: [bookID], session: session)
        XCTAssertTrue(session.explicitReadLaterIDs.contains(bookID))

        // Rapid click 2: remove from Read Later
        CollectionAssignment.toggleReadLater(calibreIDs: [bookID], session: session)
        XCTAssertFalse(session.explicitReadLaterIDs.contains(bookID))

        // Rapid click 3: add to Read Later
        CollectionAssignment.toggleReadLater(calibreIDs: [bookID], session: session)
        XCTAssertTrue(session.explicitReadLaterIDs.contains(bookID))

        // Wait for debouncer (200ms) to settle and write to store
        let deadline = Date().addingTimeInterval(2.0)
        var members = try await store.members(of: SystemCollectionID.readLater)
        while !members.contains(bookID) && Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            members = try await store.members(of: SystemCollectionID.readLater)
        }
        XCTAssertTrue(members.contains(bookID))
        XCTAssertTrue(session.explicitReadLaterIDs.contains(bookID))

        // Rapid toggle off (off, on, off)
        CollectionAssignment.toggleReadLater(calibreIDs: [bookID], session: session)
        XCTAssertFalse(session.explicitReadLaterIDs.contains(bookID))

        CollectionAssignment.toggleReadLater(calibreIDs: [bookID], session: session)
        XCTAssertTrue(session.explicitReadLaterIDs.contains(bookID))

        CollectionAssignment.toggleReadLater(calibreIDs: [bookID], session: session)
        XCTAssertFalse(session.explicitReadLaterIDs.contains(bookID))

        let deadlineAfter = Date().addingTimeInterval(2.0)
        var membersAfter = try await store.members(of: SystemCollectionID.readLater)
        while membersAfter.contains(bookID) && Date() < deadlineAfter {
            try await Task.sleep(nanoseconds: 50_000_000)
            membersAfter = try await store.members(of: SystemCollectionID.readLater)
        }
        XCTAssertFalse(membersAfter.contains(bookID))
        XCTAssertFalse(session.explicitReadLaterIDs.contains(bookID))
    }

    func testMultiWorkLikeTogglePersistsAndRefreshesAsOneBatch() async throws {
        guard let store = session.collectionStore else {
            XCTFail("CollectionStore was nil")
            return
        }

        let calibreIDs = Array(1_001...1_050)
        var refreshCount = 0
        let refreshExp = expectation(description: "toggleLiked refresh completes")
        CollectionAssignment.toggleLiked(calibreIDs: calibreIDs, session: session) {
            refreshCount += 1
            refreshExp.fulfill()
        }

        XCTAssertTrue(Set(calibreIDs).isSubset(of: session.explicitLikedIDs))
        await fulfillment(of: [refreshExp], timeout: 2.0)

        XCTAssertEqual(refreshCount, 1)
        let persistedIDs = Set(try await store.likedIDs())
        XCTAssertTrue(Set(calibreIDs).isSubset(of: persistedIDs))
    }

    func testEffectiveMembershipIsStoredSeparatelyFromExplicitMembership() {
        session.explicitLikedIDs = [7, 8]
        session.explicitReadLaterIDs = [9]
        XCTAssertTrue(session.effectiveLikedIDs.isEmpty)
        XCTAssertTrue(session.effectiveReadLaterIDs.isEmpty)
    }

    func testOverlappingRapidBatchesPersistFinalPerWorkStates() async throws {
        guard let store = session.collectionStore else {
            XCTFail("CollectionStore was nil")
            return
        }

        var refreshCount = 0
        let refreshExp = expectation(description: "mixed toggleLiked refreshes complete")
        refreshExp.expectedFulfillmentCount = 2
        CollectionAssignment.toggleLiked(calibreIDs: [1_101, 1_102], session: session) {
            refreshCount += 1
            refreshExp.fulfill()
        }
        CollectionAssignment.toggleLiked(calibreIDs: [1_101], session: session) {
            refreshCount += 1
            refreshExp.fulfill()
        }

        await fulfillment(of: [refreshExp], timeout: 2.0)

        let persistedIDs = Set(try await store.likedIDs())
        XCTAssertFalse(persistedIDs.contains(1_101))
        XCTAssertTrue(persistedIDs.contains(1_102))
        XCTAssertEqual(refreshCount, 2)
    }

    func testLikeToggleBumpsCollectionVersionWithoutChangingVisibilityVersion() async throws {
        let isolatedSession = LibrarySession()
        let visibilityBefore = isolatedSession.visibilityVersion
        let collectionBefore = isolatedSession.collectionVersion
        CollectionAssignment.toggleLiked(calibreIDs: [1_201], session: isolatedSession)
        XCTAssertEqual(isolatedSession.collectionVersion, collectionBefore + 1)

        try await Task.sleep(nanoseconds: 500_000_000)

        XCTAssertEqual(isolatedSession.visibilityVersion, visibilityBefore)
        XCTAssertEqual(isolatedSession.collectionVersion, collectionBefore + 1)
    }

    func testCompletedBooksCountUnitesThreeSourcesAndDeduplicates() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("CompletedBooksCountTest-\(UUID().uuidString)")
        let metaDB = try AmbrosiaMetaDB(libraryURL: tempDir)
        let now = Date()
        let start = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
        let end = Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now

        // 1. Work 101 recorded via reading_history session
        let s1 = try await metaDB.startReadingSession(
            calibreID: 101,
            percentStart: 0.0,
            startedAt: start.addingTimeInterval(3600)
        )
        try await metaDB.updateReadingSession(
            id: s1,
            calibreID: 101,
            percentEnd: 1.0,
            endedAt: start.addingTimeInterval(7200)
        )

        // 2. Work 102 marked as Finished (collection membership)
        let store = CollectionStore(db: metaDB)
        try await store.bulkAdd(calibreIDs: [102], to: SystemCollectionID.finished)

        // 3. Work 103 recorded via book_state (e.g. quick Mark as Read)
        try await metaDB.markBookRead(calibreID: 103)

        // 4. Work 101 ALSO recorded in book_state (should deduplicate)
        try await metaDB.markBookRead(calibreID: 101)

        // Verify completedBooksCount counts 3 distinct works
        let count = try await metaDB.completedBooksCount(start: start, end: end)
        XCTAssertEqual(count, 3)
    }

    func testReadingStatsInsightsComputesFandomsShipsAndTropes() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ReadingStatsInsightsTest-\(UUID().uuidString)")
        let metaDB = try AmbrosiaMetaDB(libraryURL: tempDir)
        let now = Date()
        let start = Calendar.current.date(byAdding: .day, value: -7, to: now) ?? now
        let end = Calendar.current.date(byAdding: .day, value: 1, to: now) ?? now

        // Insert metadata for book 201: Romantic ship + Fandom A + Tropes
        let record201 = AO3MetadataRecord(
            storyURL: nil,
            workID: "201",
            authors: [AO3AuthorEntry(username: "AuthorA", pseud: nil, profileURL: nil, source: .byline)],
            kudosCount: 50,
            wordCount: 10000,
            chapterCurrent: 5,
            chapterTotal: 5,
            isComplete: true,
            language: "en",
            publishedDate: nil,
            updatedDate: nil,
            fandoms: ["Harry Potter"],
            relationships: ["Harry Potter/Draco Malfoy"],
            characters: [],
            additionalTags: ["Slow Burn", "Enemies to Lovers"],
            categories: [],
            ao3Collections: [],
            series: [],
            rating: "Explicit",
            warnings: [],
            extractedAt: "2026-11-05T00:00:00Z"
        )
        try await metaDB.insert(record201, calibreID: 201)

        // Insert metadata for book 202: Platonic friendship + Fandom B + Tropes
        let record202 = AO3MetadataRecord(
            storyURL: nil,
            workID: "202",
            authors: [AO3AuthorEntry(username: "AuthorB", pseud: nil, profileURL: nil, source: .byline)],
            kudosCount: 30,
            wordCount: 6000,
            chapterCurrent: 3,
            chapterTotal: 3,
            isComplete: true,
            language: "en",
            publishedDate: nil,
            updatedDate: nil,
            fandoms: ["Sherlock"],
            relationships: ["Sherlock Holmes & John Watson"],
            characters: [],
            additionalTags: ["Case Fic", "Slow Burn"],
            categories: [],
            ao3Collections: [],
            series: [],
            rating: "Teen And Up Audiences",
            warnings: [],
            extractedAt: "2026-11-05T00:00:00Z"
        )
        try await metaDB.insert(record202, calibreID: 202)

        // Record reading sessions for 201 and 202
        let s201 = try await metaDB.startReadingSession(
            calibreID: 201,
            percentStart: 0.0,
            startedAt: now.addingTimeInterval(-3600)
        )
        try await metaDB.updateReadingSession(
            id: s201,
            calibreID: 201,
            percentEnd: 1.0,
            endedAt: now
        )

        let s202 = try await metaDB.startReadingSession(
            calibreID: 202,
            percentStart: 0.0,
            startedAt: now.addingTimeInterval(-7200)
        )
        try await metaDB.updateReadingSession(
            id: s202,
            calibreID: 202,
            percentEnd: 1.0,
            endedAt: now.addingTimeInterval(-3600)
        )

        let insights = try await metaDB.readingStatsInsights(start: start, end: end)
        XCTAssertEqual(insights.totalWords, 16000)
        XCTAssertEqual(insights.totalWorks, 2)
        XCTAssertGreaterThan(insights.wordsPerHour, 0)

        // Fandoms
        XCTAssertEqual(insights.topFandoms.count, 2)
        XCTAssertEqual(insights.topFandoms.first?.name, "Harry Potter")
        XCTAssertEqual(insights.topFandoms.first?.words, 10000)

        // Relationships
        XCTAssertEqual(insights.topRelationships.count, 2)
        let romantic = insights.topRelationships.first { $0.name == "Harry Potter/Draco Malfoy" }
        XCTAssertNotNil(romantic)
        XCTAssertTrue(romantic?.isRomantic ?? false)

        let platonic = insights.topRelationships.first { $0.name == "Sherlock Holmes & John Watson" }
        XCTAssertNotNil(platonic)
        XCTAssertFalse(platonic?.isRomantic ?? true)

        // Tropes
        let slowBurn = insights.topTags.first { $0.name == "Slow Burn" }
        XCTAssertNotNil(slowBurn)
        XCTAssertEqual(slowBurn?.works, 2)
    }

    func testSortFieldUnifiedCasesAndRelevanceMapping() {
        let userCases = SortField.userFacingCases
        XCTAssertTrue(userCases.contains(.published))
        XCTAssertTrue(userCases.contains(.updated))
        XCTAssertTrue(userCases.contains(.title))
        XCTAssertTrue(userCases.contains(.kudos))
        XCTAssertTrue(userCases.contains(.relevance))

        // LastViewState backward compatibility for relevance and raw legacy strings
        var stateLegacySeries = LastViewState(sortField: .title, ascending: true, filterExpression: nil)
        stateLegacySeries.sortFieldRaw = "series"
        XCTAssertEqual(stateLegacySeries.sortField, .title)

        var stateLegacyAO3Pub = LastViewState(sortField: .title, ascending: true, filterExpression: nil)
        stateLegacyAO3Pub.sortFieldRaw = "ao3Published"
        XCTAssertEqual(stateLegacyAO3Pub.sortField, .title)

        var stateLegacyAO3Upd = LastViewState(sortField: .title, ascending: true, filterExpression: nil)
        stateLegacyAO3Upd.sortFieldRaw = "ao3Updated"
        XCTAssertEqual(stateLegacyAO3Upd.sortField, .title)

        let stateRelevance = LastViewState(sortField: .relevance, ascending: true, filterExpression: nil)
        XCTAssertEqual(stateRelevance.sortField, .title)
    }

    // MARK: - Shared reading-state and removal actions

    /// Polls until `condition` holds or the timeout elapses. The shared actions
    /// run in unstructured tasks, so tests wait on their observable effects.
    private func waitUntil(timeout: TimeInterval = 5, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() && Date() < deadline {
            try await Task.sleep(nanoseconds: 25_000_000)
        }
        XCTAssertTrue(condition(), "Condition not met within \(timeout)s")
    }

    func testMarkReadMovesBookToFinishedAndOutOfInProgress() async throws {
        guard let store = session.collectionStore, let metaDB = session.metaDB else {
            XCTFail("collectionStore or metaDB was nil")
            return
        }
        let bookID = 1
        try await store.syncAutomatedCollection(
            collectionID: SystemCollectionID.inProgress, calibreID: bookID, shouldBeMember: true
        )
        let versionBefore = session.collectionVersion

        var finishedCalled = false
        CollectionAssignment.markRead(calibreIDs: [bookID], session: session) { finishedCalled = true }
        try await waitUntil { finishedCalled }

        let finished = try await store.members(of: SystemCollectionID.finished)
        let inProgress = try await store.members(of: SystemCollectionID.inProgress)
        XCTAssertTrue(finished.contains(bookID))
        XCTAssertFalse(inProgress.contains(bookID))
        let state = await metaDB.bookState(for: bookID)
        XCTAssertEqual(state.totalReadPercent, 1.0, accuracy: 0.0001)
        XCTAssertGreaterThan(session.collectionVersion, versionBefore)
    }

    func testResetProgressClearsFinishedAndInProgressAndStoredProgress() async throws {
        guard let store = session.collectionStore, let metaDB = session.metaDB else {
            XCTFail("collectionStore or metaDB was nil")
            return
        }
        let bookID = 1
        try await metaDB.markBookRead(calibreID: bookID)
        try await store.syncAutomatedCollection(
            collectionID: SystemCollectionID.finished, calibreID: bookID, shouldBeMember: true
        )

        var finishedCalled = false
        CollectionAssignment.resetProgress(calibreIDs: [bookID], session: session) { finishedCalled = true }
        try await waitUntil { finishedCalled }

        let finished = try await store.members(of: SystemCollectionID.finished)
        let inProgress = try await store.members(of: SystemCollectionID.inProgress)
        XCTAssertFalse(finished.contains(bookID))
        XCTAssertFalse(inProgress.contains(bookID))
        let state = await metaDB.bookState(for: bookID)
        XCTAssertEqual(state.totalReadPercent, 0.0, accuracy: 0.0001)
    }

    func testRemoveFromCollectionRemovesOnlyTheRequestedBooksFromAManualCollection() async throws {
        guard let store = session.collectionStore else {
            XCTFail("CollectionStore was nil")
            return
        }
        let shelf = try await store.createCollection(name: "Test Shelf", calibreIDs: [1, 2])

        var refreshed = false
        CollectionAssignment.removeFromCollection(
            named: "Test Shelf", calibreIDs: [1], session: session
        ) { refreshed = true }
        try await waitUntil { refreshed }

        let members = try await store.members(of: shelf.id)
        XCTAssertEqual(Set(members), [2])
    }

    func testRemoveFromCollectionClearsFlagBackedLikedCollection() async throws {
        guard let store = session.collectionStore else {
            XCTFail("CollectionStore was nil")
            return
        }
        let bookID = 1
        _ = try await store.setWorkFlags(collectionID: SystemCollectionID.liked, desired: [bookID: true])
        let before = try await store.members(of: SystemCollectionID.liked)
        XCTAssertTrue(before.contains(bookID))

        var refreshed = false
        CollectionAssignment.removeFromCollection(
            named: "Liked", calibreIDs: [bookID], session: session
        ) { refreshed = true }
        try await waitUntil { refreshed }

        let after = try await store.members(of: SystemCollectionID.liked)
        XCTAssertFalse(after.contains(bookID))
    }

    func testRemoveFromCollectionWithUnknownNameDoesNothingAndDoesNotRefresh() async throws {
        var refreshed = false
        CollectionAssignment.removeFromCollection(
            named: "No Such Collection", calibreIDs: [1], session: session
        ) { refreshed = true }

        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertFalse(refreshed)
    }

    func testRemoveFromCollectionHandlesDuplicateCalibreIDs() async throws {
        guard let store = session.collectionStore else {
            XCTFail("CollectionStore was nil")
            return
        }
        _ = try await store.setWorkFlags(collectionID: SystemCollectionID.liked, desired: [1: true, 2: true])
        var refreshed = false
        CollectionAssignment.removeFromCollection(
            named: "Liked", calibreIDs: [1, 1, 2], session: session
        ) { refreshed = true }
        try await waitUntil { refreshed }

        let after = try await store.members(of: SystemCollectionID.liked)
        XCTAssertFalse(after.contains(1))
        XCTAssertFalse(after.contains(2))
    }

    func testMarkReadAndResetProgressBatchPersistAndNotifyOptimistically() async throws {
        guard let store = session.collectionStore, let metaDB = session.metaDB else {
            XCTFail("Session store or metaDB was nil")
            return
        }

        let targetIDs = [1, 2]
        var notifiedPercents: [Int: Double] = [:]
        let observer = NotificationCenter.default.addObserver(
            forName: .bookStateDidChange,
            object: nil,
            queue: .main
        ) { note in
            let id = note.userInfo?["calibreID"] as? Int
            let pct = note.userInfo?["totalReadPercent"] as? Double
            guard let id, let pct else { return }
            MainActor.assumeIsolated {
                notifiedPercents[id] = pct
            }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        var markDone = false
        CollectionAssignment.markRead(calibreIDs: targetIDs, session: session) {
            markDone = true
        }
        // Optimistic notification fires synchronously before SQLite persistence completes.
        XCTAssertEqual(notifiedPercents[1], 1.0)
        XCTAssertEqual(notifiedPercents[2], 1.0)

        try await waitUntil { markDone }
        let finishedMembers = Set(try await store.members(of: SystemCollectionID.finished))
        XCTAssertTrue(Set(targetIDs).isSubset(of: finishedMembers))
        let statesAfterMark = await metaDB.bookStates(for: targetIDs)
        XCTAssertEqual(statesAfterMark[1]?.totalReadPercent ?? 0, 1.0, accuracy: 0.001)
        XCTAssertEqual(statesAfterMark[2]?.totalReadPercent ?? 0, 1.0, accuracy: 0.001)

        var resetDone = false
        CollectionAssignment.resetProgress(calibreIDs: targetIDs, session: session) {
            resetDone = true
        }
        XCTAssertEqual(notifiedPercents[1], 0.0)
        XCTAssertEqual(notifiedPercents[2], 0.0)

        try await waitUntil { resetDone }
        let finishedAfterReset = Set(try await store.members(of: SystemCollectionID.finished))
        XCTAssertFalse(finishedAfterReset.contains(1))
        XCTAssertFalse(finishedAfterReset.contains(2))
        let statesAfterReset = await metaDB.bookStates(for: targetIDs)
        XCTAssertEqual(statesAfterReset[1]?.totalReadPercent ?? -1, 0.0, accuracy: 0.001)
        XCTAssertEqual(statesAfterReset[2]?.totalReadPercent ?? -1, 0.0, accuracy: 0.001)
    }

    func testSkipPersistsSkippedAndClearsReadLater() async throws {
        guard let store = session.collectionStore else {
            XCTFail("CollectionStore was nil")
            return
        }

        _ = try await store.setWorkFlags(collectionID: SystemCollectionID.readLater, desired: [1: true, 2: true])
        try await store.skip(calibreIDs: [1, 2])

        let skipped = Set(try await store.members(of: SystemCollectionID.skipped))
        let readLater = Set(try await store.members(of: SystemCollectionID.readLater))
        XCTAssertTrue(skipped.contains(1))
        XCTAssertTrue(skipped.contains(2))
        XCTAssertFalse(readLater.contains(1))
        XCTAssertFalse(readLater.contains(2))
    }
}
