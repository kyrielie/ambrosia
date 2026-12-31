// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Testing
@testable import Ambrosia

@Suite("PreferencesDomainSplit")
@MainActor
struct PreferencesDomainSplitTests {

    @Test("LibraryPreferences persists to the same UserDefaults keys as ReaderPreferences")
    func libraryPreferencesRoundTrip() throws {
        let suiteName = "com.ambrosia.test.prefs-domain-split.\(UUID().uuidString)"
        let ud = try #require(UserDefaults(suiteName: suiteName))
        defer { ud.removePersistentDomain(forName: suiteName) }

        let backing = ReaderPreferences(userDefaults: ud)
        let libraryPrefs = LibraryPreferences(backing: backing)

        libraryPrefs.enableFullTextSearch = false
        libraryPrefs.hideDuplicateBooks = true
        libraryPrefs.preferredReader = .systemDefault

        let reloaded = ReaderPreferences(userDefaults: ud)
        #expect(reloaded.enableFullTextSearch == false)
        #expect(reloaded.hideDuplicateBooks == true)
        #expect(reloaded.preferredReader == .systemDefault)
    }

    @Test("resetToDefaults restores library preference defaults without resetting reader font size")
    func resetLibraryDefaultsPreservesReaderSettings() throws {
        let suiteName = "com.ambrosia.test.prefs-reset.\(UUID().uuidString)"
        let ud = try #require(UserDefaults(suiteName: suiteName))
        defer { ud.removePersistentDomain(forName: suiteName) }

        let backing = ReaderPreferences(userDefaults: ud)
        let libraryPrefs = LibraryPreferences(backing: backing)

        backing.fontSize = 24
        libraryPrefs.enableFullTextSearch = false
        libraryPrefs.resetToDefaults()

        #expect(backing.fontSize == 24)
        #expect(libraryPrefs.enableFullTextSearch == ReaderPreferences.Defaults.enableFullTextSearch)
    }
}
