import Foundation

/// Captures the library session and app-level callbacks for a reader window or
/// inline reader pane at the moment it opens.
///
/// Capturing `metaDB`, `library`, `collectionStore`, and `libraryRootURL` by
/// value insulates an open reader from subsequent library switches in the main
/// window and eliminates direct global app-delegate reach-throughs in `Reader/`.
@MainActor
struct ReaderHostContext {
    let session: LibrarySession?
    let metaDB: AmbrosiaMetaDB?
    let library: CalibreLibrary?
    let collectionStore: CollectionStore?
    let libraryRootURL: URL?
    let updateReaderMenuState: @MainActor () -> Void
    let routeAO3Link: @MainActor (URL, Int, ((CalibreBook) -> Void)?) async -> Void
    let openBookWindow: @MainActor (CalibreBook) -> Void

    var libraryPath: String? {
        libraryRootURL?.path
    }

    var readingHistoryStore: ReadingHistoryStore? { metaDB?.readingHistoryStore }
    var annotationStore: AnnotationStore? { metaDB?.annotationStore }
    var ao3MetadataStore: AO3MetadataStore? { metaDB?.ao3MetadataStore }
    var seriesStore: SeriesStore? { metaDB?.seriesStore }
    var maintenanceStore: LibraryMaintenanceStore? { metaDB?.maintenanceStore }

    init(
        session: LibrarySession? = nil,
        metaDB: AmbrosiaMetaDB? = nil,
        library: CalibreLibrary? = nil,
        collectionStore: CollectionStore? = nil,
        libraryRootURL: URL? = nil,
        updateReaderMenuState: @escaping @MainActor () -> Void = {},
        routeAO3Link: @escaping @MainActor (URL, Int, ((CalibreBook) -> Void)?) async -> Void = { _, _, _ in },
        openBookWindow: @escaping @MainActor (CalibreBook) -> Void = { _ in }
    ) {
        self.session = session
        self.metaDB = metaDB ?? session?.metaDB
        self.library = library ?? session?.library
        self.collectionStore = collectionStore ?? session?.collectionStore
        self.libraryRootURL = libraryRootURL ?? session?.activeURL
        self.updateReaderMenuState = updateReaderMenuState
        self.routeAO3Link = routeAO3Link
        self.openBookWindow = openBookWindow
    }

    static var detached: ReaderHostContext {
        ReaderHostContext()
    }
}
