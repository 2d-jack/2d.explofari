import AppKit
import Foundation
import Observation
import SwiftUI
import WebKit

/// A Share is a data container: its own cookies & logins (WebKit website data store), saved
/// passwords, browsing history and history-based suggestions. Profiles that use the same Share
/// see the same logins and history; different Shares never see each other's.
struct Share: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var created: Date
    /// The original data (cookies, history) from before profiles existed.
    var isDefault: Bool
}

/// A Profile is a named space with its own tabs, folders and pinned tabs. Each profile is tied
/// to exactly one Share when it's created; that can't be changed later.
struct Profile: Codable, Identifiable, Hashable {
    var id: UUID
    var name: String
    var emoji: String
    var colorIndex: Int
    let shareID: UUID

    static let palette: [Color] = [Brand.red, .blue, .purple, .green, .orange, .teal, .pink, .indigo, .mint, .yellow]
    var color: Color { Self.palette[colorIndex % Self.palette.count] }
}

/// Sends links to a profile or to a private window based on their domain or URL.
struct LinkRule: Codable, Identifiable, Hashable {
    enum Target: Codable, Hashable { case profile(UUID), privateWindow }
    var id = UUID()
    /// "example.com" (matches subdomains too) or "example.com/some/path" (URL prefix).
    var pattern: String
    var target: Target

    func matches(_ url: URL) -> Bool {
        guard let host = url.host()?.lowercased() else { return false }
        let p = pattern.lowercased()
            .replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
        guard !p.isEmpty else { return false }
        let bareHost = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if let slash = p.firstIndex(of: "/") {
            let domain = String(p[..<slash]).replacingOccurrences(of: "www.", with: "")
            let path = String(p[slash...])
            return (bareHost == domain || bareHost.hasSuffix("." + domain)) && url.path().lowercased().hasPrefix(path)
        }
        let domain = p.replacingOccurrences(of: "www.", with: "")
        return bareHost == domain || bareHost.hasSuffix("." + domain)
    }
}

@Observable @MainActor
final class ProfileManager {
    static let shared = ProfileManager()

    private(set) var shares: [Share] = []
    private(set) var profiles: [Profile] = []
    var linkRules: [LinkRule] = [] { didSet { save() } }

    @ObservationIgnored private var dataStores: [UUID: WKWebsiteDataStore] = [:]
    @ObservationIgnored private var histories: [UUID: HistoryStore] = [:]

    private var file: URL { BrowserStore.supportDirectory.appending(path: "profiles.json") }
    private struct Saved: Codable { var shares: [Share]; var profiles: [Profile]; var linkRules: [LinkRule] }

    private init() {
        if let d = try? Data(contentsOf: file), let s = try? JSONDecoder().decode(Saved.self, from: d), !s.profiles.isEmpty {
            shares = s.shares; profiles = s.profiles; linkRules = s.linkRules
        } else {
            let share = Share(id: UUID(), name: "Personal", created: Date(), isDefault: true)
            shares = [share]
            profiles = [Profile(id: UUID(), name: "Personal", emoji: "🏠", colorIndex: 0, shareID: share.id)]
            save()
        }
    }

    private func save() {
        if let d = try? JSONEncoder().encode(Saved(shares: shares, profiles: profiles, linkRules: linkRules)) {
            try? d.write(to: file, options: .atomic)
        }
    }

    func share(_ id: UUID) -> Share? { shares.first { $0.id == id } }
    func profile(_ id: UUID) -> Profile? { profiles.first { $0.id == id } }
    func profiles(using share: Share) -> [Profile] { profiles.filter { $0.shareID == share.id } }

    // MARK: Per-share data

    /// Cookies, logins and site data for a share. The original share keeps WebKit's default store.
    func dataStore(for shareID: UUID) -> WKWebsiteDataStore {
        if let s = dataStores[shareID] { return s }
        let store = share(shareID)?.isDefault == true ? WKWebsiteDataStore.default() : WKWebsiteDataStore(forIdentifier: shareID)
        dataStores[shareID] = store
        return store
    }

    func history(for shareID: UUID) -> HistoryStore {
        if let h = histories[shareID] { return h }
        let file = share(shareID)?.isDefault == true
            ? BrowserStore.supportDirectory.appending(path: "history.json")
            : BrowserStore.supportDirectory.appending(path: "history-\(shareID.uuidString).json")
        let h = HistoryStore(file: file)
        histories[shareID] = h
        return h
    }

    /// Keychain tag for a share's saved passwords (nil = the original share).
    func passwordDomain(for shareID: UUID) -> String? {
        share(shareID)?.isDefault == true ? nil : "explofari-\(shareID.uuidString)"
    }

    // MARK: Editing

    @discardableResult
    func addShare(name: String) -> Share {
        let s = Share(id: UUID(), name: name.isEmpty ? "Share \(shares.count + 1)" : name, created: Date(), isDefault: false)
        shares.append(s)
        save()
        return s
    }

    func renameShare(_ id: UUID, to name: String) {
        guard let i = shares.firstIndex(where: { $0.id == id }), !name.isEmpty else { return }
        shares[i].name = name
        save()
    }

    /// Only a share no profile uses can be deleted; its cookies, logins and history go with it.
    func deleteShare(_ id: UUID) {
        guard let s = share(id), !s.isDefault, profiles.allSatisfy({ $0.shareID != id }) else { return }
        shares.removeAll { $0.id == id }
        dataStores[id] = nil
        histories[id]?.clear()
        histories[id] = nil
        WKWebsiteDataStore.remove(forIdentifier: id) { _ in }
        save()
    }

    func clearData(of id: UUID) {
        let store = dataStore(for: id)
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
        history(for: id).clear()
    }

    @discardableResult
    func addProfile(name: String, emoji: String, colorIndex: Int, shareID: UUID) -> Profile {
        let p = Profile(id: UUID(), name: name.isEmpty ? "Profile \(profiles.count + 1)" : name,
                        emoji: emoji.isEmpty ? "✦" : String(emoji.prefix(2)), colorIndex: colorIndex, shareID: shareID)
        profiles.append(p)
        save()
        WindowModel.all.forEach { $0.profileAdded(p) }
        return p
    }

    /// Name, emoji and colour can change; the share can't.
    func update(_ id: UUID, name: String, emoji: String, colorIndex: Int) {
        guard let i = profiles.firstIndex(where: { $0.id == id }) else { return }
        if !name.isEmpty { profiles[i].name = name }
        if !emoji.isEmpty { profiles[i].emoji = String(emoji.prefix(2)) }
        profiles[i].colorIndex = colorIndex
        save()
    }

    func deleteProfile(_ id: UUID) {
        guard profiles.count > 1 else { return }
        profiles.removeAll { $0.id == id }
        linkRules.removeAll { $0.target == .profile(id) }
        try? FileManager.default.removeItem(at: BrowserStore.sessionURL(for: id))
        save()
        WindowModel.all.forEach { $0.profileRemoved(id) }
    }

    func moveProfile(from: IndexSet, to: Int) {
        profiles.move(fromOffsets: from, toOffset: to)
        save()
    }

    func rule(for url: URL) -> LinkRule? { linkRules.first { $0.matches(url) } }
}

// MARK: - Window: one browser window showing one profile at a time

/// A normal window holds a BrowserStore per profile and shows one. Switch with a two-finger
/// swipe over the sidebar, ⌥← / ⌥→, or the profile menu.
@Observable @MainActor
final class WindowModel {
    nonisolated(unsafe) private static var registry: [WeakModel] = []
    private struct WeakModel { weak var model: WindowModel? }
    static var all: [WindowModel] { registry.compactMap(\.model) }

    var stores: [BrowserStore]
    var index: Int
    /// +1 when moving to the next profile, -1 to the previous (drives the slide direction).
    var direction: Int = 1
    @ObservationIgnored weak var window: NSWindow?

    var current: BrowserStore { stores[min(index, stores.count - 1)] }

    init(stores: [BrowserStore], index: Int = 0) {
        self.stores = stores
        self.index = index
        Self.registry.removeAll { $0.model == nil }
        Self.registry.append(WeakModel(model: self))
    }

    static func model(for window: NSWindow?) -> WindowModel? { all.first { $0.window === window && window != nil } }
    static func model(containing store: BrowserStore) -> WindowModel? { all.first { $0.stores.contains { $0 === store } } }

    func select(_ i: Int) {
        guard stores.indices.contains(i), i != index else { return }
        direction = i > index ? 1 : -1
        current.saveNow()
        withAnimation(Motion.scaled(.spring(response: 0.5, dampingFraction: 0.95))) { index = i }
        Haptics.play(.profileSwitch)
        Settings.shared.lastProfileID = current.profileID
    }

    func next() { if stores.count > 1 { select((index + 1) % stores.count) } }
    func previous() { if stores.count > 1 { select((index - 1 + stores.count) % stores.count) } }

    func select(profile id: UUID) { if let i = stores.firstIndex(where: { $0.profileID == id }) { select(i) } }

    func profileAdded(_ p: Profile) {
        let s = BrowserStore(profile: p)
        s.window = window
        stores.append(s)
    }

    func profileRemoved(_ id: UUID) {
        guard let i = stores.firstIndex(where: { $0.profileID == id }) else { return }
        let s = stores.remove(at: i)
        AppState.shared.unregister(s, recordClosed: false)
        index = min(index, stores.count - 1)
    }
}

// MARK: - Routing links by rule

@MainActor
enum LinkRouter {
    /// If a rule sends `url` somewhere other than `from`, opens it there and returns true.
    @discardableResult
    static func route(_ url: URL, from store: BrowserStore?) -> Bool {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), let rule = ProfileManager.shared.rule(for: url) else { return false }
        switch rule.target {
        case .privateWindow:
            if store?.isPrivate == true { return false }
            if let priv = AppState.shared.stores.first(where: { $0.isPrivate && !$0.isAnonymous }) {
                priv.newTab(url: url)
                priv.window?.makeKeyAndOrderFront(nil)
            } else {
                AppState.shared.pendingPrivateURLs.append(url)
                AppState.performMenuItem(titled: "New Private Window")
            }
            store?.flash("Opened in a private window (link rule)")
            return true
        case .profile(let pid):
            if store?.profileID == pid { return false }
            guard ProfileManager.shared.profile(pid) != nil else { return false }
            let model = store.flatMap(WindowModel.model(containing:)) ?? WindowModel.all.first
            guard let model, let target = model.stores.first(where: { $0.profileID == pid }) else { return false }
            model.select(profile: pid)
            target.newTab(url: url)
            return true
        }
    }
}

// MARK: - Haptics

/// Trackpad haptics (Force Touch trackpads), each event switchable in Settings.
@MainActor
enum Haptics {
    enum Event: String, CaseIterable, Identifiable {
        case newTab = "New tab", closeTab = "Close tab", folderNamed = "Folder named by Apple Intelligence"
        case pullRefresh = "Pull to refresh", swipeNavigation = "Back / forward", profileSwitch = "Switch profile"
        case tabSleep = "Tab goes to sleep"
        var id: String { rawValue }
        var pattern: NSHapticFeedbackManager.FeedbackPattern {
            switch self {
            case .newTab, .closeTab, .swipeNavigation: .alignment
            case .profileSwitch, .pullRefresh: .levelChange
            case .folderNamed, .tabSleep: .generic
            }
        }
    }

    static func play(_ e: Event) {
        guard Settings.shared.hapticsEnabled, !Settings.shared.disabledHaptics.contains(e.rawValue) else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(e.pattern, performanceTime: .now)
    }
}

// MARK: - Trackpad gestures

/// Two-finger swipes: left/right over the sidebar switches profile; pulling down at the top of
/// a page refreshes it (like Safari). Events are only observed, never swallowed.
@MainActor
final class GestureTracker {
    static let shared = GestureTracker()
    private var swipeX: CGFloat = 0
    private var swipeDone = false
    private var pull: CGFloat = 0
    private var pulling: BrowserStore?
    private var startedAtTop = false
    static let pullThreshold: CGFloat = 130

    func handle(_ e: NSEvent) {
        guard e.hasPreciseScrollingDeltas, let window = e.window,
              let model = WindowModel.model(for: window) else { return }
        let store = model.current
        let p = e.locationInWindow
        let sidebarEdge = store.showSidebar && Settings.shared.tabLayout == .vertical ? Settings.shared.sidebarWidth + 6 : 0

        if e.phase == .began { swipeX = 0; swipeDone = false; pull = 0; pulling = nil }

        // Profile swipe over the sidebar.
        if p.x < sidebarEdge, model.stores.count > 1, abs(e.scrollingDeltaX) > abs(e.scrollingDeltaY) {
            swipeX += e.scrollingDeltaX
            if !swipeDone, abs(swipeX) > 45 {
                swipeDone = true
                if swipeX < 0 { model.next() } else { model.previous() } // fingers move left → next
            }
            return
        }

        // Pull to refresh at the top of the page.
        guard Settings.shared.pullToRefresh, p.x > sidebarEdge, let tab = store.selectedTab, tab.webView != nil, !tab.isInternal else { return }
        switch e.phase {
        case .began, .changed:
            if e.phase == .began { startedAtTop = tab.atTop }
            if pulling === store {
                // Already pulling: follow the fingers both ways (the page may scroll as you push
                // back up, which used to freeze the pull at its peak), so pushing back cancels.
                pull = max(0, pull + e.scrollingDeltaY)
                if pull == 0 { pulling = nil }
            } else {
                // Only start a pull from a page that was already at the top when the fingers went
                // down, so flinging up to the top doesn't turn into a refresh.
                guard startedAtTop, tab.atTop, e.scrollingDeltaY > 0 else { return }
                pull = e.scrollingDeltaY
                pulling = store
            }
            store.pullProgress = min(1, pull / Self.pullThreshold)
        case .ended, .cancelled:
            if pulling === store, pull >= Self.pullThreshold {
                tab.webView?.reload()
                Haptics.play(.pullRefresh)
            }
            pull = 0
            pulling = nil
            withAnimation(Motion.snappy) { store.pullProgress = 0 }
        default: break
        }
    }
}
