import AppKit
import SwiftUI

struct ViewMenuCommands: Commands {
    let session: LibrarySession
    let readerMenuState: ReaderMenuState

    var body: some Commands {
        CommandGroup(after: .toolbar) {
            Menu("View Mode") {
                Button {
                    AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.viewMode = .list
                } label: {
                    if readerMenuState.libraryViewMode == .list {
                        Label("List View", systemImage: "checkmark")
                    } else {
                        Text("List View")
                    }
                }

                Button {
                    AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.viewMode = .email
                } label: {
                    if readerMenuState.libraryViewMode == .email {
                        Label("Split Reading View", systemImage: "checkmark")
                    } else {
                        Text("Split Reading View")
                    }
                }
            }

            Menu("Sort By") {
                let toolbarState = AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands
                let currentField = toolbarState?.sortField
                let isRandom = currentField == .random

                ForEach(SortField.userFacingCases, id: \.self) { field in
                    Button {
                        AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.sortField = field
                    } label: {
                        if currentField == field {
                            Label(field.label, systemImage: "checkmark")
                        } else {
                            Text(field.label)
                        }
                    }
                    .disabled(field == .kudos && !session.hasKudosData)
                }

                Divider()

                Button {
                    AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.ascending = true
                } label: {
                    if toolbarState?.ascending == true && !isRandom {
                        Label("Ascending", systemImage: "checkmark")
                    } else {
                        Text("Ascending")
                    }
                }
                .disabled(isRandom)

                Button {
                    AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.ascending = false
                } label: {
                    if toolbarState?.ascending == false && !isRandom {
                        Label("Descending", systemImage: "checkmark")
                    } else {
                        Text("Descending")
                    }
                }
                .disabled(isRandom)

                if isRandom {
                    Divider()
                    Button("Reshuffle") {
                        AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.reshuffleToken.toggle()
                    }
                }
            }
            .disabled(session.activePath == nil)

            Menu("Appearance") {
                ForEach(LibraryAppearanceMode.allCases) { mode in
                    Button {
                        ReaderPreferences.shared.libraryAppearanceMode = mode
                    } label: {
                        if ReaderPreferences.shared.libraryAppearanceMode == mode {
                            Label(mode.label, systemImage: "checkmark")
                        } else {
                            Text(mode.label)
                        }
                    }
                }

                Divider()

                Button("Toggle Dark/Light Mode") {
                    ReaderPreferences.shared.toggleLibraryAppearance()
                }
            }

            Divider()

            Button("Reload Library") {
                AppDelegate.shared?.reloadCurrentLibrary()
            }
            .disabled(session.activePath == nil)

            Button("Clear All Filters") {
                AppDelegate.shared?.libraryWindowController?.clearAllFilters()
            }
            .disabled(AppDelegate.shared?.libraryWindowController?.toolbarStateForCommands?.hasActiveFilter != true)

            Button("Show Failed Metadata Extractions") {
                AppDelegate.shared?.showLibraryWindow()
                AppDelegate.shared?.libraryWindowController?.showFailedExtractions()
            }
            .disabled(session.activePath == nil)

            Button("Error Log…") {
                AppDelegate.shared?.showLibraryWindow()
                AppDelegate.shared?.libraryWindowController?.showErrorLog()
            }
            .disabled(session.activePath == nil)

            Divider()

            Button("Toggle Sidebar") {
                AppDelegate.shared?.libraryWindowController?.performSidebarToggleFromMenu()
            }
            .disabled(session.activePath == nil || readerMenuState.libraryViewMode != .email)

            Button("Toggle AO3 Style Filter") {
                AppDelegate.shared?.libraryWindowController?.toggleAO3FilterWindow()
            }
            .disabled(session.activePath == nil)

            Button("Toggle Advanced Filter Drawer") {
                guard let libraryWindowController = AppDelegate.shared?.libraryWindowController,
                      let toolbarState = libraryWindowController.toolbarStateForCommands else { return }
                toolbarState.showFilterDrawer.toggle()
            }
            .disabled(session.activePath == nil)

            Toggle("Show Filter Ribbon", isOn: Binding(
                get: { ReaderPreferences.shared.showFilterRibbon },
                set: { ReaderPreferences.shared.showFilterRibbon = $0 }
            ))

            Button("Focus Library List") {
                AppDelegate.shared?.libraryWindowController?.focusLibraryList(selectFirstIfEmpty: true)
            }
            .disabled(session.activePath == nil)

            Divider()

            Button("Previous Page") {
                AppDelegate.shared?.libraryWindowController?.libraryViewController?.displayController.previousPage()
            }
            .disabled(AppDelegate.shared?.libraryWindowController?.libraryViewController?.displayController.hasPreviousPage != true)

            Button("Next Page") {
                AppDelegate.shared?.libraryWindowController?.libraryViewController?.displayController.nextPage()
            }
            .disabled(AppDelegate.shared?.libraryWindowController?.libraryViewController?.displayController.hasNextPage != true)

            Divider()

            Toggle("Group by Series", isOn: Binding(
                get: { ReaderPreferences.shared.groupBySeries },
                set: { ReaderPreferences.shared.groupBySeries = $0 }
            ))
        }

        CommandGroup(after: .windowArrangement) {
            Divider()

            Button("Main Library") {
                AppDelegate.shared?.showLibraryWindow()
            }
        }
    }
}
