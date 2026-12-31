// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SwiftUI

/// Scoped domain facade exposing library, search, feed-server, and external-reader
/// preferences without exposing reader typography and layout settings.
@MainActor
struct LibraryPreferences {
    static var shared: LibraryPreferences { LibraryPreferences(backing: .shared) }

    let backing: ReaderPreferences

    init(backing: ReaderPreferences = .shared) {
        self.backing = backing
    }

    var libraryAppearanceMode: LibraryAppearanceMode {
        get { backing.libraryAppearanceMode }
        nonmutating set { backing.libraryAppearanceMode = newValue }
    }

    var libraryColorMode: LibraryColorMode {
        get { backing.libraryColorMode }
        nonmutating set { backing.libraryColorMode = newValue }
    }

    var preferredReader: PreferredReaderOption {
        get { backing.preferredReader }
        nonmutating set { backing.preferredReader = newValue }
    }

    var enableFullTextSearch: Bool {
        get { backing.enableFullTextSearch }
        nonmutating set { backing.enableFullTextSearch = newValue }
    }

    var enableSemanticSearch: Bool {
        get { backing.enableSemanticSearch }
        nonmutating set { backing.enableSemanticSearch = newValue }
    }

    var defaultSearchSortToRelevance: Bool {
        get { backing.defaultSearchSortToRelevance }
        nonmutating set { backing.defaultSearchSortToRelevance = newValue }
    }

    var showSkippedCollection: Bool {
        get { backing.showSkippedCollection }
        nonmutating set { backing.showSkippedCollection = newValue }
    }

    var hideNonAO3PublisherBooks: Bool {
        get { backing.hideNonAO3PublisherBooks }
        nonmutating set { backing.hideNonAO3PublisherBooks = newValue }
    }

    var hideAnthologyBooks: Bool {
        get { backing.hideAnthologyBooks }
        nonmutating set { backing.hideAnthologyBooks = newValue }
    }

    var hideDuplicateBooks: Bool {
        get { backing.hideDuplicateBooks }
        nonmutating set { backing.hideDuplicateBooks = newValue }
    }

    func resetToDefaults() {
        backing.resetLibraryToDefaults()
    }
}

private struct LibraryPreferencesKey: EnvironmentKey {
    static var defaultValue: LibraryPreferences {
        MainActor.assumeIsolated { LibraryPreferences.shared }
    }
}

extension EnvironmentValues {
    var libraryPreferences: LibraryPreferences {
        get { self[LibraryPreferencesKey.self] }
        set { self[LibraryPreferencesKey.self] = newValue }
    }
}
