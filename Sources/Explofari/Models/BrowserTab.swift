import AppKit
import Observation
import WebKit

/// One tab. Owns its WKWebView while awake; the web view is released when the tab
/// hibernates (low memory usage) and recreated from `interactionState` on wake.
@Observable @MainActor
final class BrowserTab: NSObject, Identifiable {
    let id: UUID
    var url: URL?
    var title: String
    var favicon: NSImage? { didSet { faviconPalette = favicon.map(FaviconPalette.colors) ?? [] } }
    /// The favicon's main colours (pinned tiles draw their outline with these).
    var faviconPalette: [NSColor] = []
    /// The page's theme colour (or under-page background) used to tint the chrome.
    var pageColor: NSColor?
    /// Once the tab's first page has loaded its colour is kept for the life of the tab, so the
    /// chrome doesn't flicker as you navigate or as pages restyle themselves.
    var colorLocked = false
    var isPinned: Bool
    /// Home URL of a pinned tab (Arc-style: pinned tabs can be reset to their pinned page).
    var pinnedURL: URL?
    /// The "mother" tab this tab was opened from.
    var parentID: UUID?
    var groupID: UUID?
    var isLoading = false
    var progress: Double = 0
    var canGoBack = false
    var canGoForward = false
    var lastActive = Date()
    var hasSavedPassword = false
    /// A text field inside the page has focus (⌘A then selects all instead of opening chat).
    var isEditingText = false
    /// The page is scrolled to the very top (for pull to refresh).
    @ObservationIgnored var atTop = true
    /// Never put this tab to sleep (automatic or memory pressure).
    var neverSleep = false
    /// Apple Intelligence is naming this tab (the sidebar row glows meanwhile).
    var isRenaming = false
    /// A login the user just submitted, waiting for Save / Never.
    var pendingCredential: PendingCredential?
    var webView: WKWebView?

    @ObservationIgnored var savedInteractionState: Any?
    @ObservationIgnored weak var store: BrowserStore?
    @ObservationIgnored var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var colorTask: Task<Void, Never>?
    /// Set once this tab's first page title arrived (that's when its folder gets renamed).
    @ObservationIgnored var reportedFirstTitle = false

    var isHibernated: Bool { webView == nil }
    /// Built-in pages (explofari://notes) are drawn by the browser, not loaded in WebKit.
    var isInternal: Bool { url?.scheme == "explofari" }
    var host: String? { url?.host() }
    /// A name the user (or Apple Intelligence, on request) gave this tab; overrides the page title.
    var customTitle: String?
    var displayTitle: String { customTitle ?? (title.isEmpty ? (host ?? "New Tab") : title) }

    init(id: UUID = UUID(), url: URL?, title: String = "", isPinned: Bool = false, parentID: UUID? = nil, groupID: UUID? = nil) {
        self.id = id
        self.url = url
        self.title = title
        self.isPinned = isPinned
        self.parentID = parentID
        self.groupID = groupID
        super.init()
    }

    // MARK: Lifecycle

    /// Creates the web view if needed. `configuration` is supplied by WebKit for window.open().
    @discardableResult
    func wake(configuration: WKWebViewConfiguration? = nil) -> WKWebView {
        if let webView { return webView }
        guard let store else { fatalError("tab without store") }
        let wv = WebEngine.shared.makeWebView(for: self, store: store, configuration: configuration)
        webView = wv
        observe(wv)
        if configuration == nil {
            if isInternal {
                // Nothing to load: the browser draws this page itself.
            } else if let state = savedInteractionState {
                wv.interactionState = state
                savedInteractionState = nil
            } else if let url {
                wv.load(URLRequest(url: url))
            }
        }
        if store.extensionsEnabled { ExtensionManager.shared.controller.didOpenTab(self) }
        return wv
    }

    func hibernate(notify: Bool = true) {
        guard let wv = webView else { return }
        savedInteractionState = wv.interactionState
        tearDown(wv)
        webView = nil
        if notify, url != nil, !isInternal { store?.noteSleep(self) }
    }

    func close() {
        if let wv = webView {
            if store?.extensionsEnabled == true {
                ExtensionManager.shared.controller.didCloseTab(self, windowIsClosing: false)
            }
            tearDown(wv)
        }
        webView = nil
    }

    private func tearDown(_ wv: WKWebView) {
        observations.removeAll()
        wv.stopLoading()
        wv.navigationDelegate = nil
        wv.uiDelegate = nil
        wv.removeFromSuperview()
    }

    func load(_ url: URL) {
        // Typed / pasted addresses obey link rules before anything loads here.
        if url.host() != webView?.backForwardList.currentItem?.url.host(), LinkRouter.route(url, from: store) {
            if self.url == nil, webView?.backForwardList.currentItem == nil {
                DispatchQueue.main.async { self.store?.close(self) } // it was an empty new tab
            }
            return
        }
        self.url = url
        wake().load(URLRequest(url: url))
    }

    // MARK: KVO

    private func observe(_ wv: WKWebView) {
        observations = [
            wv.observe(\.title) { [weak self] wv, _ in MainActor.assumeIsolated { self?.syncTitle(wv) } },
            wv.observe(\.url) { [weak self] wv, _ in MainActor.assumeIsolated { self?.syncURL(wv) } },
            wv.observe(\.isLoading) { [weak self] wv, _ in MainActor.assumeIsolated { self?.isLoading = wv.isLoading } },
            wv.observe(\.estimatedProgress) { [weak self] wv, _ in MainActor.assumeIsolated { self?.progress = wv.estimatedProgress } },
            wv.observe(\.canGoBack) { [weak self] wv, _ in MainActor.assumeIsolated { self?.canGoBack = wv.canGoBack } },
            wv.observe(\.canGoForward) { [weak self] wv, _ in MainActor.assumeIsolated { self?.canGoForward = wv.canGoForward } },

        ]
    }

    private func syncTitle(_ wv: WKWebView) {
        guard let t = wv.title, !t.isEmpty, t != title else { return }
        title = t
        store?.tabDidChange(self, titleChanged: true)
        notifyExtensions(.title)
    }

    private func syncURL(_ wv: WKWebView) {
        guard let u = wv.url, u != url else { return }
        url = u
        hasSavedPassword = false
        isEditingText = false
        store?.tabDidChange(self, titleChanged: false)
        notifyExtensions(.URL)
    }

    /// Chrome colour = the page's theme-color, else the colour painted along the top of the page.
    /// (WebKit's underPageBackgroundColor was unreliable — often the default grey — so we probe.)
    func refreshColor(after delay: Double, lock: Bool = false) {
        guard !colorLocked else { return }
        colorTask?.cancel()
        colorTask = Task { [weak self] in
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self, let wv = self.webView else { return }
            if let theme = wv.themeColor?.usingColorSpace(.sRGB), theme.alphaComponent > 0.5 {
                self.setPageColor(theme, lock: lock); return
            }
            guard let r = try? await wv.evaluateJavaScript(Scripts.colorProbe, in: nil, contentWorld: WebEngine.shared.appWorld) as? [String: Any],
                  let c = r["c"] as? [Double], c.count == 3 else { return }
            self.setPageColor(NSColor(srgbRed: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, alpha: 1), lock: lock)
        }
    }

    /// Slow sites (splash screens, fonts, hero images) paint their real background late, so check
    /// several times over the first few seconds and lock only the last reading.
    private func settleColor() {
        guard !colorLocked else { return }
        colorTask?.cancel()
        colorTask = Task { [weak self] in
            for (delay, lock) in [(0.25, false), (1.2, false), (3.0, false), (6.0, true)] {
                try? await Task.sleep(for: .seconds(delay == 0.25 ? 0.25 : delay - 0.25))
                guard !Task.isCancelled, let self, !self.colorLocked else { return }
                await self.probeColorNow(lock: lock)
            }
        }
    }

    private func probeColorNow(lock: Bool) async {
        guard let wv = webView else { return }
        // What's actually painted at the top of the page wins; WebKit's theme-color is the fallback.
        guard let r = try? await wv.evaluateJavaScript(Scripts.colorProbe, in: nil, contentWorld: WebEngine.shared.appWorld) as? [String: Any],
              let c = r["c"] as? [Double], c.count == 3 else {
            if let theme = wv.themeColor?.usingColorSpace(.sRGB), theme.alphaComponent > 0.5 { setPageColor(theme, lock: lock) }
            return
        }
        setPageColor(NSColor(srgbRed: c[0] / 255, green: c[1] / 255, blue: c[2] / 255, alpha: 1), lock: lock)
    }

    private func setPageColor(_ c: NSColor, lock: Bool) {
        if lock { colorLocked = true }
        if let old = pageColor, abs(old.redComponent - c.redComponent) + abs(old.greenComponent - c.greenComponent) + abs(old.blueComponent - c.blueComponent) < 0.01 { return }
        pageColor = c
        store?.scheduleSave()
    }

    private func notifyExtensions(_ props: WKWebExtension.TabChangedProperties) {
        guard store?.extensionsEnabled == true, webView != nil else { return }
        ExtensionManager.shared.controller.didChangeTabProperties(props, for: self)
    }
}

// MARK: - Navigation & UI delegate

extension BrowserTab: WKNavigationDelegate, WKUIDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, preferences: WKWebpagePreferences) async -> (WKNavigationActionPolicy, WKWebpagePreferences) {
        // Cmd-click / middle-click on a link → open as a nested child of this tab.
        // Only a ⌘/middle-click on a link inside the page already shown in this tab opens a child.
        // (A tab that WebKit just created for "open in new tab" receives the same flags on its own
        // first load; treating that as another click spawned an extra empty tab in between.)
        if action.navigationType == .linkActivated,
           action.modifierFlags.contains(.command) || action.buttonNumber == 2,
           action.sourceFrame.webView === webView, webView.url != nil, webView.backForwardList.currentItem != nil,
           let url = action.request.url {
            // Follows the "open links in new tab" setting; holding ⇧ does the opposite.
            let stay = Settings.shared.openLinksInBackground != action.modifierFlags.contains(.shift)
            store?.openChild(of: self, url: url, select: !stay)
            return (.cancel, preferences)
        }
        if action.navigationType == .backForward { Haptics.play(.swipeNavigation) }
        // Link rules: this address belongs to another profile or to a private window.
        if action.targetFrame?.isMainFrame == true, let target = action.request.url,
           action.navigationType != .reload, action.navigationType != .backForward,
           // Compare with the page actually on screen: webView.url already shows the *new* address
           // once a load starts, which made typed/pasted addresses skip their rule.
           target.host() != webView.backForwardList.currentItem?.url.host(), LinkRouter.route(target, from: store) {
            if webView.backForwardList.currentItem == nil { DispatchQueue.main.async { self.store?.close(self) } } // nothing else in this tab
            return (.cancel, preferences)
        }
        if action.targetFrame?.isMainFrame == true, let host = action.request.url?.host() {
            WebEngine.shared.applyBlocking(to: webView, host: host)
        }
        if let scheme = action.request.url?.scheme?.lowercased(),
           !["http", "https", "about", "file", "data", "blob", "webkit-extension", "safari-web-extension"].contains(scheme),
           let url = action.request.url {
            NSWorkspace.shared.open(url)
            return (.cancel, preferences)
        }
        if action.shouldPerformDownload { return (.download, preferences) }
        return (.allow, preferences)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame, !response.canShowMIMEType { return .download }
        if let http = response.response as? HTTPURLResponse,
           let disp = http.value(forHTTPHeaderField: "Content-Disposition"), disp.lowercased().hasPrefix("attachment") {
            return .download
        }
        return .allow
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = DownloadManager.shared
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = DownloadManager.shared
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        refreshColor(after: 0.25)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        settleColor()
        Task { await refreshFavicon(webView) }
        if let host, store?.isPrivate == false {
            hasSavedPassword = !PasswordManager.shared.credentials(for: host, share: store?.shareID).isEmpty
            if store?.isPrivate == false { store?.history.record(url: url, title: title) }
        }
        notifyExtensions(.loading)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {}

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let ns = error as NSError
        guard ns.code != NSURLErrorCancelled, ns.code != 102 /* frame load interrupted */ else { return }
        let html = WebEngine.errorPage(title: "Can’t open this page", message: ns.localizedDescription, url: ns.userInfo[NSURLErrorFailingURLStringErrorKey] as? String ?? "")
        webView.loadHTMLString(html, baseURL: nil)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { webView.reload() }

    /// target=_blank / window.open → a new child tab nested under this one.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        guard let store else { return nil }
        // WebKit requires the returned view to use exactly `configuration`, so create it before
        // selecting the tab (selecting would otherwise build a view with our own config → crash).
        let child = store.openChild(of: self, url: action.request.url, select: false, deferLoad: true)
        let wv = child.wake(configuration: configuration)
        // A plain click on a target=_blank link, or a sized popup (sign-in windows), always comes
        // to the front. "Open Link in New Tab" from the right-click menu and ⌘-clicks follow the
        // user's setting.
        let plainClick = action.navigationType == .linkActivated && action.modifierFlags.intersection([.command, .shift, .option]).isEmpty
        let popup = windowFeatures.width != nil || windowFeatures.height != nil
        if plainClick || popup || !Settings.shared.openLinksInBackground { store.select(child) }
        return wv
    }

    func webViewDidClose(_ webView: WKWebView) { store?.close(self) }

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        let a = NSAlert(); a.messageText = frame.securityOrigin.host; a.informativeText = message
        a.runModal()
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        let a = NSAlert(); a.messageText = frame.securityOrigin.host; a.informativeText = message
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    func webView(_ webView: WKWebView, runJavaScriptTextInputPanelWithPrompt prompt: String, defaultText: String?, initiatedByFrame frame: WKFrameInfo) async -> String? {
        let a = NSAlert(); a.messageText = frame.securityOrigin.host; a.informativeText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24)); field.stringValue = defaultText ?? ""
        a.accessoryView = field; a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters, initiatedByFrame frame: WKFrameInfo) async -> [URL]? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        return panel.runModal() == .OK ? panel.urls : nil
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision {
        .prompt
    }

    // MARK: Favicon

    private func refreshFavicon(_ wv: WKWebView) async {
        let js = """
        (() => { const l = [...document.querySelectorAll('link[rel~="icon"], link[rel="apple-touch-icon"]')];
          const best = l.sort((a,b) => (parseInt((b.sizes&&b.sizes.value)||'0')) - (parseInt((a.sizes&&a.sizes.value)||'0')))[0];
          return best ? best.href : (location.origin + '/favicon.ico'); })()
        """
        guard let href = try? await wv.evaluateJavaScript(js) as? String, let iconURL = URL(string: href),
              ["http", "https"].contains(iconURL.scheme ?? "") else { return }
        if let img = await FaviconCache.shared.icon(for: iconURL, privateMode: store?.isPrivate ?? false) {
            favicon = img
            store?.scheduleSave()
        }
    }
}

// MARK: - Web Extension tab bridge (lets Chrome/Safari-style extensions see our tabs)

extension BrowserTab: WKWebExtensionTab {
    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { store }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { store?.tabs.firstIndex(of: self) ?? 0 }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { webView }
    func title(for context: WKWebExtensionContext) -> String? { title }
    func url(for context: WKWebExtensionContext) -> URL? { url }
    func isPinned(for context: WKWebExtensionContext) -> Bool { isPinned }
    func isSelected(for context: WKWebExtensionContext) -> Bool { store?.selectedID == id }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !isLoading }
    func parentTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { parentID.flatMap { store?.tab($0) } }
    func activate(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        store?.select(self); completionHandler(nil)
    }
    func close(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        store?.close(self); completionHandler(nil)
    }
    func loadURL(_ url: URL, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        load(url); completionHandler(nil)
    }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        if fromOrigin { webView?.reloadFromOrigin() } else { webView?.reload() }
        completionHandler(nil)
    }
    func goBack(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        webView?.goBack(); completionHandler(nil)
    }
    func goForward(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        webView?.goForward(); completionHandler(nil)
    }
    func shouldGrantPermissionsOnUserGesture(for context: WKWebExtensionContext) -> Bool { true }
}
