import AppKit
import Observation
import SwiftUI

enum AnnotationBrowserScope: String, CaseIterable, Identifiable {
    case thisChapter = "This Chapter"
    case thisBook = "This Book"
    case entireLibrary = "Entire Library"

    var id: String { rawValue }
}

@MainActor
@Observable
final class AnnotationsBrowserViewModel {
    var query: String = ""
    var scope: AnnotationBrowserScope = .entireLibrary
    var filterType: AmbrosiaMetaDB.AnnotationFilterType = .all
    var colorFilter: AnnotationColor?
    var contextCalibreID: Int?
    var contextSpineIndex: Int?
    var rows: [(annotation: Annotation, book: CalibreBook)] = []
    var isLoading = false
    var errorMessage: String?
    @ObservationIgnored private var reloadGeneration: UInt64 = 0

    func reload(session: LibrarySession) async {
        reloadGeneration &+= 1
        let generation = reloadGeneration
        guard let metaDB = session.metaDB, let library = session.library else {
            rows = []
            errorMessage = nil
            isLoading = false
            return
        }
        isLoading = true
        errorMessage = nil
        defer {
            if generation == reloadGeneration {
                isLoading = false
            }
        }

        let scopeCalibreID: Int? = (scope == .thisBook || scope == .thisChapter) ? contextCalibreID : nil
        let scopeSpine: Int? = (scope == .thisChapter) ? contextSpineIndex : nil

        let matches: [(annotation: Annotation, calibreID: Int)]
        do {
            matches = try await metaDB.annotationStore.searchAnnotations(
                query: query,
                scopeCalibreID: scopeCalibreID,
                scopeSpineIndex: scopeSpine,
                filterType: filterType,
                colorKey: colorFilter
            )
        } catch {
            guard generation == reloadGeneration, !Task.isCancelled else { return }
            rows = []
            errorMessage = "Could not load annotations: \(error.localizedDescription)"
            return
        }

        guard generation == reloadGeneration, !Task.isCancelled else { return }
        let ids = Array(Set(matches.map(\.calibreID)))
        let books = await library.booksForIDs(ids)
        guard generation == reloadGeneration, !Task.isCancelled else { return }
        let bookMap = Dictionary(uniqueKeysWithValues: books.map { ($0.id, $0) })
        rows = matches.compactMap { match in
            guard let book = bookMap[match.calibreID] else { return nil }
            return (match.annotation, book)
        }
    }

    func deleteAnnotation(_ annotation: Annotation, calibreID: Int, session: LibrarySession) async {
        do {
            try await session.metaDB?.annotationStore.deleteAnnotation(id: annotation.id, calibreID: calibreID)
            await reload(session: session)
        } catch {
            let alert = NSAlert()
            alert.messageText = "Could Not Delete Annotation"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            await WindowSheetPresenter.presentAlert(alert)
        }
    }
}

struct AnnotationsBrowserView: View {
    let session: LibrarySession
    @State var viewModel: AnnotationsBrowserViewModel

    @State private var queryDebounceTask: Task<Void, Never>?
    @State private var pendingDeleteItem: (annotation: Annotation, calibreID: Int)?
    @State private var selectedAnnotationID: UUID?

    var body: some View {
        VStack(spacing: 0) {
            controlsBar
            Divider()

            if viewModel.isLoading && viewModel.rows.isEmpty {
                ProgressView("Searching annotations…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage = viewModel.errorMessage {
                ContentUnavailableView(
                    "Unable to Load Annotations",
                    systemImage: "exclamationmark.triangle",
                    description: Text(errorMessage)
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if viewModel.rows.isEmpty {
                emptyState
            } else {
                List(selection: $selectedAnnotationID) {
                    ForEach(viewModel.rows, id: \.annotation.id) { item in
                        annotationRow(annotation: item.annotation, book: item.book)
                            .tag(item.annotation.id)
                            .contentShape(Rectangle())
                            .onTapGesture {
                                jumpTo(annotation: item.annotation, book: item.book)
                            }
                            .contextMenu {
                                Button("Open in Reader") {
                                    jumpTo(annotation: item.annotation, book: item.book)
                                }
                                Button("Copy Quote") {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(
                                        "\(item.annotation.displayText) — \(item.book.displayTitle)",
                                        forType: .string
                                    )
                                }
                                Divider()
                                Button("Delete", role: .destructive) {
                                    pendingDeleteItem = (item.annotation, item.book.id)
                                }
                            }
                    }
                }
                .scrollContentBackground(.hidden)
                .onKeyPress(.return) {
                    guard let selectedID = selectedAnnotationID,
                          let match = viewModel.rows.first(where: { $0.annotation.id == selectedID }) else {
                        return .ignored
                    }
                    jumpTo(annotation: match.annotation, book: match.book)
                    return .handled
                }
            }
        }
        .frame(minWidth: 720, minHeight: 500)
        .surfaceBackground(.window, fallback: Color(nsColor: .windowBackgroundColor))
        .task {
            await viewModel.reload(session: session)
        }
        .onChange(of: viewModel.query) { _, _ in
            queryDebounceTask?.cancel()
            queryDebounceTask = Task {
                try? await Task.sleep(for: .milliseconds(200))
                guard !Task.isCancelled else { return }
                await viewModel.reload(session: session)
            }
        }
        .onChange(of: viewModel.scope) { _, _ in
            Task { await viewModel.reload(session: session) }
        }
        .onChange(of: viewModel.filterType) { _, _ in
            Task { await viewModel.reload(session: session) }
        }
        .onChange(of: viewModel.colorFilter) { _, _ in
            Task { await viewModel.reload(session: session) }
        }
        .confirmationDialog(
            "Delete Annotation?",
            isPresented: Binding(
                get: { pendingDeleteItem != nil },
                set: { if !$0 { pendingDeleteItem = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                guard let target = pendingDeleteItem else { return }
                pendingDeleteItem = nil
                Task {
                    await viewModel.deleteAnnotation(
                        target.annotation,
                        calibreID: target.calibreID,
                        session: session
                    )
                }
            }
            Button("Cancel", role: .cancel) {
                pendingDeleteItem = nil
            }
        } message: {
            Text("This highlight or note will be permanently removed.")
        }
    }

    private var controlsBar: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                TextField("Search highlights, notes, and text edits…", text: $viewModel.query)
                    .textFieldStyle(.roundedBorder)

                Picker("Scope", selection: $viewModel.scope) {
                    ForEach(AnnotationBrowserScope.allCases) { scope in
                        if scope == .entireLibrary || viewModel.contextCalibreID != nil {
                            Text(scope.rawValue).tag(scope)
                        }
                    }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 300)
            }

            HStack(spacing: 8) {
                Picker("Type", selection: $viewModel.filterType) {
                    ForEach(AmbrosiaMetaDB.AnnotationFilterType.allCases) { kind in
                        Text(kind.rawValue).tag(kind)
                    }
                }
                .labelsHidden()
                .frame(width: 140)

                Picker("Color", selection: $viewModel.colorFilter) {
                    Text("All Colors").tag(AnnotationColor?.none)
                    ForEach(AnnotationColor.allCases) { color in
                        Text(color.displayName).tag(AnnotationColor?.some(color))
                    }
                }
                .labelsHidden()
                .frame(width: 120)

                Spacer()

                Text("\(viewModel.rows.count) annotation\(viewModel.rows.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
    }

    private var emptyState: some View {
        ContentUnavailableView(
            "No Matching Annotations",
            systemImage: "highlighter",
            description: Text("Highlights, bookmarks, notes, and text edits across your library appear here.")
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func annotationRow(annotation: Annotation, book: CalibreBook) -> some View {
        let context = SentenceContext.extract(
            quotePrefix: annotation.quotePrefix,
            selectedText: annotation.displayText,
            quoteSuffix: annotation.quoteSuffix
        )
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Image(systemName: annotation.isPointAnnotation ? "bookmark.fill" : "highlighter")
                    .foregroundStyle(.secondary)
                Text(book.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                if let chapter = annotation.chapterTitle, !chapter.isEmpty {
                    Text("· \(chapter)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer()
                if annotation.isOrphaned {
                    Text("Couldn't relocate")
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.18))
                        .foregroundStyle(.orange)
                        .clipShape(Capsule())
                }
                Text(annotation.updatedAt, style: .date)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if let orig = annotation.originalText, let repl = annotation.replacementText {
                HStack(spacing: 4) {
                    Text(orig)
                        .strikethrough()
                        .foregroundStyle(.secondary)
                    Text("→")
                        .foregroundStyle(.secondary)
                    Text(repl)
                        .fontWeight(.medium)
                }
                .font(.caption)
            }

            if !context.sentence.isEmpty {
                Text(context.sentence)
                    .font(.callout)
                    .lineLimit(3)
                    .opacity(annotation.isOrphaned ? 0.65 : 1.0)
            }

            if let note = annotation.note, !note.isEmpty {
                Text(note)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 4)
    }

    private func jumpTo(annotation: Annotation, book: CalibreBook) {
        LibraryRouter.shared.openReaderWindow(book: book, jumpToAnnotation: annotation)
    }
}

@MainActor
final class AnnotationsBrowserWindowController: ToolWindowController {
    private static var shared: AnnotationsBrowserWindowController?

    private let viewModel: AnnotationsBrowserViewModel

    private init(session: LibrarySession, viewModel: AnnotationsBrowserViewModel) {
        self.viewModel = viewModel
        super.init(
            title: "Annotations Browser",
            initialSize: NSSize(width: 780, height: 540),
            minSize: NSSize(width: 720, height: 500),
            autosaveName: "AmbrosiaAnnotationsBrowserWindow"
        )
        setRootView(AnnotationsBrowserView(session: session, viewModel: viewModel))
    }

    override func windowWillClose(_ notification: Notification) {
        super.windowWillClose(notification)
        clearRootView()
        viewModel.rows = []
        viewModel.errorMessage = nil
    }

    static func show(
        session: LibrarySession,
        contextCalibreID: Int? = nil,
        contextSpineIndex: Int? = nil
    ) {
        if let existing = shared {
            existing.viewModel.contextCalibreID = contextCalibreID
            existing.viewModel.contextSpineIndex = contextSpineIndex
            if contextCalibreID != nil {
                existing.viewModel.scope = .thisBook
            } else if existing.viewModel.scope != .entireLibrary {
                existing.viewModel.scope = .entireLibrary
            }
            if !existing.hasRootView {
                existing.setRootView(AnnotationsBrowserView(session: session, viewModel: existing.viewModel))
            }
            existing.presentWindow()
            Task {
                await existing.viewModel.reload(session: session)
            }
            return
        }
        let vm = AnnotationsBrowserViewModel()
        vm.contextCalibreID = contextCalibreID
        vm.contextSpineIndex = contextSpineIndex
        if contextCalibreID != nil {
            vm.scope = .thisBook
        }
        let wc = AnnotationsBrowserWindowController(session: session, viewModel: vm)
        shared = wc
        wc.presentWindow()
    }
}
