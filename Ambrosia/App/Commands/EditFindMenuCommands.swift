import AppKit
import SwiftUI

struct EditFindMenuCommands: Commands {
    let readerMenuState: ReaderMenuState

    var body: some Commands {
        CommandGroup(after: .pasteboard) {
            Divider()

            Menu("Find") {
                Button("Find…") {
                    if let readerWindow = NSApp.keyWindow?.windowController as? ReaderWindowController {
                        readerWindow.readerViewController?.performFindAction(nil)
                    } else if let libraryWindow = NSApp.keyWindow?.windowController as? LibraryWindowController,
                              libraryWindow.toolbarStateForCommands?.viewMode == .email,
                              let rvc = libraryWindow.currentReaderVC {
                        rvc.performFindAction(nil)
                    } else {
                        AppDelegate.shared?.libraryWindowController?.focusSearchField(nil)
                    }
                }
                .keyboardShortcut("f", modifiers: [.command])

                Button("Search Library Body Text…") {
                    FTSSearchResultsWindowController.show()
                }
                .disabled(
                    !(
                        (AppDelegate.shared?.session.hasFulltextIndex == true
                         && ReaderPreferences.shared.enableFullTextSearch)
                        || AppDelegate.shared?.session.hasPassageIndex == true
                    )
                )

                Button("Find Next") {
                    NSApp.sendAction(#selector(ReaderViewController.findNextAction(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.isReaderFocused)

                Button("Find Previous") {
                    NSApp.sendAction(#selector(ReaderViewController.findPreviousAction(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.isReaderFocused)
            }
        }
    }
}
