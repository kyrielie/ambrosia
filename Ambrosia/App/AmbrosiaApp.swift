import SwiftUI
import AppKit

@main
struct AmbrosiaApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @State private var readerMenuState = ReaderMenuState.shared

    let session = LibrarySession()

    init() {
        appDelegate.session = session
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil {
            let activeSession = session
            Task {
                await WidgetLoopbackServer.shared.setActionHandler { request in
                    let handled = await MainActor.run {
                        guard activeSession.activeLibraryHash == request.libraryHash else { return false }
                        switch request.action {
                        case .toggleLike:
                            CollectionAssignment.toggleLiked(
                                calibreIDs: [request.calibreID],
                                session: activeSession,
                                desiredState: request.desiredState
                            )
                        case .toggleReadLater:
                            CollectionAssignment.toggleReadLater(
                                calibreIDs: [request.calibreID],
                                session: activeSession,
                                desiredState: request.desiredState
                            )
                        }
                        return true
                    }
                    guard handled else { return nil }
                    await WidgetSnapshotWriter.shared.flushNow(
                        session: activeSession,
                        affectedKinds: [WidgetKindID.randomBook, WidgetKindID.readLater],
                        force: true
                    )
                    return await WidgetLoopbackServer.shared.latestPayload()
                }
                await WidgetLoopbackServer.shared.start()
            }
        }
    }

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .environment(session)
        .commands {
            FileMenuCommands(session: session, readerMenuState: readerMenuState)
            EditFindMenuCommands(readerMenuState: readerMenuState)
            ViewMenuCommands(session: session, readerMenuState: readerMenuState)
            ReaderMenuCommands(readerMenuState: readerMenuState)
        }
        .commands {
            LibraryMenuCommands(session: session, readerMenuState: readerMenuState)
        }
    }
}
