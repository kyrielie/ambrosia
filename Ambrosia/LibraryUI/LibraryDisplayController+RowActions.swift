// SPDX-License-Identifier: GPL-3.0-only
import Foundation

extension LibraryDisplayController {

    func removeFromCollection(named collectionName: String, calibreIDs: [Int]) {
        CollectionAssignment.removeFromCollection(
            named: collectionName,
            calibreIDs: calibreIDs,
            session: session
        ) { [weak self] in
            await self?.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func toggleLiked(calibreIDs: [Int]) {
        CollectionAssignment.toggleLiked(calibreIDs: calibreIDs, session: session) { [weak self] in
            await self?.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func toggleLiked(series: SeriesGroup) {
        CollectionAssignment.toggleLiked(series: series, session: session) { [weak self] in
            await self?.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func toggleReadLater(calibreIDs: [Int], desiredState: Bool? = nil) {
        guard !calibreIDs.isEmpty else { return }
        CollectionAssignment.toggleReadLater(
            calibreIDs: calibreIDs,
            session: session,
            desiredState: desiredState
        ) { [weak self] in
            await self?.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func toggleReadLater(series: SeriesGroup) {
        CollectionAssignment.toggleReadLater(series: series, session: session) { [weak self] in
            await self?.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func markRead(calibreIDs: [Int]) {
        CollectionAssignment.markRead(calibreIDs: calibreIDs, session: session) { [weak self] in
            self?.refreshBookStates()
        }
    }

    func resetProgress(calibreIDs: [Int]) {
        CollectionAssignment.resetProgress(calibreIDs: calibreIDs, session: session) { [weak self] in
            self?.refreshBookStates()
        }
    }
}
