import AppKit
import Foundation
import Observation
import SwiftUI

enum TabLayout: String, CaseIterable, Identifiable, Codable {
    case vertical, horizontal
    var id: String { rawValue }
    var label: String { self == .vertical ? "Sidebar" : "Top bar" }
}

enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }
    var label: String { rawValue.capitalized }

    /// Applies app-wide: windows, menus and web pages (prefers-color-scheme) all follow.
    @MainActor func apply() {
        switch self {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }
}

/// Brand palette (colorhunt f63049-d02752-8a244b-111f35).
enum Brand {
    static let red = Color(hex: 0xF63049)
    static let crimson = Color(hex: 0xD02752)
    static let plum = Color(hex: 0x8A244B)
    static let navy = Color(hex: 0x111F35)
    static let periwinkle = Color(hex: 0x8E9CC9)
    static let appName = "2d.explofari"
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: opacity)
    }
}

/// A search engine. `suggest` returns OpenSearch-style JSON (["query", ["s1", "s2", …]]).
struct SearchEngine: Identifiable, Hashable {
    let id: String
    let name: String
    let template: String
    let suggest: String?
    let openSource: Bool
    var note: String = ""

    static let searxngID = "searxng"
    static let customID = "custom"

    static let builtIn: [SearchEngine] = [
        .init(id: "duckduckgo", name: "DuckDuckGo", template: "https://duckduckgo.com/?q=%s",
              suggest: "https://duckduckgo.com/ac/?q=%s&type=list", openSource: false),
        .init(id: "google", name: "Google", template: "https://www.google.com/search?q=%s",
              suggest: "https://suggestqueries.google.com/complete/search?client=firefox&q=%s", openSource: false),
        .init(id: "bing", name: "Bing", template: "https://www.bing.com/search?q=%s",
              suggest: "https://api.bing.com/osjson.aspx?query=%s", openSource: false),
        .init(id: "brave", name: "Brave Search", template: "https://search.brave.com/search?q=%s",
              suggest: "https://search.brave.com/api/suggest?q=%s", openSource: false),
        .init(id: "startpage", name: "Startpage", template: "https://www.startpage.com/do/search?q=%s", suggest: nil, openSource: false),
        .init(id: "kagi", name: "Kagi", template: "https://kagi.com/search?q=%s", suggest: nil, openSource: false),
        .init(id: "ecosia", name: "Ecosia", template: "https://www.ecosia.org/search?q=%s", suggest: nil, openSource: false),
        .init(id: "mojeek", name: "Mojeek", template: "https://www.mojeek.com/search?q=%s", suggest: nil, openSource: false,
              note: "Independent index"),
        .init(id: "marginalia", name: "Marginalia", template: "https://search.marginalia.nu/search?query=%s", suggest: nil, openSource: true,
              note: "Open-source, independent search engine"),
    ]
}

/// App-wide preferences, persisted in UserDefaults.
@Observable @MainActor
final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    var tabLayout: TabLayout { didSet { d.set(tabLayout.rawValue, forKey: "tabLayout") } }
    var appearance: AppAppearance { didSet { d.set(appearance.rawValue, forKey: "appearance"); appearance.apply() } }
    var sidebarWidth: Double { didSet { d.set(sidebarWidth, forKey: "sidebarWidth") } }
    var blockAds: Bool { didSet { d.set(blockAds, forKey: "blockAds"); WebEngine.shared.settingsChanged() } }
    var blockTrackers: Bool { didSet { d.set(blockTrackers, forKey: "blockTrackers"); WebEngine.shared.settingsChanged() } }
    var blockCookieBanners: Bool { didSet { d.set(blockCookieBanners, forKey: "blockCookies"); WebEngine.shared.settingsChanged() } }
    var uBlockLiteEnabled: Bool { didSet { d.set(uBlockLiteEnabled, forKey: "uBOL"); Task { await ExtensionManager.shared.syncUBlockLite() } } }
    var antiFingerprinting: Bool { didSet { d.set(antiFingerprinting, forKey: "antiFP"); WebEngine.shared.settingsChanged() } }
    var globalPrivacyControl: Bool { didSet { d.set(globalPrivacyControl, forKey: "gpc") } }
    var matchPageColor: Bool { didSet { d.set(matchPageColor, forKey: "matchColor") } }
    /// true: the sidebar takes the website's own colour (light or dark). false: a subtle tint
    /// of it over the app's light/dark mode.
    var strongColorMatch: Bool { didSet { d.set(strongColorMatch, forKey: "strongColorMatch") } }
    /// Glassy "spatial" restyle of YouTube.
    var youtubeSpatial: Bool { didSet { d.set(youtubeSpatial, forKey: "youtubeSpatial"); WebEngine.shared.settingsChanged() } }
    var autoFolders: Bool { didSet { d.set(autoFolders, forKey: "autoFolders") } }
    var autoRenameFolders: Bool { didSet { d.set(autoRenameFolders, forKey: "autoRename") } }
    var nestLinkedTabs: Bool { didSet { d.set(nestLinkedTabs, forKey: "nestLinks") } }
    /// After ⌘N / ⇧⌘N saves a page to Notes: open that note (true) or stay on the page (false).
    var openNoteAfterClip: Bool { didSet { d.set(openNoteAfterClip, forKey: "openNoteAfterClip") } }
    /// Right-click "Open Link in New Tab" / ⌘-click: switch to the new tab (false) or stay put (true).
    var openLinksInBackground: Bool { didSet { d.set(openLinksInBackground, forKey: "linksInBackground") } }
    /// Minutes of inactivity before a background tab is put to sleep (0 = never).
    var hibernateAfterMinutes: Int { didSet { d.set(hibernateAfterMinutes, forKey: "hibernate") } }
    var searchEngineID: String { didSet { d.set(searchEngineID, forKey: "searchEngine") } }
    var customSearchTemplate: String { didSet { d.set(customSearchTemplate, forKey: "customSearch") } }
    var searchSuggestions: Bool { didSet { d.set(searchSuggestions, forKey: "suggestions") } }
    var allowlist: [String] { didSet { d.set(allowlist, forKey: "allowlist") } }
    /// Profile a new window opens on.
    var lastProfileID: UUID? { didSet { d.set(lastProfileID?.uuidString, forKey: "lastProfile") } }
    var hapticsEnabled: Bool { didSet { d.set(hapticsEnabled, forKey: "haptics") } }
    /// 0 = off, 0.7 = slow, 1 = normal, 1.4 = fast (applied to every animation via Motion).
    var animationSpeed: Double { didSet { d.set(animationSpeed, forKey: "animationSpeed"); Motion.speed = animationSpeed } }
    /// Settings window pane to show next (set by "Manage Profiles…" etc.).
    var settingsPane: String?
    /// Haptic events the user turned off (Haptics.Event raw values).
    var disabledHaptics: [String] { didSet { d.set(disabledHaptics, forKey: "disabledHaptics") } }
    var pullToRefresh: Bool { didSet { d.set(pullToRefresh, forKey: "pullToRefresh") } }
    /// Extensions whose buttons are pinned to the toolbar (the rest live in the 🧩 menu).
    var unpinnedExtensions: [String] { didSet { d.set(unpinnedExtensions, forKey: "unpinnedExtensions") } }
    func isPinned(extension id: String) -> Bool { !unpinnedExtensions.contains(id) }
    func setPinned(_ pinned: Bool, extension id: String) {
        unpinnedExtensions.removeAll { $0 == id }
        if !pinned { unpinnedExtensions.append(id) }
    }
    /// SOCKS5 proxy used by Anonymous windows ("host:port", e.g. Tor on 127.0.0.1:9150).
    var anonymousProxy: String { didSet { d.set(anonymousProxy, forKey: "anonProxy") } }
    var lastFilterUpdate: Date? { didSet { d.set(lastFilterUpdate, forKey: "lastFilterUpdate") } }

    var adBlockEnabled: Bool { blockAds || blockTrackers || blockCookieBanners }

    private init() {
        d.register(defaults: [
            "tabLayout": TabLayout.vertical.rawValue, "sidebarWidth": 260.0, "blockAds": true, "blockTrackers": true,
            "blockCookies": true, "uBOL": true, "antiFP": true, "gpc": true, "matchColor": true, "autoFolders": true,
            "autoRename": true, "nestLinks": true, "linksInBackground": false, "hibernate": 15, "searchEngine": "duckduckgo", "suggestions": true,
            "anonProxy": "127.0.0.1:9150", "customSearch": "",
        ])
        tabLayout = TabLayout(rawValue: d.string(forKey: "tabLayout") ?? "") ?? .vertical
        appearance = AppAppearance(rawValue: d.string(forKey: "appearance") ?? "") ?? .system
        sidebarWidth = d.double(forKey: "sidebarWidth")
        blockAds = d.bool(forKey: "blockAds")
        blockTrackers = d.bool(forKey: "blockTrackers")
        blockCookieBanners = d.bool(forKey: "blockCookies")
        uBlockLiteEnabled = d.bool(forKey: "uBOL")
        antiFingerprinting = d.bool(forKey: "antiFP")
        globalPrivacyControl = d.bool(forKey: "gpc")
        matchPageColor = d.bool(forKey: "matchColor")
        strongColorMatch = d.object(forKey: "strongColorMatch") as? Bool ?? true
        youtubeSpatial = d.object(forKey: "youtubeSpatial") as? Bool ?? true
        autoFolders = d.bool(forKey: "autoFolders")
        autoRenameFolders = d.bool(forKey: "autoRename")
        nestLinkedTabs = d.bool(forKey: "nestLinks")
        openNoteAfterClip = d.bool(forKey: "openNoteAfterClip")
        openLinksInBackground = d.bool(forKey: "linksInBackground")
        hibernateAfterMinutes = d.integer(forKey: "hibernate")
        searchEngineID = d.string(forKey: "searchEngine") ?? "duckduckgo"
        customSearchTemplate = d.string(forKey: "customSearch") ?? ""
        searchSuggestions = d.bool(forKey: "suggestions")
        allowlist = d.stringArray(forKey: "allowlist") ?? []
        lastProfileID = d.string(forKey: "lastProfile").flatMap(UUID.init(uuidString:))
        hapticsEnabled = d.object(forKey: "haptics") as? Bool ?? true
        let speed = d.object(forKey: "animationSpeed") as? Double ?? 1
        animationSpeed = speed
        Motion.speed = speed
        disabledHaptics = d.stringArray(forKey: "disabledHaptics") ?? []
        pullToRefresh = d.object(forKey: "pullToRefresh") as? Bool ?? true
        unpinnedExtensions = d.stringArray(forKey: "unpinnedExtensions") ?? []
        anonymousProxy = d.string(forKey: "anonProxy") ?? ""
        lastFilterUpdate = d.object(forKey: "lastFilterUpdate") as? Date
    }

    /// The engine in use. SearXNG resolves to the local instance's port.
    var searchEngine: SearchEngine {
        switch searchEngineID {
        case SearchEngine.searxngID where SearXNG.shared.isInstalled:
            let base = SearXNG.shared.baseURL
            return .init(id: SearchEngine.searxngID, name: "SearXNG", template: base + "/search?q=%s",
                         suggest: base + "/autocompleter?q=%s", openSource: true)
        case SearchEngine.customID where customSearchTemplate.contains("%s"):
            return .init(id: SearchEngine.customID, name: "Custom", template: customSearchTemplate, suggest: nil, openSource: false)
        default:
            return SearchEngine.builtIn.first { $0.id == searchEngineID } ?? SearchEngine.builtIn[0]
        }
    }

    func searchURL(for query: String) -> URL? {
        let q = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed.subtracting(CharacterSet(charactersIn: "&+=?#"))) ?? query
        if searchEngine.id == SearchEngine.searxngID { SearXNG.shared.ensureRunning() }
        return URL(string: searchEngine.template.replacingOccurrences(of: "%s", with: q))
    }

    func isAllowlisted(_ host: String?) -> Bool {
        guard let host else { return false }
        return allowlist.contains { host == $0 || host.hasSuffix("." + $0) }
    }

    func toggleAllowlist(_ host: String) {
        let h = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        if let i = allowlist.firstIndex(of: h) { allowlist.remove(at: i) } else { allowlist.append(h) }
    }
}

/// The address in what the user typed or pasted (a full link, or a bare domain like
/// "example.com/page"), or nil when it should be searched instead.
@MainActor func directURL(_ raw: String) -> URL? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    let schemes = ["http", "https", "file", "about", "data"]
    if let u = URL(string: text), let scheme = u.scheme, schemes.contains(scheme.lowercased()) { return u }
    // A pasted link with characters URL(string:) rejects (spaces, unicode…): percent-encode it.
    if let scheme = text.split(separator: ":", maxSplits: 1).first, schemes.contains(scheme.lowercased()), text.contains("://"),
       let encoded = text.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed.union(CharacterSet(charactersIn: "#%"))),
       let u = URL(string: encoded) { return u }
    let looksLikeHost = !text.contains(" ") && (text.contains(".") || text.hasPrefix("localhost")) && !text.hasSuffix(".")
    if looksLikeHost, let u = URL(string: (text.hasPrefix("localhost") || text.hasPrefix("127.") ? "http://" : "https://") + text), u.host != nil {
        return u
    }
    return nil
}

/// Turns what the user typed into a URL: a URL, a bare domain, or a search.
@MainActor func resolveInput(_ raw: String) -> URL? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    return directURL(text) ?? Settings.shared.searchURL(for: text)
}
