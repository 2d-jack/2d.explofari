import AppKit
import SwiftUI
import WebKit

@main
struct ExplofariApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        WindowGroup(Brand.appName, id: "main") {
            BrowserWindow(mode: .normal)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1360, height: 860)
        .commands { BrowserCommands() }

        WindowGroup("Private", id: "private") {
            BrowserWindow(mode: .private)
        }
        .handlesExternalEvents(matching: [])
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 820)

        WindowGroup("Anonymous", id: "anonymous") {
            BrowserWindow(mode: .anonymous)
        }
        .handlesExternalEvents(matching: [])
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1240, height: 820)

        Window("Settings", id: "settings") {
            SettingsView()
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 900, height: 660)
        .windowStyle(.hiddenTitleBar)

        Window("Task Manager", id: "tasks") {
            TaskManagerView()
        }
        .handlesExternalEvents(matching: [])
        .defaultSize(width: 860, height: 520)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?
    private var scrollMonitor: Any?
    private var menuMonitor: Any?

    func applicationWillFinishLaunching(_ notification: Notification) {
        // The browser restores its own tab session; don't let macOS reopen every old window too.
        UserDefaults.standard.set(false, forKey: "NSQuitAlwaysKeepsWindows")
    }

    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        MainActor.assumeIsolated {
            Settings.shared.appearance.apply()
            MemoryManager.shared.start()
            installKeyMonitor()
            if Settings.shared.searchEngineID == SearchEngine.searxngID { SearXNG.shared.ensureRunning() }
            // SwiftUI sometimes restores "no windows"; a browser should always open one.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { MainActor.assumeIsolated { AppDelegate.openBrowserWindow() } }
            Task {
                await ContentBlocker.shared.start()
                await ExtensionManager.shared.start()
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    /// Clicking the Dock icon with no window open opens one.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { MainActor.assumeIsolated { AppDelegate.openBrowserWindow() } }
        return true
    }

    /// Opens a normal browser window through the File ▸ New Window command (SwiftUI owns windows).
    @MainActor static func openBrowserWindow() {
        guard AppState.shared.stores.isEmpty else { return }
        for top in NSApp.mainMenu?.items ?? [] {
            if let sub = top.submenu, let i = sub.items.firstIndex(where: { $0.title == "New Window" }) {
                sub.performActionForItem(at: i)
                return
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            AppState.shared.primaryStore?.saveNow()
            SearXNG.shared.stop()
        }
    }

    /// Shortcuts that collide with standard macOS ones are handled here, so that e.g. ⌘A still
    /// selects all while you're typing in a text field, and opens Chat everywhere else.
    @MainActor private func installKeyMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { AppDelegate.handle(event) ? nil : event }
        }
        // The title-bar strip (where the top tab bar lives) eats right-clicks before SwiftUI sees
        // them, so tabs there had no context menu. Hand those clicks to the view under the pointer.
        menuMonitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown) { event in
            MainActor.assumeIsolated { AppDelegate.titleBarContextMenu(event) ? nil : event }
        }
        scrollMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { event in
            MainActor.assumeIsolated { GestureTracker.shared.handle(event) }
            return event
        }
    }

    @MainActor private static func titleBarContextMenu(_ event: NSEvent) -> Bool {
        guard let window = event.window, WindowModel.model(for: window) != nil,
              let content = window.contentView else { return false }
        let p = event.locationInWindow
        guard p.y > content.frame.height - ChromeMetrics.titleBarHeight else { return false }
        let local = content.convert(p, from: nil)
        guard let hit = content.hitTest(local) else { return false }
        var view: NSView? = hit
        while let v = view {
            if let menu = v.menu(for: event), !menu.items.isEmpty {
                NSMenu.popUpContextMenu(menu, with: event, for: v)
                return true
            }
            view = v.superview
        }
        return false
    }

    @MainActor private static func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard let key = event.charactersIgnoringModifiers?.lowercased(),
              let window = event.window,
              let store = WindowModel.model(for: window)?.current ?? AppState.shared.stores.first(where: { $0.window === window }) else { return false }
        switch (key, flags) {
        case ("a", [.command]):
            if isEditingText(in: window, store: store) { return false }
            withAnimation(Motion.layout) {
                if store.showChat { store.showChat = false } else { store.chatPlainRequest += 1; store.showChat = true }
            }
            return true
        case ("a", [.command, .shift]):
            withAnimation(Motion.smooth) { store.chatAttachRequest += 1; store.showChat = true }
            return true
        case ("=", [.command]):
            store.zoom(by: +0.1) // ⌘= is the unshifted "⌘+" on most keyboards
            return true
        case (_, [.option]) where event.keyCode == 123 || event.keyCode == 124:
            // ⌥← / ⌥→ switch profile, but still move by word while typing. An *empty* field (like
            // the new-tab page's search box, which has focus in a fresh profile) doesn't count.
            if isEditingText(in: window, store: store, ignoringEmpty: true) { return false }
            guard let model = WindowModel.model(containing: store), model.stores.count > 1 else { return false }
            if event.keyCode == 123 { model.previous() } else { model.next() }
            return true
        case ("h", [.command]):
            store.showHistory = true
            return true
        case (_, [.command, .option]) where event.keyCode == 43: // ⌥⌘,
            withAnimation(Motion.layout) {
                Settings.shared.tabLayout = Settings.shared.tabLayout == .vertical ? .horizontal : .vertical
            }
            return true
        default:
            return false
        }
    }

    @MainActor private static func isEditingText(in window: NSWindow, store: BrowserStore, ignoringEmpty: Bool = false) -> Bool {
        guard let responder = window.firstResponder else { return false }
        if let tv = responder as? NSTextView, tv.isEditable { return !(ignoringEmpty && tv.string.isEmpty) }
        if let view = responder as? NSView, let wv = store.selectedTab?.webView, view === wv || view.isDescendant(of: wv) {
            return store.selectedTab?.isEditingText == true
        }
        return false
    }
}

// MARK: - Menu commands

struct FocusedStoreKey: FocusedValueKey { typealias Value = BrowserStore }
extension FocusedValues {
    var store: BrowserStore? {
        get { self[FocusedStoreKey.self] }
        set { self[FocusedStoreKey.self] = newValue }
    }
}

struct BrowserCommands: Commands {
    @FocusedValue(\.store) private var focused
    @Environment(\.openWindow) private var openWindow

    private var store: BrowserStore? { focused ?? AppState.shared.focusedStore }
    private var tab: BrowserTab? { store?.selectedTab }

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings…") { openWindow(id: "settings") }.keyboardShortcut(",")
        }
        CommandGroup(replacing: .newItem) {
            Button("New Tab") { store?.openNewTab() }.keyboardShortcut("t")
            Button("New Tab in Folder") { store?.openNewTabInGroup() }.keyboardShortcut("t", modifiers: [.command, .option])
            Button("New Window") { openWindow(id: "main") }.keyboardShortcut("n", modifiers: [.command, .option])
            Button("New Private Window") { openWindow(id: "private") }.keyboardShortcut("n", modifiers: [.command, .shift, .option])
            Button("New Anonymous Window (via proxy)") { openWindow(id: "anonymous") }
            Divider()
            Button("Save Page to a Note…") { withAnimation(Motion.snappy) { store?.showNotePicker = true } }.keyboardShortcut("n")
            Button("Save Page as New AI Note") {
                if let t = tab, t.url != nil, !t.isInternal { Task { await Clipper.clipToNewNote(t) } } else { store?.flash("Open a page to save it to Notes") }
            }.keyboardShortcut("n", modifiers: [.command, .shift])
            Button("Open Notes") { store?.openNotes() }.keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Reopen Closed Tab or Window") { store?.reopenClosed { openWindow(id: "main") } }.keyboardShortcut("t", modifiers: [.command, .shift])
            Divider()
            Button("Open Location…") { store?.focusAddressBar += 1 }.keyboardShortcut("l")
            Button("Copy URL") { copyURL(tab?.url) }.keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Close Tab") { store?.closeSelected() }.keyboardShortcut("w")
        }
        CommandGroup(after: .textEditing) {
            Button("Find in Page…") { withAnimation { store?.showFind = true } }.keyboardShortcut("f")
        }
        CommandMenu("Tabs") {
            Button("Put Tab to Sleep") { store?.sleepSelected() }.keyboardShortcut("b")
            Button("Pin / Unpin Tab") { if let s = store, let t = s.selectedTab { s.togglePin(t) } }.keyboardShortcut("d", modifiers: [.command, .shift])
            Button("Duplicate Tab") { if let s = store, let t = s.selectedTab { s.duplicate(t) } }
            Button("Organize Tabs into Folders") { Task { await store?.organize() } }.keyboardShortcut("o", modifiers: [.command, .control])
            Button("New Folder with Tab") { if let s = store, let t = s.selectedTab { s.newFolder(with: [t]) } }
            Divider()
            Button("Next Tab") { store?.selectRelative(1) }.keyboardShortcut(.tab, modifiers: .control)
            Button("Previous Tab") { store?.selectRelative(-1) }.keyboardShortcut(.tab, modifiers: [.control, .shift])
            ForEach(1..<10) { n in
                Button("Select Tab \(n)") { store?.selectIndex(n) }.keyboardShortcut(KeyEquivalent(Character("\(n)")))
            }
        }
        CommandGroup(replacing: .sidebar) {
            Button("Show / Hide Sidebar") {
                withAnimation(Motion.layout) {
                    if Settings.shared.tabLayout == .horizontal { Settings.shared.tabLayout = .vertical; store?.showSidebar = true }
                    else { store?.showSidebar.toggle() }
                }
            }.keyboardShortcut("s")
            Button("Switch Sidebar / Top Tab Bar") {
                withAnimation(Motion.smooth) { Settings.shared.tabLayout = Settings.shared.tabLayout == .vertical ? .horizontal : .vertical }
            }.keyboardShortcut(",", modifiers: [.command, .option])
            Button("Open Chat") {
                withAnimation(Motion.smooth) { store?.chatPlainRequest += 1; store?.showChat = true }
            }.keyboardShortcut("a")
            Button("Open Chat with This Page") {
                withAnimation(Motion.smooth) { store?.chatAttachRequest += 1; store?.showChat = true }
            }.keyboardShortcut("a", modifiers: [.command, .shift])
            Divider()
            Button("Reload Page") { tab?.webView?.reload() }.keyboardShortcut("r")
            Button("Force Reload Page") { tab?.webView?.reloadFromOrigin() }.keyboardShortcut("r", modifiers: [.command, .shift])
            Button("Back") { tab?.webView?.goBack() }.keyboardShortcut("[")
            Button("Forward") { tab?.webView?.goForward() }.keyboardShortcut("]")
            Divider()
            Button("Zoom In") { store?.zoom(by: +0.1) }.keyboardShortcut("+")
            Button("Zoom Out") { store?.zoom(by: -0.1) }.keyboardShortcut("-")
            Button("Actual Size") { tab?.webView?.pageZoom = 1 }.keyboardShortcut("0")
        }
        CommandGroup(before: .windowList) {
            Button("History") { store?.showHistory = true }.keyboardShortcut("h")
            Button("Task Manager") { openWindow(id: "tasks") }.keyboardShortcut(".")
            Button("Keyboard Shortcuts") { store?.showShortcuts = true }.keyboardShortcut("/")
            Divider()
        }
    }

}
