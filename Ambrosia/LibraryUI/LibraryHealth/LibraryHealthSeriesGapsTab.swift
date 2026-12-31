// SPDX-License-Identifier: GPL-3.0-only
import AppKit
import SwiftUI

extension LibraryHealthView {
    // MARK: - Tab 3: Series Gaps

    private var gapExportMenuTitle: String {
        let sel = viewModel.selectedGapCountInFilter
        return sel > 0 ? "Export Selected (\(sel))…" : "Export All (\(viewModel.filteredGapReports.count))…"
    }

    var seriesGapsTab: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                AmbrosiaSearchField(
                    placeholder: "Filter series…",
                    text: $viewModel.gapSearchText,
                    style: .compact
                )
                .frame(minWidth: 160, maxWidth: 240)

                Spacer()

                if !viewModel.filteredGapReports.isEmpty {
                    selectionControls(
                        selectedCount: viewModel.selectedGapCountInFilter,
                        totalCount: viewModel.filteredGapReports.count,
                        onSelectAll: { viewModel.selectAllFilteredGaps() },
                        onClear: { viewModel.clearGapSelection() }
                    )
                }

                Menu(gapExportMenuTitle) {
                    Button("Export Detailed CSV…") {
                        exportGapCSV()
                    }
                    Divider()
                    Button("Export Series Links (.txt)…") {
                        exportGapSeriesLinks()
                    }
                    Button("Export Existing Works (Skip List)…") {
                        exportGapExistingWorksSkipList()
                    }
                }
                .menuStyle(.borderedButton)
                .controlSize(.small)
                .fixedSize()
                .disabled(viewModel.filteredGapReports.isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            Divider()

            if viewModel.filteredGapReports.isEmpty {
                emptyState(
                    icon: "list.number",
                    color: .secondary,
                    title: "No Missing Series Parts",
                    subtitle: "All tracked series have contiguous part numbers from Part 1."
                )
            } else {
                List(viewModel.filteredGapReports, id: \.seriesKey) { report in
                    DisclosureGroup {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(report.items, id: \.partIndex) { (item: SeriesGapItem) in
                                HStack(spacing: 8) {
                                    Text("Part \(item.partIndex)")
                                        .font(.caption.monospacedDigit().weight(.medium))
                                        .frame(width: 54, alignment: .leading)
                                    Text(item.title)
                                        .font(.caption)
                                        .foregroundStyle(item.isPresent ? Color.primary : Color.orange)
                                        .lineLimit(1)
                                    if let words = item.wordCount {
                                        Text("· \(words.formatted()) words")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if let cid = item.calibreID {
                                        Button { openInReader(calibreID: cid) } label: { Image(systemName: "book") }
                                            .buttonStyle(.borderless)
                                            .help("Open in Reader")
                                    }
                                    if let url = item.url {
                                        Link(item.isPresent ? "Open Work Link" : "Find on AO3", destination: url)
                                            .font(.caption2)
                                            .fixedSize()
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 4)
                    } label: {
                        HStack(spacing: 10) {
                            rowCheckbox(isSelected: viewModel.selectedGapKeys.contains(report.seriesKey)) {
                                viewModel.toggleGapSelection(report.seriesKey)
                            }
                            VStack(alignment: .leading, spacing: 2) {
                                Text(report.seriesName).font(.subheadline.weight(.semibold))
                                if !report.authors.isEmpty {
                                    Text("by \(report.authors.joined(separator: ", "))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                let missingStr = report.missingIndices.map(String.init).joined(separator: ", ")
                                let updatedSuffix: String = {
                                    if let updated = viewModel.gapExportMetaByKey[report.seriesKey]?.latestUpdatedDate {
                                        return " · Updated \(Self.dateFormatter.string(from: updated))"
                                    }
                                    return ""
                                }()
                                Text("\(report.presentIndices.count) of \(report.totalKnownParts) parts · Missing: \(missingStr)\(updatedSuffix)")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                            Spacer()
                            if let ao3SID = report.ao3SeriesID,
                               !ao3SID.isEmpty,
                               let url = URL(string: "https://archiveofourown.org/series/\(ao3SID)") {
                                Link("Open Series Link", destination: url)
                                    .font(.caption)
                                    .fixedSize()
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
    }
}
