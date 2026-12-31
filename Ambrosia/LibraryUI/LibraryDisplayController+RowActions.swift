// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import Foundation

extension LibraryDisplayController {

    /// Returns the collection name when the active filter targets exactly one
    /// `.collection == .equals` rule; otherwise `nil`.
    var activeCollectionFilterName: String? {
        let collectionRules = toolbarState.filterExpression.groups.flatMap(\.rules)
            .filter { $0.field == .collection && $0.op == .equals }
        guard collectionRules.count == 1 else { return nil }
        return collectionRules[0].value
    }

    func removeFromCollection(named collectionName: String, calibreIDs: [Int]) {
        CollectionAssignment.removeFromCollection(
            named: collectionName,
            calibreIDs: calibreIDs,
            session: session
        ) { [weak self] in
            await self?.refreshVisibilitySnapshots(resetPage: false)
        }
    }

    func toggleLiked(calibreIDs: [Int], desiredState: Bool? = nil) {
        guard !calibreIDs.isEmpty else { return }
        CollectionAssignment.toggleLiked(
            calibreIDs: calibreIDs,
            session: session,
            desiredState: desiredState
        ) { [weak self] in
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

    func skip(calibreIDs: [Int]) {
        guard !calibreIDs.isEmpty else { return }
        let targetStore = session.collectionStore
        let prevSkipped = session.cachedSkippedIDs
        let prevExplicitRL = session.explicitReadLaterIDs
        let prevEffectiveRL = session.effectiveReadLaterIDs

        session.cachedSkippedIDs.formUnion(calibreIDs)
        session.explicitReadLaterIDs.subtract(calibreIDs)
        session.effectiveReadLaterIDs.subtract(calibreIDs)
        session.bumpVisibilityVersion()
        session.bumpCollectionVersion()

        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                try await targetStore?.skip(calibreIDs: calibreIDs)
                guard self.session.collectionStore === targetStore else { return }
                await self.refreshVisibilitySnapshots(resetPage: false)
            } catch {
                if self.session.collectionStore === targetStore {
                    self.session.cachedSkippedIDs = prevSkipped
                    self.session.explicitReadLaterIDs = prevExplicitRL
                    self.session.effectiveReadLaterIDs = prevEffectiveRL
                    self.session.bumpVisibilityVersion()
                    self.session.bumpCollectionVersion()
                    await self.refreshVisibilitySnapshots(resetPage: false)
                }
                let alert = NSAlert()
                alert.messageText = "Could Not Skip Works"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                await WindowSheetPresenter.presentAlert(alert)
            }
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
