import AppKit
import SwiftUI
import WebKit

/// The toolbar inside the page card (Dia-style): collapse · back · reload · forward ·
/// address as plain text · shield · extensions · Chat.
struct TopBar: View {
    @Bindable var store: BrowserStore
    /// Leave room for the traffic lights when the card reaches the window's top-left corner.
    var insetForTrafficLights = false
    private let settings = Settings.shared
    private var tab: BrowserTab? { store.selectedTab }

    var body: some View {
        HStack(spacing: 2) {
            if insetForTrafficLights { Spacer().frame(width: ChromeMetrics.trafficLightsWidth - 14) }
            IconButton(symbol: "sidebar.left", help: "Show/hide sidebar (⌘S)") {
                withAnimation(Motion.layout) {
                    if settings.tabLayout == .horizontal { settings.tabLayout = .vertical; store.showSidebar = true }
                    else { store.showSidebar.toggle() }
                }
            }
            IconButton(symbol: "chevron.left", help: "Back (⌘[)") { tab?.webView?.goBack() }
                .opacity(tab?.canGoBack == true ? 1 : 0.35)
            if tab?.isLoading == true {
                IconButton(symbol: "xmark", help: "Stop") { tab?.webView?.stopLoading() }
            } else {
                IconButton(symbol: "arrow.clockwise", help: "Reload (⌘R) · Force reload (⇧⌘R)") { tab?.webView?.reload() }
            }
            IconButton(symbol: "chevron.right", help: "Forward (⌘])") { tab?.webView?.goForward() }
                .opacity(tab?.canGoForward == true ? 1 : 0.35)
            AddressField(store: store)
                .padding(.leading, 6)
            ToolbarActions(store: store)
                .padding(.leading, 2)
            if U2load.isVideoPage(tab?.url) {
                U2loadButton(store: store)
                    .padding(.leading, 6)
                    .transition(.opacity.combined(with: .scale(scale: 0.9)))
            }
            ChatButton(store: store)
                .padding(.leading, 6)
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: ChromeMetrics.toolbarHeight)
    }
}

/// Address / search field with tab, search-suggestion and history results.
struct AddressField: View {
    @Bindable var store: BrowserStore
    @StateVar private var text = ""
    @StateVar private var selection = -1
    @StateVar private var remote: [String] = []
    @StateVar private var fetch: Task<Void, Never>?
    @StateVar private var editing = false
    @FocusState private var focused: Bool

    private var tab: BrowserTab? { store.selectedTab }

    enum Item: Identifiable {
        case go(URL), search(String), tab(BrowserTab), history(HistoryStore.Entry)
        var id: String {
            switch self {
            case .go(let u): "go:" + u.absoluteString
            case .search(let s): "s:" + s
            case .tab(let t): "t:" + t.id.uuidString
            case .history(let e): "h:" + e.url.absoluteString
            }
        }
    }

    private var items: [Item] {
        let q = text.trimmingCharacters(in: .whitespaces)
        guard focused, !q.isEmpty, q != tab?.url?.absoluteString else { return [] }
        var out: [Item] = []
        if let u = directURL(q) { out.append(.go(u)) } else { out.append(.search(q)) }
        out += remote.map(Item.search)
        let lq = q.lowercased()
        out += store.tabs.filter { $0.id != tab?.id && ($0.displayTitle.lowercased().contains(lq) || ($0.url?.absoluteString.lowercased().contains(lq) ?? false)) }
            .prefix(3).map(Item.tab)
        out += store.history.suggestions(for: q, limit: 4).map(Item.history)
        return out
    }

    /// "host / Page title" — host bright, title dim (shown when not editing).
    private var plainAddress: some View {
        Button(action: beginEditing) { plainAddressLabel }
            .buttonStyle(.plain)
            .accessibilityLabel("Address")
            .help("Edit address (⌘L)")
    }

    private var plainAddressLabel: some View {
        HStack(spacing: 0) {
            if tab?.isInternal == true {
                Text("Notes").foregroundStyle(.primary)
                Text(" / \(NotesStore.shared.notes.count) notes").foregroundStyle(.secondary)
            } else if let url = tab?.url {
                Text((url.host() ?? url.absoluteString).replacingOccurrences(of: "www.", with: ""))
                    .foregroundStyle(.primary)
                if let t = tab?.title, !t.isEmpty {
                    Text(" / " + t).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
        .contentShape(Rectangle())
    }

    /// The text field only exists while editing, so it never shows an I-beam cursor (or takes
    /// clicks) when you're just looking at the address — or on the new-tab page.
    private func beginEditing() {
        guard tab?.url != nil else { return }
        text = tab?.url?.absoluteString ?? ""
        editing = true
        DispatchQueue.main.async { focused = true }
    }

    var body: some View {
        HStack(spacing: 7) {
            if focused {
                Image(systemName: leadingSymbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
            }
          ZStack(alignment: .leading) {
            if !editing { plainAddress }
            if editing {
            TextField("Search or enter address", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 13, weight: focused ? .regular : .medium))
                .focused($focused)
                .onSubmit(go)
                .onKeyPress(.downArrow) { selection = min(selection + 1, items.count - 1); return .handled }
                .onKeyPress(.upArrow) { selection = max(selection - 1, -1); return .handled }
                .onKeyPress(.escape) { focused = false; sync(); return .handled }
                .onChange(of: text) { selection = -1; scheduleSuggestions() }
            }
          }
            if store.isAnonymous {
                Text("ANON").font(.system(size: 9, weight: .heavy)).padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(.purple.opacity(0.3)))
            } else if store.isPrivate {
                Image(systemName: "eyeglasses").font(.caption).foregroundStyle(.purple)
            }
            if !focused, tab?.url != nil, tab?.isInternal == false {
                HStack(spacing: 0) {
                    if !store.isPrivate { PasswordMenu(store: store) }
                    SiteMenu(store: store)
                }
            }
        }
        .padding(.leading, focused ? 10 : 4)
        .padding(.trailing, focused ? 10 : 0)
        .frame(height: 30)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(focused ? 0.08 : 0)))
        .overlay(alignment: .topLeading) {
            if !items.isEmpty {
                SuggestionList(items: items, selection: selection, run: run)
                    .offset(y: 38)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .zIndex(10)
        .animation(Motion.scaled(.easeOut(duration: 0.15)), value: items.count)
        .animation(Motion.scaled(.easeInOut(duration: 0.35)), value: tab?.isLoading)
        .onAppear { sync() }
        .onChange(of: tab?.url) { if !focused { sync() } }
        .onChange(of: store.selectedID) { sync(); focused = false; editing = false }
        .onChange(of: store.focusAddressBar) { beginEditing() } // on a new tab the home page's box takes focus instead
        .onChange(of: focused) {
            if focused { text = tab?.url?.absoluteString ?? "" } else { sync(); remote = []; editing = false }
            selection = -1
        }
    }

    private var leadingSymbol: String {
        guard let url = tab?.url, !focused else { return "magnifyingglass" }
        return url.scheme == "https" ? "lock.fill" : "globe"
    }

    private func sync() {
        guard let url = tab?.url else { text = ""; return }
        text = (url.host() ?? url.absoluteString).replacingOccurrences(of: "www.", with: "")
    }

    private func scheduleSuggestions() {
        fetch?.cancel()
        let q = text
        guard focused, Settings.shared.searchSuggestions, q.count >= 2, !q.contains("://") else { remote = []; return }
        fetch = Task {
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let r = await Suggestions.fetch(q)
            if !Task.isCancelled, text == q { remote = r }
        }
    }

    private func go() {
        let list = items
        if selection >= 0, selection < list.count { run(list[selection]); return }
        guard let url = resolveInput(text) else { return }
        open(url)
    }

    private func run(_ item: Item) {
        switch item {
        case .go(let u): open(u)
        case .search(let s): if let u = Settings.shared.searchURL(for: s) { open(u) }
        case .tab(let t): focused = false; store.select(t)
        case .history(let e): open(e.url)
        }
    }

    private func open(_ url: URL) {
        if let tab { tab.load(url) } else { store.newTab(url: url) }
        focused = false
        selection = -1
        remote = []
        if let wv = tab?.webView { wv.window?.makeFirstResponder(wv) }
    }
}

struct SuggestionList: View {
    let items: [AddressField.Item]
    let selection: Int
    let run: (AddressField.Item) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                Button { run(item) } label: {
                    row(item)
                        .padding(.horizontal, 9).padding(.vertical, 6)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(i == selection ? Brand.red.opacity(0.28) : .clear))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
        .padding(5)
        .frame(width: 520)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.2), radius: 18, y: 8)
    }

    @ViewBuilder private func row(_ item: AddressField.Item) -> some View {
        HStack(spacing: 9) {
            switch item {
            case .go(let u):
                Image(systemName: "arrow.up.right.circle.fill").foregroundStyle(Brand.red)
                Text(u.absoluteString).lineLimit(1)
            case .search(let s):
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                Text(s).lineLimit(1)
                Spacer(minLength: 4)
                Text(Settings.shared.searchEngine.name).font(.caption).foregroundStyle(.tertiary)
            case .tab(let t):
                Favicon(tab: t)
                Text(t.displayTitle).lineLimit(1)
                Spacer(minLength: 4)
                Text("Switch to Tab").font(.caption).foregroundStyle(.secondary)
            case .history(let e):
                Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 0) {
                    Text(e.title.isEmpty ? e.url.host() ?? "" : e.title).lineLimit(1)
                    Text(e.url.absoluteString).lineLimit(1).font(.caption2).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .font(.callout)
    }
}

/// Chat capsule (opens the assistant with the current tab attached).
struct ChatButton: View {
    @Bindable var store: BrowserStore
    var body: some View {
        Button {
            withAnimation(Motion.layout) {
                if store.showChat { store.showChat = false } else { store.chatAttachRequest += 1; store.showChat = true }
            }
        } label: {
            // Set in the wordmark's font. Dirtyline draws lowercase as its clean capitals
            // (its uppercase is blackletter), hence "ai".
            Text(BrandFont.isCustom ? "ai" : "AI")
                .font(BrandFont.wordmark(size: BrandFont.isCustom ? 17 : 13))
                .foregroundStyle(store.showChat ? AnyShapeStyle(Brand.red) : AnyShapeStyle(.primary))
                .padding(.horizontal, 12).frame(height: 28)
            .background(Capsule().fill(.primary.opacity(store.showChat ? 0.14 : 0.08)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("AI chat (⌘A) · with this page attached (⇧⌘A)")
        .accessibilityLabel("AI chat")
    }
}

/// Per-site menu inside the link bar (share, copy, blocking, site settings, connection).
struct SiteMenu: View {
    @Bindable var store: BrowserStore
    private let settings = Settings.shared
    private var tab: BrowserTab? { store.selectedTab }

    var body: some View {
        Menu {
            if let url = tab?.url {
                ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                Button("Copy Link") { copyURL(url) }
                Divider()
                if let host = url.host() {
                    Toggle("Block Ads & Trackers", isOn: Binding(
                        get: { !settings.isAllowlisted(host) },
                        set: { _ in settings.toggleAllowlist(host); tab?.webView.map { WebEngine.shared.applyBlocking(to: $0, host: host); $0.reload() } }))
                }
                Toggle("Anti-fingerprinting", isOn: Binding(get: { settings.antiFingerprinting }, set: { settings.antiFingerprinting = $0 }))
                Divider()
                Menu("Site Settings") {
                    Button("Actual Size") { tab?.webView?.pageZoom = 1 }
                    Button("Clear Cookies & Data for This Site") { clearSiteData(url) }
                    Button("Open in Default Browser") { NSWorkspace.shared.open(url) }
                }
                Divider()
                Text(url.scheme == "https" ? "Connection is secure" : "Connection is not secure")
            }
        } label: {
            Image(systemName: "slider.horizontal.3")
                .toolbarGlyph()
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Site settings")
    }

    private func clearSiteData(_ url: URL) {
        guard let host = url.host()?.replacingOccurrences(of: "www.", with: "") else { return }
        let ds = store.dataStore
        ds.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let match = records.filter { host.hasSuffix($0.displayName) || $0.displayName.hasSuffix(host) }
            ds.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: match) {
                MainActor.assumeIsolated { store.flash("Cleared data for \(host)"); store.selectedTab?.webView?.reload() }
            }
        }
    }
}

@MainActor func copyURL(_ url: URL?) {
    guard let url else { return }
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(url.absoluteString, forType: .string)
    AppState.shared.focusedStore?.flash("Link copied")
}

struct PasswordMenu: View {
    @Bindable var store: BrowserStore
    private var tab: BrowserTab? { store.selectedTab }

    var body: some View {
        Menu {
            let creds = tab?.host.map { PasswordManager.shared.credentials(for: $0, share: store.shareID) } ?? []
            if creds.isEmpty { Text("No saved passwords for this site") }
            ForEach(creds) { c in
                Button("Fill \(c.user.isEmpty ? "password" : c.user)") { if let wv = tab?.webView { PasswordManager.shared.fill(c, in: wv) } }
            }
            Divider()
            Button("Open Passwords App") { PasswordManager.openPasswordsApp() }
        } label: {
            Image(systemName: tab?.hasSavedPassword == true ? "key.fill" : "key")
                .toolbarGlyph(tab?.hasSavedPassword == true ? AnyShapeStyle(Brand.red) : AnyShapeStyle(.secondary))
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Passwords")
    }
}

/// Privacy shield and extension buttons.
struct ToolbarActions: View {
    @Bindable var store: BrowserStore
    @Environment(\.openWindow) private var openWindow
    private let settings = Settings.shared
    private let blocker = ContentBlocker.shared
    private let extensions = ExtensionManager.shared

    private var tab: BrowserTab? { store.selectedTab }
    private var blocking: Bool { settings.adBlockEnabled && !settings.isAllowlisted(tab?.host) }

    var body: some View {
        HStack(spacing: 0) {
            Menu {
                Toggle("Block ads", isOn: Binding(get: { settings.blockAds }, set: { settings.blockAds = $0 }))
                Toggle("Block trackers", isOn: Binding(get: { settings.blockTrackers }, set: { settings.blockTrackers = $0 }))
                Toggle("Block cookie banners", isOn: Binding(get: { settings.blockCookieBanners }, set: { settings.blockCookieBanners = $0 }))
                Toggle("uBlock Origin Lite", isOn: Binding(get: { settings.uBlockLiteEnabled }, set: { settings.uBlockLiteEnabled = $0 }))
                Divider()
                Text(blocker.status)
                Button("Update Filter Lists") { Task { await blocker.update() } }.disabled(blocker.isWorking)
                Button("Update uBlock Origin Lite") { Task { await extensions.updateUBlockLite() } }.disabled(extensions.busy != nil)
                Divider()
                Button("Privacy Settings…") { openWindow(id: "settings") }
            } label: {
                Image(systemName: blocking ? "checkmark.shield.fill" : "shield.slash")
                    .toolbarGlyph(blocking ? AnyShapeStyle(Brand.red) : AnyShapeStyle(.secondary))
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Privacy shield")
            if store.extensionsEnabled {
                let all = extensions.installed.filter { !$0.isBuiltIn || settings.uBlockLiteEnabled }
                ForEach(all.filter { settings.isPinned(extension: $0.id) }) { ext in
                    ExtensionButton(item: ext, tab: tab)
                }
            }
        }
    }
}

struct ExtensionButton: View {
    let item: ExtensionManager.Installed
    let tab: BrowserTab?

    /// Runs an extension-provided NSMenuItem's action.
    @MainActor static func fire(_ mi: NSMenuItem) {
        if let action = mi.action { NSApp.sendAction(action, to: mi.target, from: mi) }
    }

    var body: some View {
        let action = item.context.action(for: tab)
        Button { ExtensionManager.shared.performAction(item, tab: tab) } label: {
            ZStack(alignment: .bottomTrailing) {
                Group {
                    if let img = action?.icon(for: CGSize(width: 16, height: 16)) ?? item.icon {
                        Image(nsImage: img).resizable().scaledToFit()
                    } else {
                        Image(systemName: "puzzlepiece.extension")
                    }
                }
                .frame(width: 15, height: 15)
                if let badge = action?.badgeText, !badge.isEmpty {
                    Text(badge).font(.system(size: 7, weight: .bold)).foregroundStyle(.white)
                        .padding(.horizontal, 2).background(Capsule().fill(.red)).offset(x: 5, y: 4)
                }
            }
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(PopupAnchor(id: item.context.uniqueIdentifier))
        .help(action?.label ?? item.name)
        .contextMenu {
            // The extension's own menu items (from its contextMenus "action" entries)…
            let own = action?.menuItems ?? []
            ForEach(Array(own.enumerated()), id: \.offset) { _, mi in
                if mi.isSeparatorItem { Divider() }
                else if let sub = mi.submenu, !sub.items.isEmpty {
                    Menu(mi.title) {
                        ForEach(Array(sub.items.enumerated()), id: \.offset) { _, si in
                            if si.isSeparatorItem { Divider() } else { Button(si.title) { Self.fire(si) }.disabled(!si.isEnabled) }
                        }
                    }
                } else {
                    Button(mi.title) { Self.fire(mi) }.disabled(!mi.isEnabled)
                }
            }
            if !own.isEmpty { Divider() }
            // …then the browser's own.
            Button("Open \(item.name)") { ExtensionManager.shared.performAction(item, tab: tab) }
            if let url = item.context.optionsPageURL {
                Button("Options…") { AppState.shared.focusedStore?.newTab(url: url) }
            }
            if let host = tab?.host, item.isBuiltIn {
                Button(Settings.shared.isAllowlisted(host) ? "Block Ads on \(host)" : "Don’t Block Ads on \(host)") {
                    Settings.shared.toggleAllowlist(host)
                    if let wv = tab?.webView { WebEngine.shared.applyBlocking(to: wv, host: host); wv.reload() }
                }
            }
            Divider()
            Button("Unpin from Toolbar") { withAnimation(Motion.snappy) { Settings.shared.setPinned(false, extension: item.id) } }
            Button("Manage Extensions…") { AppState.shared.openSettingsRequest() }
        }
    }
}
