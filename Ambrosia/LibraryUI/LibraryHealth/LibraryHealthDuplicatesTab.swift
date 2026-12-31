// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

extension LibraryHealthView {
    // MARK: - Tab 1: Duplicates

    var duplicatesTab: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) {
                    Picker("Filter", selection: $viewModel.duplicateFilter) {
                        ForEach(DuplicateFilter.allCases) { filter in
                            Text(filter.rawValue).tag(filter)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()

                    Spacer()

                    if viewModel.isVerifyingExactDuplicates {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Verifying hashes…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .fixedSize()
                    }

                    Text("\(viewModel.filteredClusters.count) cluster(s)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize()
                }

                if !viewModel.clusters.isEmpty {
                    storageSavingsAdvisorBanner
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()

            if viewModel.filteredClusters.isEmpty {
                emptyState(
                    icon: "checkmark.circle.fill",
                    color: .green,
                    title: "No Matching Duplicate Clusters",
                    subtitle: "Merged anthologies are excluded automatically from single-work duplicates."
                )
            } else {
                List(viewModel.filteredClusters) { cluster in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .firstTextBaseline) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(cluster.title)
                                    .font(.subheadline.weight(.semibold))
                                    .lineLimit(1)
                                let clusterAuthors = (cluster.winnerEntry?.authors ?? cluster.entries.first?.authors ?? [])
                                if !clusterAuthors.isEmpty {
                                    Text("by \(clusterAuthors.joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            if let url = URL(string: "https://archiveofourown.org/works/\(cluster.workID)") {
                                Link("Open Work Link", destination: url)
                                    .font(.caption)
                            }
                        }

                        ForEach(cluster.entries) { entry in
                            duplicateEntryRow(entry, cluster: cluster)
                        }
                    }
                    .padding(.vertical, 6)
                }
                .scrollContentBackground(.hidden)
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }

    private var storageSavingsAdvisorBanner: some View {
        let totalLosers = viewModel.clusters.flatMap(\.loserEntries).count
        let totalMB = String(format: "%.1f", Double(viewModel.totalReclaimableBytes) / (1024 * 1024))
        let isMinimal = viewModel.isMinimalDiskSavings
        let identicalCount = viewModel.exactMatchLoserCount + viewModel.contentMatchLoserCount
        let supersededCount = viewModel.strictlySupersededLosers.count

        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(
                    isMinimal
                        ? "Minimal Disk Savings: \(totalMB) MB across \(totalLosers) duplicate copy(s)"
                        : "Reclaimable Space: \(totalMB) MB across \(totalLosers) duplicate copy(s)"
                )
                .font(.callout.weight(.semibold))

                Text(isMinimal ? "Low Impact" : "Worth Cleaning")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(isMinimal ? Color.orange : Color.green)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background((isMinimal ? Color.orange : Color.green).opacity(0.14), in: Capsule())

                Spacer()
            }

            Text(
                isMinimal
                    ? "Keeping these files costs very little disk space. You can leave them untouched "
                        + "and let \"Deduplicate books\" hide them safely, or run a backed-up cleanup below. "
                        + "Every removal archives EPUBs and metadata before trashing."
                    : "Removing redundant copies frees meaningful space. Every removal automatically archives "
                        + "the EPUB, metadata.opf, and reading state into a timestamped backup folder "
                        + "before moving files to Trash."
            )
            .font(.caption)
            .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                if identicalCount > 0 {
                    Button("Back Up & Merge Identical (\(identicalCount))…") {
                        includeContentMatchesInRemoval = true
                        showRemoveExactSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(viewModel.isTrashing)
                }

                if supersededCount > 0 {
                    Button("Keep Newer / Larger (\(supersededCount))…") {
                        showRemoveSupersededSheet = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(viewModel.isTrashing)
                }

                Button("Merge Reading Data Only") {
                    Task { await viewModel.migrateAllClusters(session: session) }
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(viewModel.isTrashing)
                .help("Copies reading progress, notes, highlights, and collections to kept copies without removing any files.")
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ambrosiaCard(radius: DesignTokens.Radius.md)
    }

    private func duplicateEntryRow(_ entry: AO3DuplicateEntry, cluster: AO3DuplicateCluster) -> some View {
        let wordDelta = entry.isWinner
            ? nil
            : LibraryHealthViewModel.wordCountDelta(for: entry, relativeTo: cluster.winnerEntry)
        let sizeText: String? = entry.fileSizeBytes.map { bytes in
            if bytes >= 1024 * 1024 {
                return String(format: "%.1f MB", Double(bytes) / (1024 * 1024))
            }
            return "\(max(1, bytes / 1024)) KB"
        }

        return HStack(spacing: 10) {
            Text(entry.isWinner ? "Keep" : "Duplicate")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(entry.isWinner ? Color.green : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(entry.isWinner ? Color.green.opacity(0.15) : Color.secondary.opacity(0.12))
                .clipShape(Capsule())
                .frame(width: 76, alignment: .leading)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("#\(entry.calibreID)").font(.caption.monospacedDigit().weight(.medium))
                    if let words = entry.wordCount {
                        Text("\(words.formatted()) words").font(.caption.weight(.medium))
                    }
                    if let delta = wordDelta {
                        let deltaLabel = delta == 0
                            ? "0 words diff"
                            : (delta > 0 ? "+\(delta.formatted()) words vs Keep" : "\(delta.formatted()) words vs Keep")
                        let deltaColor: Color = delta == 0 ? .green : (delta > 0 ? .blue : .orange)
                        Text(deltaLabel)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(deltaColor)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(deltaColor.opacity(0.14), in: Capsule())
                    }
                    if let curr = entry.chapterCurrent {
                        let tot = entry.chapterTotal.map(String.init) ?? "?"
                        Text("· Ch. \(curr)/\(tot)").font(.caption).foregroundStyle(.secondary)
                    }
                    if let sizeText {
                        Text("· \(sizeText)").font(.caption).foregroundStyle(.secondary)
                    }
                    if let tier = entry.matchTier {
                        Text(tier.rawValue)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(tier == .exactFileMatch ? Color.green : (tier == .contentMatch ? Color.blue : Color.orange))
                    }
                }
                HStack(spacing: 8) {
                    if let upd = entry.updatedDate, !upd.isEmpty {
                        Text("Updated: \(upd)").font(.caption2).foregroundStyle(.secondary)
                    } else if let pub = entry.publishedDate, !pub.isEmpty {
                        Text("Published: \(pub)").font(.caption2).foregroundStyle(.secondary)
                    }
                    if let added = entry.dateAdded {
                        Text("· Added: \(Self.dateFormatter.string(from: added))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    if entry.readPercent > 0 {
                        Text("· \(Int(entry.readPercent * 100))% read").font(.caption2)
                    }
                    if entry.annotationCount > 0 {
                        Text("· \(entry.annotationCount) notes").font(.caption2).foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            if !entry.isWinner {
                Button("Back Up & Remove…") {
                    entryPendingTrash = (entry: entry, cluster: cluster)
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
                .disabled(viewModel.isTrashing)
            }

            Menu {
                if !entry.isWinner {
                    Button("Set as Keep Winner") {
                        viewModel.setWinner(clusterID: cluster.workID, newWinnerID: entry.calibreID, session: session)
                    }
                }
                Button("Merge Cluster Reading Data Only") {
                    viewModel.migrateCluster(cluster, session: session)
                }
                Divider()
                Button("Open in Reader") {
                    openInReader(calibreID: entry.calibreID)
                }
                Button("Reveal in Finder") {
                    revealInFinder(calibreID: entry.calibreID)
                }
                Divider()
                Button("Copy Calibre Remove Command") {
                    let cmd = CalibreDuplicateManager.calibrePruneCLICommand(
                        loserIDs: cluster.loserIDs,
                        libraryPath: session.activePath
                    )
                    copyToClipboard(cmd)
                    viewModel.statusMessage = "Copied the calibredb remove command."
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(entry.isWinner ? Color.green.opacity(0.06) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.Radius.sm, style: .continuous))
    }
}
