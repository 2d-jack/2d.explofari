import AppKit
import Observation
import Security
import WebKit

// MARK: - App state

/// Tracks open windows so menus, extensions and the memory manager can reach them.
@Observable @MainActor
final class AppState {
    static let shared = AppState()
    private var weakStores: [WeakBox] = []
    private struct WeakBox { weak var store: BrowserStore? }

    var stores: [BrowserStore] { weakStores.compactMap(\.store) }

    enum ClosedItem {
        case tab(BrowserStore.Snapshot.T, interaction: Any?, groupName: String?)
        case window(BrowserStore.Snapshot)
    }
    /// Recently closed tabs and windows, newest last (⇧⌘T).
    @ObservationIgnored var closedItems: [ClosedItem] = []
    /// Links handed to the app before a window was ready.
    @ObservationIgnored var pendingURLs: [URL] = []
    /// A closed window's tabs, picked up by the next window that opens.
    @ObservationIgnored var pendingWindowRestore: BrowserStore.Snapshot?

    func recordClosed(_ item: ClosedItem) {
        closedItems.append(item)
        if closedItems.count > 40 { closedItems.removeFirst() }
    }
    var primaryStore: BrowserStore? { stores.first { !$0.isPrivate } }
    var focusedStore: BrowserStore? {
        stores.first { $0.window?.isKeyWindow == true } ?? stores.first { $0.window?.isMainWindow == true } ?? primaryStore
    }

    /// Opens the Settings window through its menu command (SwiftUI owns the window).
    func openSettingsRequest() {
        for top in NSApp.mainMenu?.items ?? [] {
            if let sub = top.submenu, let i = sub.items.firstIndex(where: { $0.title.hasPrefix("Settings") }) {
                sub.performActionForItem(at: i); return
            }
        }
    }

    func register(_ store: BrowserStore) {
        weakStores.removeAll { $0.store == nil }
        weakStores.append(WeakBox(store: store))
    }

    func unregister(_ store: BrowserStore, recordClosed record: Bool = true) {
        if store.extensionsEnabled { ExtensionManager.shared.controller.didCloseWindow(store) }
        store.saveNow()
        store.releaseSession()
        if record, !store.isPrivate, store.tabs.contains(where: { $0.url != nil }) { recordClosed(.window(store.snapshot)) }
        for t in store.tabs { t.close() }
        weakStores.removeAll { $0.store == nil || $0.store === store }
    }

    /// Links waiting for a private window to open (link rules).
    @ObservationIgnored var pendingPrivateURLs: [URL] = []

    /// Runs a menu command by title (for opening windows from non-SwiftUI code).
    static func performMenuItem(titled title: String) {
        for top in NSApp.mainMenu?.items ?? [] {
            if let sub = top.submenu, let i = sub.items.firstIndex(where: { $0.title == title }) {
                sub.performActionForItem(at: i); return
            }
        }
    }

    func tab(for webView: WKWebView) -> BrowserTab? {
        for s in stores { if let t = s.tabs.first(where: { $0.webView === webView }) { return t } }
        return nil
    }
}

// MARK: - Memory manager

/// Keeps memory low: idle background tabs are unloaded, and on memory pressure every
/// background tab is unloaded at once. Unloaded tabs restore their history when selected.
@MainActor
final class MemoryManager {
    static let shared = MemoryManager()
    private var timer: Timer?
    private var pressure: DispatchSourceMemoryPressure?

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            MainActor.assumeIsolated {
                let minutes = Settings.shared.hibernateAfterMinutes
                guard minutes > 0 else { return }
                AppState.shared.stores.forEach { $0.hibernateIdleTabs(olderThan: minutes) }
            }
        }
        let src = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        src.setEventHandler {
            MainActor.assumeIsolated { AppState.shared.stores.forEach { $0.hibernateIdleTabs(olderThan: 0, force: true) } }
        }
        src.resume()
        pressure = src
    }

    /// Resident memory of the Halo UI process (web content runs in separate WebKit processes).
    static func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : 0
    }
}

// MARK: - Task manager sampling

/// Per-process memory/CPU for the task manager. Each tab's page runs in a WebKit content
/// process; we read its pid and sample `proc_pid_rusage`.
@MainActor
final class ProcessSampler {
    struct Sample { var memoryMB: Double; var cpu: Double }
    private var last: [pid_t: (cpu: UInt64, at: UInt64)] = [:]
    private let timebase: mach_timebase_info_data_t = { var t = mach_timebase_info_data_t(); mach_timebase_info(&t); return t }()

    static func pid(of webView: WKWebView?) -> pid_t? {
        guard let wv = webView else { return nil }
        // WebKit keeps this SPI stable; it's how Safari's own tooling finds a tab's process.
        let n = (wv.value(forKey: "_webProcessIdentifier") as? NSNumber)?.int32Value ?? 0
        return n > 0 ? n : nil
    }

    func sample(_ pid: pid_t) -> Sample? {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        guard ok == 0 else { return nil }
        let cpuTicks = info.ri_user_time + info.ri_system_time
        let cpuNs = cpuTicks * UInt64(timebase.numer) / UInt64(max(timebase.denom, 1))
        let now = DispatchTime.now().uptimeNanoseconds
        var pct = 0.0
        if let prev = last[pid], now > prev.at { pct = Double(cpuNs &- prev.cpu) / Double(now - prev.at) * 100 }
        last[pid] = (cpuNs, now)
        return Sample(memoryMB: Double(info.ri_phys_footprint) / 1_048_576, cpu: max(0, pct))
    }
}

// MARK: - Passwords

struct PendingCredential: Equatable {
    let host: String
    let user: String
    let password: String
}

struct Credential: Identifiable, Hashable {
    var id: String { host + "|" + user }
    let host: String
    let user: String
    let password: String
}

/// Saves and fills website passwords in the macOS Keychain (internet-password items, the
/// same kind Safari uses). When Halo is signed with a team that has the keychain-sharing
/// entitlement, items are marked synchronizable so they sync through iCloud Keychain and
/// show up in Apple's Passwords app; otherwise they stay in the local login keychain.
@MainActor
final class PasswordManager {
    static let shared = PasswordManager()
    private var never: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "neverSave") ?? [])

    private func baseQuery(host: String? = nil) -> [String: Any] {
        var q: [String: Any] = [kSecClass as String: kSecClassInternetPassword,
                                kSecAttrSynchronizable as String: kSecAttrSynchronizableAny]
        if let host { q[kSecAttrServer as String] = host }
        return q
    }

    /// Saved logins for a host in one share (nil share = the original share).
    func credentials(for host: String, share: UUID? = nil) -> [Credential] {
        let domain = share.flatMap { ProfileManager.shared.passwordDomain(for: $0) }
        return allCredentialsRaw(for: host).filter { $0.domain == domain }.map(\.cred)
    }

    private func allCredentialsRaw(for host: String) -> [(cred: Credential, domain: String?)] {
        var hosts = [host]
        if host.hasPrefix("www.") { hosts.append(String(host.dropFirst(4))) } else { hosts.append("www." + host) }
        return hosts.flatMap { h -> [(cred: Credential, domain: String?)] in
            var q = baseQuery(host: h)
            q[kSecMatchLimit as String] = kSecMatchLimitAll
            q[kSecReturnAttributes as String] = true
            q[kSecReturnData as String] = true
            var out: CFTypeRef?
            guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] else { return [] }
            return items.compactMap {
                guard let data = $0[kSecValueData as String] as? Data, let pw = String(data: data, encoding: .utf8) else { return nil }
                let domain = ($0[kSecAttrSecurityDomain as String] as? String).flatMap { $0.hasPrefix("explofari-") ? $0 : nil }
                return (Credential(host: h, user: $0[kSecAttrAccount as String] as? String ?? "", password: pw), domain)
            }
        }
    }

    func allCredentials() -> [Credential] {
        var q = baseQuery()
        q[kSecMatchLimit as String] = kSecMatchLimitAll
        q[kSecReturnAttributes as String] = true
        q[kSecAttrLabel as String] = nil
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let items = out as? [[String: Any]] else { return [] }
        return items.compactMap {
            guard ($0[kSecAttrComment as String] as? String) == "2d.explofari" else { return nil }
            return Credential(host: $0[kSecAttrServer as String] as? String ?? "", user: $0[kSecAttrAccount as String] as? String ?? "", password: "")
        }.sorted { $0.host < $1.host }
    }

    @discardableResult
    func save(_ c: PendingCredential, share: UUID? = nil) -> Bool {
        let domain = share.flatMap { ProfileManager.shared.passwordDomain(for: $0) }
        delete(host: c.host, user: c.user, domain: domain)
        var item = baseQuery(host: c.host)
        if let domain { item[kSecAttrSecurityDomain as String] = domain }
        item[kSecAttrAccount as String] = c.user
        item[kSecValueData as String] = Data(c.password.utf8)
        item[kSecAttrProtocol as String] = kSecAttrProtocolHTTPS
        item[kSecAttrLabel as String] = c.host
        item[kSecAttrComment as String] = "2d.explofari"
        item[kSecAttrSynchronizable as String] = true
        var status = SecItemAdd(item as CFDictionary, nil)
        if status != errSecSuccess {
            // No iCloud Keychain entitlement in this build → keep it in the local login keychain.
            item[kSecAttrSynchronizable as String] = false
            status = SecItemAdd(item as CFDictionary, nil)
        }
        return status == errSecSuccess
    }

    func delete(host: String, user: String, domain: String? = nil) {
        var q = baseQuery(host: host)
        q[kSecAttrAccount as String] = user
        if let domain { q[kSecAttrSecurityDomain as String] = domain }
        SecItemDelete(q as CFDictionary)
    }

    func isNever(_ host: String) -> Bool { never.contains(host) }
    func setNever(_ host: String) {
        never.insert(host)
        UserDefaults.standard.set(Array(never), forKey: "neverSave")
    }

    func fill(_ c: Credential, in webView: WKWebView) {
        Task {
            _ = try? await webView.callAsyncJavaScript("return window.__haloFill(u, p)", arguments: ["u": c.user, "p": c.password],
                                                        in: nil, contentWorld: WebEngine.shared.appWorld)
        }
    }

    /// Opens Apple's Passwords app (macOS 15+).
    static func openPasswordsApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords") {
            NSWorkspace.shared.openApplication(at: url, configuration: .init())
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.Passwords-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }
}

// MARK: - Downloads

@Observable @MainActor
final class DownloadManager: NSObject, WKDownloadDelegate {
    static let shared = DownloadManager()
    struct Item: Identifiable { let id = UUID(); var name: String; var url: URL?; var done = false; var failed = false }
    var items: [Item] = []
    private var map: [ObjectIdentifier: UUID] = [:]

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String) async -> URL? {
        let dir = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        var dest = dir.appending(path: suggestedFilename)
        let base = dest.deletingPathExtension().lastPathComponent, ext = dest.pathExtension
        var n = 1
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = dir.appending(path: "\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)")); n += 1
        }
        let item = Item(name: dest.lastPathComponent, url: dest)
        items.insert(item, at: 0)
        map[ObjectIdentifier(download)] = item.id
        AppState.shared.focusedStore?.flash("Downloading \(item.name)")
        return dest
    }

    func downloadDidFinish(_ download: WKDownload) {
        update(download) { $0.done = true }
        if let i = items.first(where: { $0.id == map[ObjectIdentifier(download)] }) {
            AppState.shared.focusedStore?.flash("Downloaded \(i.name)")
            if let url = i.url { DistributedNotificationCenter.default().post(name: .init("com.apple.DownloadFileFinished"), object: url.path) }
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        update(download) { $0.failed = true }
    }

    private func update(_ d: WKDownload, _ f: (inout Item) -> Void) {
        guard let id = map[ObjectIdentifier(d)], let i = items.firstIndex(where: { $0.id == id }) else { return }
        f(&items[i])
    }
}

// MARK: - Favicons

@MainActor
final class FaviconCache {
    static let shared = FaviconCache()
    private var cache: [URL: NSImage] = [:]
    private let session = URLSession(configuration: .ephemeral)

    func icon(for url: URL, privateMode: Bool) async -> NSImage? {
        if let img = cache[url] { return img }
        guard let (data, resp) = try? await session.data(from: url),
              (resp as? HTTPURLResponse)?.statusCode ?? 200 < 400,
              let img = NSImage(data: data), img.isValid else { return nil }
        if !privateMode { cache[url] = img }
        return img
    }
}

// MARK: - History (for address-bar suggestions; never written by private windows)

@MainActor
final class HistoryStore {
    /// History of the first profile's share (for places with no window context).
    static var shared: HistoryStore {
        let pm = ProfileManager.shared
        return pm.history(for: pm.profiles.first?.shareID ?? pm.shares[0].id)
    }
    struct Entry: Codable, Hashable { var url: URL; var title: String; var visits: Int; var last: Date }
    private(set) var entries: [Entry] = []
    /// nil = in memory only (private windows).
    private let fileURL: URL?
    private var saveTask: Task<Void, Never>?

    init(file: URL?) {
        fileURL = file
        if let file, let d = try? Data(contentsOf: file), let e = try? JSONDecoder().decode([Entry].self, from: d) { entries = e }
    }

    func record(url: URL?, title: String) {
        guard let url, ["http", "https"].contains(url.scheme ?? "") else { return }
        if let i = entries.firstIndex(where: { $0.url == url }) {
            entries[i].visits += 1; entries[i].last = Date(); if !title.isEmpty { entries[i].title = title }
        } else {
            entries.append(Entry(url: url, title: title, visits: 1, last: Date()))
        }
        if entries.count > 3000 { entries = Array(entries.sorted { $0.last > $1.last }.prefix(2500)) }
        saveTask?.cancel()
        guard let fileURL else { return }
        saveTask = Task { try? await Task.sleep(for: .seconds(3)); if let d = try? JSONEncoder().encode(entries) { try? d.write(to: fileURL) } }
    }

    func suggestions(for query: String, limit: Int = 6) -> [Entry] {
        let q = query.lowercased()
        guard q.count >= 1 else { return [] }
        return entries.filter { $0.url.absoluteString.lowercased().contains(q) || $0.title.lowercased().contains(q) }
            .sorted { ($0.visits, $0.last) > ($1.visits, $1.last) }
            .prefix(limit).map { $0 }
    }

    func clear() { entries = []; if let fileURL { try? FileManager.default.removeItem(at: fileURL) } }

    func remove(_ e: Entry) {
        entries.removeAll { $0.url == e.url }
        if let fileURL, let d = try? JSONEncoder().encode(entries) { try? d.write(to: fileURL) }
    }
}
