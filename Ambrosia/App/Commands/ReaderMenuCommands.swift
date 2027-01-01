import AppKit
import SwiftUI

struct ReaderMenuCommands: Commands {
    let readerMenuState: ReaderMenuState

    var body: some Commands {
        CommandMenu("Reader") {
            Button("Get Info…") {
                if let libraryWindowController = AppDelegate.shared?.libraryWindowController,
                   libraryWindowController.window?.isKeyWindow == true,
                   !readerMenuState.isReaderFocused {
                    libraryWindowController.showBookInfoAction(nil)
                } else {
                    NSApp.sendAction(#selector(ReaderWindowController.showBookInfoAction(_:)),
                                     to: nil, from: nil)
                }
            }
            .disabled(!readerMenuState.isReaderFocused && !readerMenuState.hasSelectedLibraryBook)

            Divider()

            Menu("Navigation") {
                Button("Next Page") {
                    NSApp.sendAction(#selector(ReaderViewController.goToNextPageAction(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.canGoNextPage)

                Button("Previous Page") {
                    NSApp.sendAction(#selector(ReaderViewController.goToPreviousPageAction(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.canGoPreviousPage)

                Divider()

                Button("Next Chapter") {
                    NSApp.sendAction(#selector(ReaderViewController.nextChapterAction(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.canGoNextChapter)

                Button("Previous Chapter") {
                    NSApp.sendAction(#selector(ReaderViewController.previousChapterAction(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.canGoPreviousChapter)

                Divider()

                Button("Beginning of Work") {
                    NSApp.sendAction(#selector(ReaderViewController.goToBeginningOfWorkAction(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.isReaderFocused)

                Button("End of Work") {
                    NSApp.sendAction(#selector(ReaderViewController.goToEndOfWorkAction(_:)),
                                     to: nil, from: nil)
                }
                .disabled(!readerMenuState.isReaderFocused)
            }
            .disabled(!readerMenuState.isReaderFocused)

            Menu("Reader Text & Themes") {
                Button("Increase Font Size") {
                    ReaderPreferences.shared.increaseFontSize()
                }
                .disabled(!readerMenuState.isReaderFocused)

                Button("Decrease Font Size") {
                    ReaderPreferences.shared.decreaseFontSize()
                }
                .disabled(!readerMenuState.isReaderFocused)

                Button("Reset Font Size") {
                    ReaderPreferences.shared.resetFontSize()
                }
                .disabled(!readerMenuState.isReaderFocused)

                Divider()

                Menu("Appearance Mode") {
                    ForEach(AppearanceMode.allCases) { mode in
                        Button {
                            ReaderPreferences.shared.appearanceMode = mode
                        } label: {
                            if ReaderPreferences.shared.appearanceMode == mode {
                                Label(mode.displayName, systemImage: "checkmark")
                            } else {
                                Text(mode.displayName)
                            }
                        }
                        .disabled(!readerMenuState.isReaderFocused)
                    }
                }
                .disabled(!readerMenuState.isReaderFocused)

                Menu("Theme") {
                    ForEach(ReaderTheme.selectableCases) { theme in
                        Button {
                            ReaderPreferences.shared.applyTheme(theme)
                        } label: {
                            if ReaderPreferences.shared.selectedTheme == theme {
                                Label(theme.label, systemImage: "checkmark")
                            } else {
                                Text(theme.label)
                            }
                        }
                        .disabled(!readerMenuState.isReaderFocused)
                    }
                }
                .disabled(!readerMenuState.isReaderFocused)

                Menu("Highlight Palette") {
                    ForEach(HighlightPalette.allCases) { palette in
                        Button {
                            ReaderPreferences.shared.highlightPalette = palette
                        } label: {
                            if ReaderPreferences.shared.highlightPalette == palette {
                                Label(palette.displayName, systemImage: "checkmark")
                            } else {
                                Text(palette.displayName)
                            }
                        }
                        .disabled(!readerMenuState.isReaderFocused)
                    }
                }
                .disabled(!readerMenuState.isReaderFocused)

                Menu("Text Alignment") {
                    ForEach(ThemeTextAlignment.allCases) { align in
                        Button {
                            ReaderPreferences.shared.textAlignment = align
                        } label: {
                            if ReaderPreferences.shared.textAlignment == align {
                                Label(align.label, systemImage: "checkmark")
                            } else {
                                Text(align.label)
                            }
                        }
                        .disabled(!readerMenuState.isReaderFocused)
                    }
                }
                .disabled(!readerMenuState.isReaderFocused)

                Menu("Columns (Paged Mode)") {
                    ForEach(ColsPerScreen.allCases, id: \.self) { cols in
                        Button {
                            ReaderPreferences.shared.colsPerScreen = cols
                        } label: {
                            if ReaderPreferences.shared.colsPerScreen == cols {
                                Label(cols.label, systemImage: "checkmark")
                            } else {
                                Text(cols.label)
                            }
                        }
                        .disabled(!readerMenuState.isReaderFocused)
                    }
                }
                .disabled(!readerMenuState.isReaderFocused)

                Menu("AO3 Work Layout Order") {
                    ForEach(AO3WorkLayoutOrder.allCases, id: \.self) { order in
                        Button {
                            ReaderPreferences.shared.ao3WorkLayoutOrder = order
                        } label: {
                            if ReaderPreferences.shared.ao3WorkLayoutOrder == order {
                                Label(order.label, systemImage: "checkmark")
                            } else {
                                Text(order.label)
                            }
                        }
                        .disabled(!readerMenuState.isReaderFocused)
                    }
                }
                .disabled(!readerMenuState.isReaderFocused)
            }
            .disabled(!readerMenuState.isReaderFocused)

            Divider()

            Button("Toggle Reading Mode") {
                NSApp.sendAction(#selector(ReaderViewController.toggleReadingMode(_:)),
                                 to: nil, from: nil)
            }
            .disabled(!readerMenuState.isReaderFocused)

            Button("Show Table of Contents") {
                if let libraryWindowController = AppDelegate.shared?.libraryWindowController,
                   libraryWindowController.window?.isKeyWindow == true {
                    libraryWindowController.showTOCInEmailSidebar(nil)
                } else {
                    NSApp.sendAction(#selector(ReaderViewController.showTOCSidebar(_:)),
                                     to: nil, from: nil)
                }
            }
            .disabled(!readerMenuState.isReaderFocused)

            Button("Show Annotations") {
                if let libraryWindowController = AppDelegate.shared?.libraryWindowController,
                   libraryWindowController.window?.isKeyWindow == true {
                    libraryWindowController.showEmailAnnotationSidebar(nil)
                } else {
                    NSApp.sendAction(#selector(ReaderViewController.showAnnotationSidebar(_:)),
                                     to: nil, from: nil)
                }
            }
            .disabled(!readerMenuState.isReaderFocused)

            Button("Add Annotation") {
                NSApp.sendAction(#selector(ReaderViewController.addAnnotation(_:)),
                                 to: nil, from: nil)
            }
            .disabled(!readerMenuState.isReaderFocused)

            Divider()

            Button("Toggle Find Bar") {
                NSApp.sendAction(#selector(ReaderViewController.toggleFindBarAction(_:)),
                                 to: nil, from: nil)
            }
            .disabled(!readerMenuState.isReaderFocused)

            Divider()

            Button(readerMenuState.isCurrentWorkLiked ? "Unlike This Work" : "Like This Work") {
                NSApp.sendAction(#selector(ReaderViewController.toggleLikeCurrentWork(_:)),
                                 to: nil, from: nil)
            }
            .disabled(!readerMenuState.isReaderFocused)

            Button(readerMenuState.isCurrentWorkInReadLater ? "Remove from Read Later" : "Add to Read Later") {
                NSApp.sendAction(#selector(ReaderViewController.toggleReadLaterCurrentWork(_:)),
                                 to: nil, from: nil)
            }
            .disabled(!readerMenuState.isReaderFocused)

            if readerMenuState.isSeriesReader {
                Button(readerMenuState.seriesLikeState == .full ? "Unlike Series" : "Like Series") {
                    NSApp.sendAction(#selector(ReaderViewController.toggleLikeCurrentSeries(_:)), to: nil, from: nil)
                }
                Button(readerMenuState.seriesReadLaterState == .full ? "Remove Series from Read Later" : "Add Series to Read Later") {
                    NSApp.sendAction(#selector(ReaderViewController.toggleReadLaterCurrentSeries(_:)), to: nil, from: nil)
                }
            }

            Divider()

            Button("Reset Reader Window Size to Default") {
                ReaderWindowController.resetAllToDefaultSize()
            }
            .disabled(!readerMenuState.isReaderFocused)
        }
    }
}
