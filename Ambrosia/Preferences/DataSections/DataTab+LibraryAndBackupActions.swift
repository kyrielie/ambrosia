import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension DataTab {

    func exportSettingsJSON() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "ambrosia-settings.json"
        WindowSheetPresenter.presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let bundle = ReaderPreferences.shared.exportSettingsBundle()
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                let data = try encoder.encode(bundle)
                try data.write(to: url, options: .atomic)
            } catch {
                let alert = NSAlert(error: error)
                WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    func importSettingsJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        WindowSheetPresenter.presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                let data = try Data(contentsOf: url)
                let bundle = try JSONDecoder().decode(AmbrosiaSettingsBundle.self, from: data)
                try ReaderPreferences.shared.importSettingsBundle(bundle)
            } catch {
                let alert = NSAlert(error: error)
                WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    func reloadStorageBreakdown() async {
        guard let url = session.activeURL else {
            storageBreakdown = nil
            return
        }
        isCalculatingStorage = true
        let result = await LibraryStorageCalculator.calculate(libraryURL: url)
        await MainActor.run {
            self.storageBreakdown = result
            self.isCalculatingStorage = false
        }
    }

    func confirmRemoval(of entry: LibraryIndexEntry) {
        let isActive = (entry.lastKnownPath == session.activePath)
            || (session.activeURL.map { Ambrosia.libraryHash(for: $0) } == entry.hash)

        let alert = NSAlert()
        alert.messageText = "Remove \"\(entry.displayName)\"?"
        var message = "This will remove the library from Ambrosia's list of known libraries and recent menus."
        if isActive {
            message += "\n\nBecause this library is currently open, closing it will return to the empty library screen."
        }
        alert.informativeText = message
        alert.alertStyle = .warning
        _ = alert.addButton(withTitle: "Remove from List")
        let cancelButton = alert.addButton(withTitle: "Cancel")
        let deleteButton = alert.addButton(withTitle: "Remove & Delete Cached Data")
        cancelButton.keyEquivalent = "\u{1b}"
        deleteButton.hasDestructiveAction = true

        WindowSheetPresenter.presentAlert(alert) { response in
            switch response {
            case .alertFirstButtonReturn:
                removeLibrary(entry, deleteMetadata: false, closeIfActive: isActive)
            case .alertThirdButtonReturn:
                removeLibrary(entry, deleteMetadata: true, closeIfActive: isActive)
            default:
                break
            }
        }
    }

    func removeMissingLibraries() {
        let missing = knownLibraries.filter { !FileManager.default.fileExists(atPath: $0.lastKnownPath) }
        guard !missing.isEmpty else { return }

        let alert = NSAlert()
        alert.messageText = "Remove \(missing.count) Missing " + (missing.count == 1 ? "Library?" : "Libraries?")
        alert.informativeText = "This will remove all missing or unreachable libraries from Ambrosia's list and delete their cached metadata."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Remove Missing")
        alert.addButton(withTitle: "Cancel")
        WindowSheetPresenter.presentAlert(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            for entry in missing {
                let isActive = (entry.lastKnownPath == session.activePath)
                    || (session.activeURL.map { Ambrosia.libraryHash(for: $0) } == entry.hash)
                removeLibrary(entry, deleteMetadata: true, closeIfActive: isActive)
            }
        }
    }

    func removeLibrary(_ entry: LibraryIndexEntry, deleteMetadata: Bool, closeIfActive: Bool) {
        if closeIfActive {
            LibraryRouter.shared.closeCurrentLibrary()
        }
        LibraryIndexManager.shared.remove(hash: entry.hash, deleteAppSupportMetadata: deleteMetadata)
        LibraryRegistry.shared.remove(entry.lastKnownPath)
        reloadKnownLibraries()
    }

    func reloadKnownLibraries() {
        footprintTask?.cancel()
        knownLibraries = LibraryIndexManager.shared.entries()
        let entries = knownLibraries
        let validHashes = Set(entries.map(\.hash))
        libraryFootprints = libraryFootprints.filter { validHashes.contains($0.key) }
        libraryReachability = libraryReachability.filter { validHashes.contains($0.key) }
        footprintTask = Task.detached(priority: .utility) {
            for entry in entries {
                guard !Task.isCancelled else { return }
                let path = entry.lastKnownPath
                let entryHash = entry.hash
                let reachable = FileManager.default.fileExists(atPath: path)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.libraryReachability[entryHash] = reachable
                }
                guard reachable else { continue }
                let url = URL(fileURLWithPath: path)
                let footprint = await LibraryStorageCalculator.calculate(libraryURL: url)
                guard !Task.isCancelled else { return }
                await MainActor.run {
                    self.libraryFootprints[entryHash] = footprint
                }
            }
        }
    }

    func relink(_ entry: LibraryIndexEntry) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = "Choose the new location for \(entry.displayName)"
        WindowSheetPresenter.presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try LibraryIndexManager.shared.relink(oldHash: entry.hash, newLibraryURL: url)
                reloadKnownLibraries()
            } catch {
                let alert = NSAlert()
                alert.messageText = "Could Not Re-link Library"
                alert.informativeText = error.localizedDescription
                alert.alertStyle = .warning
                WindowSheetPresenter.presentAlert(alert)
            }
        }
    }

    func chooseTagSeedDatabase() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [UTType(filenameExtension: "db") ?? .data]
        panel.message = "Choose an AO3 tag synonym database"
        WindowSheetPresenter.presentPanel(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            tagSeedConfig.chooseDatabase(url: url)
            refreshTagSeedVisibility()
        }
    }

    func refreshTagSeedVisibility() {
        guard let metaDB = session.metaDB else { return }
        Task {
            _ = try? await metaDB.ao3MetadataStore.syncTagCanonicalMapIfNeeded()
            await session.recomputeBlockedIDs()
        }
    }

    func clearTagSynonymCache() {
        tagSynonymCacheMessage = nil
        guard let metaDB = LibraryRouter.shared.session?.metaDB else { return }
        isRebuildingSynonyms = true
        Task {
            defer { isRebuildingSynonyms = false }
            do {
                try await metaDB.ao3MetadataStore.clearAO3TagSynonymCacheAndReloadSeeds()
                _ = try await metaDB.ao3MetadataStore.syncTagCanonicalMapIfNeeded()
                await session.recomputeBlockedIDs()
                if tagSeedConfig.isEnabled {
                    let counts = try await metaDB.ao3MetadataStore.ao3TagSeedCounts()
                    tagSynonymCacheMessage = counts.synonyms > 0
                        ? "Rebuilt synonym cache (\(counts.canonicalTags) canonical tags, \(counts.synonyms) synonyms)."
                        : "Synonym cache cleared (no active synonym database)."
                } else {
                    tagSynonymCacheMessage = "Synonym cache cleared."
                }
            } catch {
                tagSynonymCacheMessage = "Could not rebuild synonym cache: \(error.localizedDescription)"
            }
        }
    }

    /// Recomputes the persistent extracted/total/pending counts. Called once
    /// on appear, and again whenever `extractionProgress.isRunning` flips
    /// back to false (a run just finished) — the same trigger the toolbar's
    /// fic-count label uses to snap back from `statusText` to a plain count.
    func reloadAO3ExtractionStatus() async {
        guard let library = session.library, let metaDB = session.metaDB else {
            ao3ExtractionStatus = .noLibrary
            return
        }
        let allIDs = await library.allBookIDs()
        let extracted = (try? await metaDB.ao3MetadataStore.existingAO3MetadataIDs()) ?? []
        let attempted = (try? await metaDB.ao3MetadataStore.attemptedAO3ExtractionIDs()) ?? []
        let indexed = (try? await metaDB.maintenanceStore.existingBookIndexIDs()) ?? []
        let processed = extracted.union(attempted).union(indexed)
        let pending = allIDs.filter { !processed.contains($0) }.count
        let total = allIDs.count
        ao3ExtractionStatus = pending == 0
            ? .complete(extracted: extracted.count, total: total)
            : .partial(extracted: extracted.count, total: total, pending: pending)
        outdatedEPUBs = (try? await metaDB.maintenanceStore.fetchOutdatedEPUBs()) ?? []
    }

    func chooseNectarBackupForMetadataImport() {
        guard let library = session.library, let metaDB = session.metaDB else { return }
        let panel = NSOpenPanel()
        panel.title = "Select Nectar Backup Archive"
        panel.allowedContentTypes = [.zip]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let zipURL = panel.url else { return }

        isInspectingNectarBackup = true
        nectarImportStatusMessage = nil
        Task {
            do {
                let inspection = try await Task.detached(priority: .userInitiated) {
                    try NectarBackupImporter.inspectBackupMetadataOnly(zipURL: zipURL)
                }.value
                let allIDs = await library.allBookIDs()
                let books = await library.books(
                    ids: allIDs,
                    offset: 0,
                    limit: max(allIDs.count, 1),
                    sort: .title,
                    ascending: true,
                    context: "nectar-metadata-import"
                )
                let existingAO3 = (try? await metaDB.ao3MetadataStore.ao3Metadata(for: allIDs)) ?? [:]
                let preview = NectarBackupImporter.previewMetadataImport(
                    inspection: inspection,
                    libraryBooks: books,
                    existingAO3Metadata: existingAO3
                )
                await MainActor.run {
                    isInspectingNectarBackup = false
                    nectarImportPreview = preview
                }
            } catch {
                await MainActor.run {
                    isInspectingNectarBackup = false
                    nectarImportStatusMessage = "Failed to inspect backup: \(error.localizedDescription)"
                }
            }
        }
    }

    func applyNectarMetadataSelection(
        _ selectedItems: [NectarBackupImporter.MetadataMatchItem],
        checkedAt: Date
    ) {
        guard let metaDB = session.metaDB, !selectedItems.isEmpty else { return }
        Task {
            do {
                let result = try await NectarBackupImporter.applyMetadataImport(
                    selectedItems: selectedItems,
                    metaDB: metaDB,
                    checkedAt: checkedAt
                )
                let updatedOutdated = (try? await metaDB.maintenanceStore.fetchOutdatedEPUBs()) ?? []
                await MainActor.run {
                    outdatedEPUBs = updatedOutdated
                    nectarImportStatusMessage =
                        "Updated \(result.updatedBooksCount) book(s) (\(result.backfilledFieldsCount) field(s) " +
                        "backfilled, \(result.outdatedEPUBsDetectedCount) outdated EPUB(s) detected)."
                }
                await reloadAO3ExtractionStatus()
            } catch {
                await MainActor.run {
                    nectarImportStatusMessage = "Metadata import failed: \(error.localizedDescription)"
                }
            }
        }
    }

    /// Mirrors `LibraryWindowController.scheduleCounting()`: re-observes
    /// `extractionProgress` after every change so the status row updates
    /// live while a run is in progress, rather than only refreshing on tab
    /// re-open.
    func confirmReextract() {
        let alert = NSAlert()
        alert.messageText = "Re-extract AO3 Metadata?"
        alert.informativeText = "Existing extracted AO3 metadata and series cache rows for the active library will be deleted and rebuilt."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Re-extract")
        alert.addButton(withTitle: "Cancel")
        WindowSheetPresenter.presentAlert(alert) { response in
            guard response == .alertFirstButtonReturn else { return }
            LibraryRouter.shared.session?.reextractAO3Metadata()
        }
    }

}
