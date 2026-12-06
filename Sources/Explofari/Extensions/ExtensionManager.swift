import AppKit
import Observation
import WebKit

/// Runs browser extensions with WebKit's native Web Extensions engine (WKWebExtension, the
/// same engine Safari uses). It reads standard Chrome-style manifests (MV2/MV3), so many
/// Chrome extensions can be installed from an unpacked folder, a .zip, a .crx file or straight
/// The browser runs one extension: uBlock Origin Lite (gorhill's MV3 build, made for WebKit/Safari),
/// built in and updated from its GitHub releases. Third-party Chrome extensions aren't offered —
/// WebKit's engine lacks too many Chrome APIs for them to work reliably.
@Observable @MainActor
final class ExtensionManager: NSObject {
    static let shared = ExtensionManager()
    nonisolated static let uBOLID = "ublock-origin-lite"

    /// Chrome APIs WebKit's extension engine doesn't implement. Extensions built on these
    /// install but can't do their main job.
    static let unsupportedPermissions: [String: String] = [
        "tabCapture": "capturing tab audio/video", "offscreen": "offscreen documents", "debugger": "the debugger API",
        "sidePanel": "the side panel", "desktopCapture": "screen capture", "tts": "text-to-speech",
        "ttsEngine": "text-to-speech engines", "pageCapture": "saving pages", "proxy": "proxy settings",
        "webRequestBlocking": "blocking network requests (webRequest)", "printerProvider": "printers",
        "documentScan": "document scanning", "enterprise.platformKeys": "enterprise keys", "gcm": "Google Cloud Messaging",
    ]

    struct Installed: Identifiable {
        let id: String
        let name: String
        let version: String
        let context: WKWebExtensionContext
        var icon: NSImage?
        /// Things that won't work in WebKit (unsupported APIs, manifest errors).
        var issues: [String] = []
        var isBuiltIn: Bool { id == ExtensionManager.uBOLID }
    }

    let controller: WKWebExtensionController
    var installed: [Installed] = []
    var busy: String?
    var lastError: String?
    /// Toolbar anchor views per extension, used to position action popups.
    @ObservationIgnored var anchors: [String: NSView] = [:]

    private var root: URL {
        let d = BrowserStore.sessionURL.deletingLastPathComponent().appending(path: "Extensions")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    private override init() {
        let id = UUID(uuidString: "6A1E0B57-6B1C-4C55-9F42-4841A10E0001")!
        controller = WKWebExtensionController(configuration: .init(identifier: id))
        super.init()
        controller.delegate = self
    }

    // MARK: Loading

    func start() async {
        // Only the built-in uBlock Origin Lite is kept; remove anything else from earlier versions
        // (Chrome Web Store installs, the full uBlock Origin build).
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        for dir in dirs where dir.hasDirectoryPath && dir.lastPathComponent != Self.uBOLID {
            try? FileManager.default.removeItem(at: dir)
        }
        await syncUBlockLite()
    }

    private func load(id: String) async throws {
        let dir = root.appending(path: id)
        let ext = try await WKWebExtension(resourceBaseURL: manifestRoot(in: dir))
        let ctx = WKWebExtensionContext(for: ext)
        ctx.uniqueIdentifier = id
        ctx.isInspectable = true
        // Grant what the manifest asks for, as Chrome does at install time.
        for p in ext.requestedPermissions { ctx.setPermissionStatus(.grantedExplicitly, for: p) }
        for m in ext.allRequestedMatchPatterns { ctx.setPermissionStatus(.grantedExplicitly, for: m) }
        if id == Self.uBOLID { ctx.setPermissionStatus(.grantedExplicitly, for: .allURLs()) }
        if let existing = installed.first(where: { $0.id == id }) { try? controller.unload(existing.context) }
        try controller.load(ctx)
        // Let the extension know about tabs/windows that already exist.
        for store in AppState.shared.stores where store.extensionsEnabled {
            for tab in store.tabs where !tab.isHibernated { ctx.didOpenTab(tab) }
        }
        var item = Installed(id: id, name: ext.displayName ?? id, version: ext.displayVersion ?? ext.version ?? "",
                             context: ctx, icon: ext.icon(for: CGSize(width: 32, height: 32)))
        item.issues = issues(for: ext, dir: manifestRoot(in: dir))
        installed.removeAll { $0.id == id }
        installed.append(item)
        installed.sort { ($0.isBuiltIn ? 0 : 1, $0.name) < ($1.isBuiltIn ? 0 : 1, $1.name) }
        if !item.issues.isEmpty { log("\(item.name): " + item.issues.joined(separator: " | ")) }
    }

    /// Unsupported Chrome APIs the manifest asks for, plus WebKit's own load errors.
    private func issues(for ext: WKWebExtension, dir: URL) -> [String] {
        var out: [String] = []
        if let data = try? Data(contentsOf: dir.appending(path: "manifest.json")),
           let m = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let perms = ((m["permissions"] as? [Any]) ?? []) + ((m["optional_permissions"] as? [Any]) ?? [])
            let missing = perms.compactMap { $0 as? String }.compactMap { Self.unsupportedPermissions[$0] }
            if !missing.isEmpty { out.append("Not supported in WebKit: " + missing.joined(separator: ", ")) }
        }
        out += ext.errors.map(\.localizedDescription)
        return out
    }

    private func log(_ line: String) {
        let url = BrowserStore.supportDirectory.appending(path: "extensions.log")
        let text = "\(Date().formatted(.iso8601)) \(line)\n"
        if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
        else { try? text.write(to: url, atomically: true, encoding: .utf8) }
    }

    func unload(id: String) {
        guard let item = installed.first(where: { $0.id == id }) else { return }
        try? controller.unload(item.context)
        installed.removeAll { $0.id == id }
    }

    func remove(id: String) {
        unload(id: id)
        try? FileManager.default.removeItem(at: root.appending(path: id))
    }

    private func manifestRoot(in dir: URL) -> URL {
        if FileManager.default.fileExists(atPath: dir.appending(path: "manifest.json").path) { return dir }
        let subs = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        return subs.first { FileManager.default.fileExists(atPath: $0.appending(path: "manifest.json").path) } ?? dir
    }

    // MARK: uBlock Origin Lite

    /// Installs/removes the built-in uBlock Origin Lite to match the setting.
    func syncUBlockLite() async {
        if Settings.shared.uBlockLiteEnabled {
            if installed.contains(where: { $0.id == Self.uBOLID }) { return }
            if FileManager.default.fileExists(atPath: root.appending(path: Self.uBOLID).path) {
                try? await load(id: Self.uBOLID)
            } else {
                await updateUBlockLite()
            }
        } else {
            unload(id: Self.uBOLID)
        }
    }

    /// The "Update uBlock Origin Lite" button: downloads the latest uBOL release from GitHub
    /// (the Safari build, made for WebKit's extension engine).
    func updateUBlockLite() async {
        guard busy == nil else { return }
        busy = "Checking for uBlock Origin Lite updates…"
        lastError = nil
        defer { busy = nil }
        do {
            let api = URL(string: "https://api.github.com/repos/uBlockOrigin/uBOL-home/releases/latest")!
            var req = URLRequest(url: api); req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            let (data, _) = try await URLSession.shared.data(for: req)
            struct Release: Decodable { struct Asset: Decodable { let name: String; let browser_download_url: URL }; let tag_name: String; let assets: [Asset] }
            let rel = try JSONDecoder().decode(Release.self, from: data)
            let current = installed.first { $0.id == Self.uBOLID }?.version
            if let current, rel.tag_name.hasSuffix(current) || current == rel.tag_name {
                AppState.shared.focusedStore?.flash("uBlock Origin Lite is up to date (\(current))")
                return
            }
            guard let asset = rel.assets.first(where: { $0.name.hasSuffix(".safari.zip") })
                    ?? rel.assets.first(where: { $0.name.hasSuffix(".chromium.zip") }) else { throw err("No compatible build in release \(rel.tag_name)") }
            busy = "Downloading uBlock Origin Lite \(rel.tag_name)…"
            let (file, _) = try await URLSession.shared.download(from: asset.browser_download_url)
            try await installArchive(file, id: Self.uBOLID)
            AppState.shared.focusedStore?.flash("uBlock Origin Lite \(rel.tag_name) installed")
        } catch {
            lastError = "uBlock Origin Lite: \(error.localizedDescription)"
        }
    }

    private func installArchive(_ file: URL, id: String) async throws {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appending(path: "explofari-ext-\(UUID().uuidString)")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let out = tmp.appending(path: "unpacked")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-x", "-k", file.path, out.path]
        try p.run()
        await withCheckedContinuation { c in DispatchQueue.global().async { p.waitUntilExit(); c.resume() } }
        guard p.terminationStatus == 0 else { throw err("Couldn’t unpack the extension archive") }
        let source = manifestRoot(in: out)
        guard fm.fileExists(atPath: source.appending(path: "manifest.json").path) else { throw err("No manifest.json found") }
        let dest = root.appending(path: id)
        try? fm.removeItem(at: dest)
        try fm.moveItem(at: source, to: dest)
        try await load(id: id)
    }

    private func err(_ msg: String) -> NSError { NSError(domain: "Explofari", code: 1, userInfo: [NSLocalizedDescriptionKey: msg]) }

    // MARK: Toolbar actions

    func performAction(_ item: Installed, tab: BrowserTab?) {
        item.context.performAction(for: tab)
    }

    func setEnabled(_ enabled: Bool, id: String) async {
        UserDefaults.standard.set(!enabled, forKey: "ext.disabled.\(id)")
        if enabled { try? await load(id: id) } else { unload(id: id) }
    }
}

// MARK: - Controller delegate

extension ExtensionManager: WKWebExtensionControllerDelegate {
    func webExtensionController(_ controller: WKWebExtensionController, openWindowsFor context: WKWebExtensionContext) -> [any WKWebExtensionWindow] {
        AppState.shared.stores.filter(\.extensionsEnabled)
    }

    func webExtensionController(_ controller: WKWebExtensionController, focusedWindowFor context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? {
        AppState.shared.focusedStore.flatMap { $0.extensionsEnabled ? $0 : nil }
    }

    func webExtensionController(_ controller: WKWebExtensionController, openNewTabUsing configuration: WKWebExtension.TabConfiguration,
                                for context: WKWebExtensionContext, completionHandler: @escaping ((any WKWebExtensionTab)?, Error?) -> Void) {
        guard let store = (configuration.window as? BrowserStore) ?? AppState.shared.primaryStore else { return completionHandler(nil, nil) }
        let tab = store.newTab(url: configuration.url, select: configuration.shouldBeActive)
        if configuration.shouldBePinned { store.togglePin(tab) }
        completionHandler(tab, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, openOptionsPageFor context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if let url = context.optionsPageURL, let store = AppState.shared.primaryStore { store.newTab(url: url) }
        completionHandler(nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissions permissions: Set<WKWebExtension.Permission>,
                                in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.Permission>, Date?) -> Void) {
        let a = NSAlert()
        a.messageText = "“\(context.webExtension.displayName ?? "Extension")” requests more permissions"
        a.informativeText = permissions.map(\.rawValue).sorted().joined(separator: ", ")
        a.addButton(withTitle: "Allow"); a.addButton(withTitle: "Don’t Allow")
        completionHandler(a.runModal() == .alertFirstButtonReturn ? permissions : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionMatchPatterns matchPatterns: Set<WKWebExtension.MatchPattern>,
                                in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext,
                                completionHandler: @escaping (Set<WKWebExtension.MatchPattern>, Date?) -> Void) {
        let a = NSAlert()
        a.messageText = "Allow “\(context.webExtension.displayName ?? "Extension")” to access these sites?"
        a.informativeText = matchPatterns.map(\.string).sorted().joined(separator: "\n")
        a.addButton(withTitle: "Allow"); a.addButton(withTitle: "Don’t Allow")
        completionHandler(a.runModal() == .alertFirstButtonReturn ? matchPatterns : [], nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, promptForPermissionToAccess urls: Set<URL>,
                                in tab: (any WKWebExtensionTab)?, for context: WKWebExtensionContext,
                                completionHandler: @escaping (Set<URL>, Date?) -> Void) {
        completionHandler(urls, nil)
    }

    func webExtensionController(_ controller: WKWebExtensionController, presentActionPopup action: WKWebExtension.Action,
                                for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        guard let popover = action.popupPopover else { return completionHandler(nil) }
        let anchor = anchors[context.uniqueIdentifier] ?? AppState.shared.focusedStore?.window?.contentView
        guard let anchor else { return completionHandler(nil) }
        popover.behavior = .transient
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .maxY)
        completionHandler(nil)
    }
}
