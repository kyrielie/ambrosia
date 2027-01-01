import AppKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - LazyPreferenceTabHostController

/// Lightweight placeholder `NSViewController` that defers instantiating a tab's
/// `NSHostingController` and SwiftUI view tree until that tab is actually shown.
@MainActor
private final class LazyPreferenceTabHostController: NSViewController {
    private let makeRootView: () -> AnyView
    private var hostedController: NSHostingController<AnyView>?

    init(title: String, preferredSize: NSSize, makeRootView: @escaping () -> AnyView) {
        self.makeRootView = makeRootView
        super.init(nibName: nil, bundle: nil)
        self.title = title
        self.preferredContentSize = preferredSize
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        view = NSView(frame: NSRect(origin: .zero, size: preferredContentSize))
    }

    override func viewWillAppear() {
        super.viewWillAppear()
        mountIfNeeded()
    }

    func mountIfNeeded() {
        guard hostedController == nil else { return }
        let hosting = NSHostingController(rootView: makeRootView())
        hosting.sizingOptions = []
        hosting.preferredContentSize = preferredContentSize
        addChild(hosting)
        hosting.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(hosting.view)
        NSLayoutConstraint.activate([
            hosting.view.topAnchor.constraint(equalTo: view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            hosting.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: view.trailingAnchor)
        ])
        hostedController = hosting
    }

    func unmount() {
        guard let hosting = hostedController else { return }
        hosting.view.removeFromSuperview()
        hosting.removeFromParent()
        hostedController = nil
    }
}

// MARK: - PreferencesTabViewController

final class PreferencesTabViewController: NSTabViewController {
    static var preferencesDefaults: UserDefaults {
        if AppEnvironment.isRunningTests {
            return UserDefaults(suiteName: "com.ambrosia.test-preferences") ?? .standard
        }
        return .standard
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tabStyle = .toolbar
        canPropagateSelectedChildViewControllerTitle = true
    }

    override func tabView(_ tabView: NSTabView, didSelect tabViewItem: NSTabViewItem?) {
        super.tabView(tabView, didSelect: tabViewItem)
        if let host = tabViewItem?.viewController as? LazyPreferenceTabHostController {
            host.mountIfNeeded()
        }
        if let identifier = tabViewItem?.identifier as? String {
            Self.preferencesDefaults.set(identifier, forKey: "lastPreferencesTab")
        }
    }

    func unmountAllTabs() {
        for item in tabViewItems {
            (item.viewController as? LazyPreferenceTabHostController)?.unmount()
        }
    }
}

// MARK: - PreferencesWindowController

final class PreferencesWindowController: NSWindowController, NSWindowDelegate {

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
        guard let session = LibraryRouter.shared.session else {
            return nil
        }
        let controller = PreferencesWindowController(session: session)
        _shared = controller
        return controller
    }

    private init(session: LibrarySession) {
        let tabVC = PreferencesTabViewController()
        tabVC.tabStyle = .toolbar

        let tabs: [(id: PrefTab, label: String, icon: String, builder: () -> AnyView)] = [
            (.reader, "Reader", "text.book.closed", {
                AnyView(ReaderTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus().appAccentTint())
            }),
            (.appearance, "Appearance", "paintpalette", {
                AnyView(AppearanceSettingsTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus().appAccentTint())
            }),
            (.widgets, "Widgets", "square.grid.2x2", {
                AnyView(WidgetSettingsTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus().appAccentTint())
            }),
            (.library, "Library", "books.vertical", {
                AnyView(LibraryTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus().appAccentTint())
            }),
            (.data, "Data", "externaldrive", {
                AnyView(DataTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus().appAccentTint())
            }),
            (.rss, "RSS", "dot.radiowaves.left.and.right", {
                AnyView(RSSTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus().appAccentTint())
            }),
            (.shortcuts, "Shortcuts", "keyboard", {
                AnyView(ShortcutsTab().environment(session).frame(minWidth: 720, maxWidth: .infinity).preventInitialButtonFocus().appAccentTint())
            })
        ]

        let defaultContentSize = NSSize(width: 720, height: 640)

        for (id, label, icon, builder) in tabs {
            let hostVC = LazyPreferenceTabHostController(
                title: label,
                preferredSize: defaultContentSize,
                makeRootView: builder
            )
            let item = NSTabViewItem(viewController: hostVC)
            item.identifier = id.rawValue
            item.label = label
            item.image = NSImage(systemSymbolName: icon, accessibilityDescription: label)
            tabVC.addTabViewItem(item)
        }

        let savedTab = PreferencesTabViewController.preferencesDefaults.string(forKey: "lastPreferencesTab") ?? PrefTab.reader.rawValue
        if let index = tabs.firstIndex(where: { $0.id.rawValue == savedTab }) {
            tabVC.selectedTabViewItemIndex = index
        }
        tabVC.preferredContentSize = defaultContentSize

        let window = NSWindow(contentViewController: tabVC)
        window.title = tabs[tabVC.selectedTabViewItemIndex].label
        window.styleMask.insert(.resizable)
        window.minSize = NSSize(width: 720, height: 520)
        window.setContentSize(defaultContentSize)
        window.setFrameAutosaveName("AmbrosiaSettingsWindow")
        if !window.setFrameUsingName("AmbrosiaSettingsWindow") {
            window.center()
        }
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.toolbarStyle = .preference
        window.animationBehavior = .documentWindow
        window.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
        super.init(window: window)
        window.delegate = self
        observeLibraryAppearance()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @MainActor
    func windowWillClose(_ notification: Notification) {
        if let tabVC = contentViewController as? PreferencesTabViewController {
            tabVC.unmountAllTabs()
        }
        window?.delegate = nil
        window?.contentViewController = nil
        contentViewController = nil
        if Self._shared === self {
            Self._shared = nil
        }
    }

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
            PreferencesTabViewController.preferencesDefaults.set(tab.rawValue, forKey: "lastPreferencesTab")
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

enum PrefTab: String { case reader, appearance, widgets, library, data, rss, shortcuts }

// MARK: - DocumentationWindowController (Help > Search & Keyboard Reference)

final class DocumentationWindowController: NSWindowController, NSWindowDelegate {
    private static var sharedController: DocumentationWindowController?

    @MainActor
    static var existingShared: DocumentationWindowController? {
        sharedController
    }

    @MainActor
    func windowWillClose(_ notification: Notification) {
        window?.delegate = nil
        window?.contentViewController = nil
        contentViewController = nil
        if Self.sharedController === self {
            Self.sharedController = nil
        }
    }

    @MainActor
    static func show(session: LibrarySession) {
        if let existing = sharedController {
            existing.window?.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance
            existing.showWindow(nil)
            existing.window?.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }

        let hosting = NSHostingController(
            rootView: DocsTab()
                .environment(session)
                .frame(minWidth: 680, minHeight: 520)
                .appAccentTint()
        )
        let window = NSWindow(contentViewController: hosting)
        window.title = "Search & Keyboard Reference"
        window.styleMask.insert(.resizable)
        window.minSize = NSSize(width: 680, height: 520)
        window.setContentSize(NSSize(width: 760, height: 640))
        window.setFrameAutosaveName("AmbrosiaDocumentationWindow")
        if !window.setFrameUsingName("AmbrosiaDocumentationWindow") {
            window.center()
        }
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.appearance = ReaderPreferences.shared.resolvedLibraryNSAppearance

        let controller = DocumentationWindowController(window: window)
        window.delegate = controller
        sharedController = controller
        controller.showWindow(nil)
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
