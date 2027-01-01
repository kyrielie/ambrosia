import AppKit
import SwiftUI

struct LibraryMenuCommands: Commands {
    let session: LibrarySession
    let readerMenuState: ReaderMenuState

    var body: some Commands {
        CommandMenu("Library") {
            Button("Open Book") {
                AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.openSelected)
            }
            .disabled(!readerMenuState.hasLibrarySelection)

            Divider()

            Button("Toggle Like") {
                AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.toggleLike)
            }
            .disabled(!readerMenuState.hasLibrarySelection)

            Button("Toggle Read Later") {
                AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.toggleReadLater)
            }
            .disabled(!readerMenuState.hasLibrarySelection)

            Button("Mark as Read") {
                AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.markRead)
            }
            .disabled(!readerMenuState.hasLibrarySelection)

            Button("Skip") {
                AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.skip)
            }
            .disabled(!readerMenuState.hasLibrarySelection)

            Divider()

            Button("Add to Collection…") {
                AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.addToCollection)
            }
            .disabled(!readerMenuState.hasLibrarySelection)

            Button("Show Series Works") {
                AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.listCommandHandler?(.showSeriesWorks)
            }
            .disabled(!readerMenuState.hasSelectedSeries)

            Divider()

            Button("Collections…") {
                AppDelegate.shared?.libraryWindowController?.showCollections()
            }
            .disabled(session.activePath == nil)

            Button("Reading Goals & Insights…") {
                AppDelegate.shared?.libraryWindowController?.showReadingGoal()
            }
            .disabled(session.activePath == nil)

            Button("Activity…") {
                AppDelegate.shared?.libraryWindowController?.showActivity()
            }
            .disabled(session.activePath == nil)

            Button("Browse All Annotations…") {
                AnnotationsBrowserWindowController.show(session: session)
            }
            .disabled(session.activePath == nil)

            Button("Library Health & File Management…") {
                LibraryHealthWindowController.show()
            }
            .disabled(session.activePath == nil)

            Button("Visibility Rules…") {
                VisibilityRulesWindowController.show(session: session)
            }
            .disabled(session.activePath == nil)
        }
    }
}
