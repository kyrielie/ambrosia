import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - PreferencesTabViewController

final class PreferencesTabViewController: NSTabViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        tabStyle = .toolbar
        canPropagateSelectedChildViewControllerTitle = false
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let identifier = tabViewItem?.identifier as? String {
            UserDefaults.standard.set(identifier, forKey: "lastPreferencesTab")
        }
    }
}

// MARK: - PreferencesWindowController

final class PreferencesWindowController: NSWindowController {

    private static var _shared: PreferencesWindowController?

    @MainActor
    static var existingShared: PreferencesWindowController? {
        _shared
    }

    @MainActor
    private static func getOrCreateShared() -> PreferencesWindowController? {
        if let existing = _shared {
            return existing
        }
        guard let session = AppDelegate.shared?.session else {
            return nil
        }
        let controller = PreferencesWindowController(session: session)
        _shared = controller
        return controller
    }

    private init(session: LibrarySession) {

        let tabVC = PreferencesTabViewController()
        tabVC.tabStyle = .toolbar

        let tabs: [(id: PrefTab, label: String, icon: String, view: AnyView)] = [
            (.reader, "Reader", "text.book.closed",
             AnyView(ReaderTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus())),
            (.appearance, "Appearance", "paintpalette",
             AnyView(AppearanceSettingsTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus())),
            (.widgets, "Widgets", "square.grid.2x2",
             AnyView(WidgetSettingsTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus())),
            (.library, "Library", "books.vertical",
             AnyView(LibraryTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus())),
            (.data, "Data", "externaldrive",
             AnyView(DataTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus())),
            (.rss, "RSS", "dot.radiowaves.left.and.right",
             AnyView(RSSTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus())),
            (.shortcuts, "Shortcuts", "keyboard",
             AnyView(ShortcutsTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus())),
            (.docs, "Documentation", "book.pages",
             AnyView(DocsTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus()))
        ]

        let defaultContentSize = NSSize(width: 720, height: 640)

        for (id, label, icon, view) in tabs {
            let hosting = NSHostingController(rootView: view.appAccentTint())
            hosting.sizingOptions = []
            hosting.preferredContentSize = defaultContentSize
            let item = NSTabViewItem(viewController: hosting)
            item.identifier = id.rawValue
            item.label = label
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
            tabVC.addTabViewItem(item)
        }

        let savedTab = UserDefaults.standard.string(forKey: "lastPreferencesTab") ?? PrefTab.reader.rawValue
        if let index = tabs.firstIndex(where: { $0.id.rawValue == savedTab }) {
            tabVC.selectedTabViewItemIndex = index
        }
        tabVC.preferredContentSize = defaultContentSize

        let window = NSWindow(contentViewController: tabVC)
        window.title   = "Settings"
        window.styleMask.insert(.resizable)
        window.minSize = NSSize(width: 720, height: 520)
        window.setContentSize(defaultContentSize)
        window.center()
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.toolbarStyle = .preference
        window.animationBehavior = .documentWindow
        window.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
        super.init(window: window)
        observeLibraryAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @MainActor
    static func show() {
        guard let controller = getOrCreateShared() else { return }
        controller.window?.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
        controller.showWindow(nil)
        controller.window?.makeKeyAndOrderFront(nil)
        controller.window?.makeFirstResponder(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @MainActor
    static func show(tab: PrefTab) {
        guard let controller = getOrCreateShared() else { return }
        if let tabVC = controller.contentViewController as? PreferencesTabViewController,
           let index = tabVC.tabViewItems.firstIndex(where: { ($0.identifier as? String) == tab.rawValue }) {
            tabVC.selectedTabViewItemIndex = index
            UserDefaults.standard.set(tab.rawValue, forKey: "lastPreferencesTab")
        }
        show()
    }

    private func observeLibraryAppearance() {
        withObservationTracking {
            _ = ReaderPreferences.shared.libraryAppearanceMode
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                self?.window?.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
                self?.observeLibraryAppearance()
            }
        }
    }
}

enum PrefTab: String { case reader, appearance, widgets, library, data, rss, shortcuts, docs }

// ─────────────────────────────────────────────────────────────────────────────
