import AppKit
import SwiftUI
import WebKit

enum WindowMode { case normal, `private`, anonymous }

struct BrowserWindow: View {
    let mode: WindowMode
    @StateVar private var model: WindowModel?

    var body: some View {
        Group {
            if let model {
                // One shell for the window; switching profile only animates the tab list and the
                // page area inside it (see ProfileTransition).
                BrowserShell(store: model.current)
                    .environment(model)
            } else {
                Color.clear
            }
        }
        .frame(minWidth: 760, minHeight: 480)
        .onAppear {
            if model == nil { model = Self.makeModel(mode) }
            if mode == .normal { flushPending() }
        }
        // Links opened from other apps go to an existing normal window as tabs; SwiftUI only
        // creates a window for them when none is open.
        .handlesExternalEvents(preferring: mode == .normal ? ["*"] : [], allowing: mode == .normal ? ["*"] : [])
        .onOpenURL { url in
            guard mode == .normal else { return }
            AppState.shared.pendingURLs.append(url)
            flushPending()
        }
    }

    /// Normal windows get a set of tabs per profile, opening on the last-used profile.
    private static func makeModel(_ mode: WindowMode) -> WindowModel {
        switch mode {
        case .private: return WindowModel(stores: [BrowserStore(isPrivate: true)])
        case .anonymous: return WindowModel(stores: [BrowserStore(isPrivate: true, anonymous: true)])
        case .normal:
            let profiles = ProfileManager.shared.profiles
            let stores = profiles.map { BrowserStore(profile: $0) }
            let i = profiles.firstIndex { $0.id == Settings.shared.lastProfileID } ?? 0
            return WindowModel(stores: stores, index: i)
        }
    }

    private func flushPending() {
        guard let model else { return }
        let urls = AppState.shared.pendingURLs
        AppState.shared.pendingURLs = []
        for url in urls {
            // Link rules may send it to another profile or a private window.
            if LinkRouter.route(url, from: model.current) { continue }
            let store = model.current
            // Reuse an empty selected tab instead of leaving a blank one behind.
            if let t = store.selectedTab, t.url == nil { t.load(url) } else { store.newTab(url: url) }
        }
        if !urls.isEmpty { model.window?.makeKeyAndOrderFront(nil) }
    }
}

/// Window layout: top bar on top, then sidebar | page card | assistant.
struct BrowserShell: View {
    @Bindable var store: BrowserStore
    @Environment(WindowModel.self) private var model: WindowModel?
    private var chat: ChatModel { store.chat(for: store.selectedTab) }
    @Bindable private var settings = Settings.shared
    @StateVar private var peekSidebar = false
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var systemScheme

    private var tab: BrowserTab? { store.selectedTab }
    private var vertical: Bool { settings.tabLayout == .vertical }

    /// The selected tab's locked site colour (nil = neutral chrome).
    private var tabColor: NSColor? {
        guard !store.isPrivate, settings.matchPageColor, let tab, tab.url != nil else { return nil }
        return tab.pageColor
    }
    private var matching: Bool { settings.strongColorMatch && tabColor != nil }
    /// Chrome text follows the matched page colour's lightness, otherwise the app's light/dark
    /// mode (Settings → Appearance). Private windows stay dark.
    private var chromeScheme: ColorScheme {
        if store.isPrivate { return .dark }
        if matching, let c = tabColor { return c.isDark ? .dark : .light }
        return systemScheme
    }
    /// Sidebar colour: the website's own colour ("Match"), or a subtle tint of it over the mode.
    private var chromeColor: Color {
        if store.isPrivate { return Color(nsColor: NSColor(srgbRed: 0.10, green: 0.09, blue: 0.16, alpha: 1)) }
        if matching, let c = tabColor { return Theme.matched(c) }
        return Theme.chrome(tabColor, systemScheme)
    }

    var body: some View {
        ZStack {
            background
            // Dia layout: the sidebar runs the full height (traffic lights live in it) and the
            // toolbar sits inside the page card.
            HStack(spacing: 0) {
                if vertical && store.showSidebar {
                    Sidebar(store: store)
                        .frame(width: settings.sidebarWidth)
                        .environment(\.colorScheme, chromeScheme)
                        .transition(.move(edge: .leading).combined(with: .opacity))
                    ResizeHandle(width: $settings.sidebarWidth)
                        .padding(.leading, -4)
                }
                VStack(spacing: 0) {
                    if !vertical {
                        TabStrip(store: store, ns: tabNamespace)
                            .padding(.leading, ChromeMetrics.trafficLightsWidth + 16)
                            .padding(.trailing, 8)
                        .frame(height: ChromeMetrics.titleBarHeight)
                        .environment(\.colorScheme, chromeScheme)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    // Switching profile: the page glides a little left/right and cross-fades.
                    ZStack {
                        pageCard
                            .id(store.id)
                            .transition(ProfileTransition.page(direction: model?.direction ?? 1))
                    }
                }
                chatPanel
            }
            overlays
        }
        .ignoresSafeArea()
        .tint(store.isPrivate ? .purple : Brand.red)
        .background(WindowAccessor { w in configure(w) })
        .focusedSceneValue(\.store, store)
        .modifier(ShellAnimations(store: store, layout: settings.tabLayout, tabColor: tabColor, scheme: systemScheme))
        .modifier(ShellEvents(store: store, chat: chat))
        .sheet(isPresented: $store.showHistory) { HistoryView(store: store) }
        .sheet(isPresented: $store.showShortcuts) { ShortcutsView() }
    }

    @Namespace private var tabNamespace

    // MARK: Pieces

    private var background: some View {
        ZStack {
            Rectangle().fill(chromeColor)
            if store.isPrivate {
                RadialGradient(colors: [Brand.plum.opacity(0.45), .clear], center: .topLeading, startRadius: 10, endRadius: 700)
            }
        }
        .ignoresSafeArea()
    }

    private var pageCard: some View {
      VStack(spacing: 0) {
        TopBar(store: store, insetForTrafficLights: vertical && !store.showSidebar)
            .zIndex(5)
        if let tab, tab.url != nil, !tab.isInternal {
            // Hairline under the toolbar; while loading it becomes a glowing progress line.
            ZStack(alignment: .leading) {
                Rectangle().fill(.primary.opacity(0.07))
                if tab.isLoading {
                    GeometryReader { g in
                        LightingEffect(speed: 1.6)
                            .frame(width: max(30, g.size.width * tab.progress))
                            .shadow(color: Brand.crimson.opacity(0.8), radius: 3)
                            .animation(Motion.scaled(.easeOut(duration: 0.3)), value: tab.progress)
                    }
                    .transition(.opacity)
                }
            }
            .frame(height: tab.isLoading ? 2.5 : 1)
            .animation(Motion.scaled(.easeInOut(duration: 0.25)), value: tab.isLoading)
        }
        ZStack(alignment: .top) {
            Group {
                if let tab, tab.isInternal {
                    NotesView()
                } else if let tab, tab.url == nil, tab.webView?.url == nil {
                    HomePage(store: store).id(tab.id) // replays the opening animation per new tab
                } else if let tab, tab.isHibernated {
                    SleepingTabView(tab: tab)
                } else {
                    WebContainer(webView: tab?.webView)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            if store.pullProgress > 0 {
                // Pull-to-refresh indicator: fills as you pull, releases at 100 %.
                ZStack {
                    Circle().fill(.clear).frame(width: 34, height: 34).glassEffect(.regular, in: Circle())
                    Circle().trim(from: 0, to: store.pullProgress).stroke(Brand.red, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90)).frame(width: 24, height: 24)
                    Image(systemName: "arrow.clockwise").font(.system(size: 11, weight: .bold))
                        .rotationEffect(.degrees(store.pullProgress * 300))
                        .foregroundStyle(store.pullProgress >= 1 ? Brand.red : .secondary)
                }
                .padding(.top, 10 + 30 * store.pullProgress)
                .opacity(min(1, store.pullProgress * 2))
                .allowsHitTesting(false)
            }
            if let tab, let cred = tab.pendingCredential {
                SavePasswordBanner(tab: tab, credential: cred).padding(.top, 12)
            }
            if store.showFind, let wv = tab?.webView {
                HStack { Spacer(); FindBar(store: store, webView: wv) }
                    .padding(10)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
      }
        .background(Theme.card(chromeScheme))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.07)))
        .shadow(color: .black.opacity(0.14), radius: 8, y: 1)
        .padding(.top, vertical ? ChromeMetrics.cardTop : 0)
        .padding([.bottom, .trailing], 8)
        .padding(.leading, vertical && store.showSidebar ? 0 : 8)
        .animation(Motion.snappy, value: store.showFind)
        .overlay(alignment: .leading) {
            // Arc-style: with the sidebar hidden, hovering the left edge peeks it in.
            if vertical && !store.showSidebar {
                Color.clear.frame(width: 10).contentShape(Rectangle())
                    .onHover { if $0 { withAnimation(Motion.snappy) { peekSidebar = true } } }
            }
        }
    }

    @ViewBuilder private var chatPanel: some View {
        if store.showChat {
            ChatPanel(store: store, chat: chat)
                .frame(width: 350)
                .padding(.top, vertical ? ChromeMetrics.cardTop : 0)
                .padding([.bottom, .trailing], 8)
                .transition(.move(edge: .trailing).combined(with: .opacity))
        }
    }

    @ViewBuilder private var overlays: some View {
        if peekSidebar && vertical && !store.showSidebar {
            HStack {
                Sidebar(store: store)
                    .frame(width: settings.sidebarWidth)
                    .padding(.top, 8)
                    .background(chromeColor.opacity(0.85))
                    .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .padding([.top, .leading, .bottom], 6)
                    .environment(\.colorScheme, chromeScheme)
                    .onHover { if !$0 { withAnimation(Motion.snappy) { peekSidebar = false } } }
                Spacer()
            }
            .transition(.move(edge: .leading).combined(with: .opacity))
        }
        if store.showU2load {
            // Grows out of the U2 button's corner (top right) instead of sliding the whole overlay.
            U2loadOverlay(store: store).transition(.asymmetric(
                insertion: .scale(scale: 0.88, anchor: .topTrailing).combined(with: .opacity),
                removal: .scale(scale: 0.94, anchor: .topTrailing).combined(with: .opacity)))
        }
        if store.showNotePicker {
            NotePicker(store: store).transition(.opacity.combined(with: .scale(scale: 0.97)))
        }
        if let notice = store.sleepNotice {
            VStack {
                Spacer()
                HStack {
                    Label(notice, systemImage: "moon.zzz.fill")
                        .font(.system(size: 12, weight: .medium)).lineLimit(1)
                        .padding(.horizontal, 12).padding(.vertical, 8)
                        .glassEffect(.regular, in: Capsule())
                        .frame(maxWidth: 360, alignment: .leading)
                    Spacer()
                }
                .padding(.leading, 12).padding(.bottom, 48)
            }
            .allowsHitTesting(false)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        if let toast = store.toast {
            VStack { Spacer(); Toast(text: toast).padding(.bottom, 26) }
        }
    }

    private func configure(_ w: NSWindow) {
        guard WindowModel.model(containing: store)?.window !== w else { return }
        store.window = w
        w.titlebarAppearsTransparent = true
        w.titleVisibility = .hidden
        w.isOpaque = false
        w.backgroundColor = .clear
        w.tabbingMode = .disallowed
        w.isRestorable = false
        // A transparent unified toolbar makes the title bar 52 pt tall, which lowers the traffic
        // lights onto the same centre line as our toolbar (Dia does the same).
        if w.toolbar == nil {
            let tb = NSToolbar(identifier: "explofari.main")
            tb.showsBaselineSeparator = false
            tb.allowsUserCustomization = false
            tb.displayMode = .iconOnly
            w.toolbar = tb
            w.toolbarStyle = .unified
            w.titlebarSeparatorStyle = .none
        }
        w.title = store.isAnonymous ? "Anonymous" : store.isPrivate ? "Private" : Brand.appName
        // Every profile in this window lives in the same NSWindow.
        if let model = WindowModel.model(containing: store), model.window !== w {
            model.window = w
            for s in model.stores { s.window = w }
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak model] _ in
                MainActor.assumeIsolated {
                    guard let model else { return }
                    for s in model.stores { AppState.shared.unregister(s, recordClosed: s === model.current) }
                }
            }
        }
    }
}

// MARK: - Home page

/// The new-tab page (Dia-style): calm background, the wordmark, and one composer card. As you
/// type, results open *inside* the card: the best match first (auto-completed inline), then your
/// search, then search suggestions and sites you've visited.
struct HomePage: View {
    @Bindable var store: BrowserStore
    @StateVar private var text = ""
    @StateVar private var appeared = false
    @StateVar private var glow = 0.0
    @StateVar private var remote: [String] = []
    @StateVar private var fetch: Task<Void, Never>?
    @StateVar private var selection = 0
    @StateVar private var suppressCompletion = false
    @StateVar private var lastLength = 0
    @StateVar private var pointerAtLastKey = CGPoint.zero
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    enum Row: Identifiable {
        case tab(BrowserTab), site(URL, String), search(String, isQuery: Bool)
        var id: String {
            switch self {
            case .tab(let t): "t" + t.id.uuidString
            case .site(let u, _): "u" + u.absoluteString
            case .search(let s, let q): (q ? "q" : "s") + s
            }
        }
    }

    private var query: String { text.trimmingCharacters(in: .whitespaces) }
    private static func bareHost(_ u: URL) -> String { (u.host() ?? "").replacingOccurrences(of: "www.", with: "") }

    /// Best navigational match for what's typed: an open tab, then a visited site.
    private var topMatch: Row? {
        let q = query.lowercased()
        guard !q.isEmpty, !q.contains(" ") else { return nil }
        if let t = store.tabs.first(where: { t in t.url.map { Self.bareHost($0).hasPrefix(q) } ?? false }) { return .tab(t) }
        let visited = store.history.entries
            .filter { Self.bareHost($0.url).hasPrefix(q) }
            .sorted { $0.visits > $1.visits }
        if let e = visited.first {
            let root = URL(string: "https://" + (e.url.host() ?? "")) ?? e.url
            return .site(root, e.title.isEmpty ? Self.bareHost(e.url) : e.title)
        }
        return nil
    }

    /// The grey inline completion after the caret ("pi" → "nterest.com").
    private var completion: String {
        guard !suppressCompletion, !query.contains("/"), !query.contains(":"), let m = topMatch else { return "" }
        let host: String
        switch m {
        case .tab(let t): host = t.url.map(Self.bareHost) ?? ""
        case .site(let u, _): host = Self.bareHost(u)
        default: return ""
        }
        guard host.lowercased().hasPrefix(query.lowercased()), host.count > query.count else { return "" }
        return String(host.dropFirst(query.count))
    }

    private var rows: [Row] {
        guard !query.isEmpty else { return [] }
        var out: [Row] = []
        // A pasted/typed link opens as-is. Only a bare domain may be replaced by a history match.
        let direct = directURL(query)
        let isFullLink = query.contains("://") || query.contains("/")
        if let direct, isFullLink || topMatch == nil {
            out.append(.site(direct, direct.absoluteString))
        } else if let m = topMatch {
            out.append(m)
        }
        out.append(.search(query, isQuery: true))
        out += remote.prefix(3).map { .search($0, isQuery: false) }
        var seen = Set(out.compactMap { r -> String? in if case .site(let u, _) = r { return Self.bareHost(u) }; if case .tab(let t) = r { return t.url.map(Self.bareHost) }; return nil })
        for e in store.history.suggestions(for: query, limit: 8) where seen.insert(Self.bareHost(e.url)).inserted {
            out.append(.site(e.url, e.title.isEmpty ? Self.bareHost(e.url) : e.title))
        }
        return Array(out.prefix(8))
    }

    var body: some View {
        ZStack {
            RadialGradient(colors: [.primary.opacity(scheme == .dark ? 0.035 : 0.025), .clear],
                           center: .center, startRadius: 40, endRadius: 620)
            VStack(spacing: 26) {
                Spacer().frame(maxHeight: 190)
                Wordmark(size: BrandFont.isCustom ? 58 : 46, glow: glow)
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 10)
                composer
                Spacer()
            }
            .padding(.horizontal, 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear(perform: intro)
        .onChange(of: store.focusAddressBar) { focused = true }
    }

    // MARK: Composer card

    private var composer: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)
        return VStack(spacing: 0) {
            inputRow
            if !rows.isEmpty {
                VStack(spacing: 2) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { i, row in
                        rowView(row, selected: i == selection)
                            .onTapGesture { run(row) }
                            .onHover { inside in
                                // Only a real mouse move selects a row — not rows sliding in under a resting pointer.
                                if inside, NSEvent.mouseLocation != pointerAtLastKey { selection = i }
                            }
                    }
                }
                .padding(.horizontal, 10)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            bottomBar
        }
        .frame(maxWidth: 640)
        .background(shape.fill(scheme == .dark ? Color(white: 0.16) : .white))
        .overlay(shape.strokeBorder(.primary.opacity(scheme == .dark ? 0.12 : 0.08)))
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.08), radius: 18, y: 6)
        // Dia-style arrival glow: a soft brand-coloured halo that fades as the card settles.
        .background(
            shape.stroke(AngularGradient(colors: [Brand.red, Brand.crimson, Brand.plum, Brand.periwinkle, Brand.red], center: .center),
                         lineWidth: 6)
                .blur(radius: 14)
                .opacity(glow)
        )
        .scaleEffect(appeared ? 1 : 0.965)
        .opacity(appeared ? 1 : 0)
        .animation(Motion.scaled(.spring(response: 0.32, dampingFraction: 0.86)), value: rows.map(\.id))
    }

    private var inputRow: some View {
        HStack(spacing: 12) {
            leadingIcon.frame(width: 22, height: 22)
            ZStack(alignment: .leading) {
                // Inline completion: invisible typed text + highlighted remainder, behind the field.
                if !completion.isEmpty {
                    HStack(spacing: 0) {
                        Text(text).opacity(0)
                        Text(completion)
                            .foregroundStyle(.primary)
                            .background(RoundedRectangle(cornerRadius: 3).fill(Color.accentColor.opacity(0.25)))
                    }
                    .font(.system(size: 18))
                    .lineLimit(1)
                    .allowsHitTesting(false)
                }
                TextField("Search, enter an address, or ask anything…", text: $text)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .focused($focused)
                    .onSubmit(go)
                    .onChange(of: text) { textChanged() }
                    .onKeyPress(.downArrow) { selection = min(selection + 1, rows.count - 1); return .handled }
                    .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
                    .onKeyPress(.tab) { acceptCompletion() }
                    .onKeyPress(.rightArrow) { acceptCompletion() }
                    .onKeyPress(.escape) { text = ""; return .handled }
            }
        }
        .padding(.horizontal, 22)
        .frame(height: 64)
    }

    @ViewBuilder private var leadingIcon: some View {
        switch topMatch {
        case .tab(let t)?: Favicon(tab: t, size: 20)
        default:
            Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 8) {
            Menu {
                let open = store.tabs.filter { $0.url != nil }
                if open.isEmpty { Text("No open tabs") }
                ForEach(open.prefix(15)) { t in
                    Button(t.displayTitle) { store.chatAttachTabRequest = t.id; store.showChat = true }
                }
            } label: {
                Label("Add tabs", systemImage: "plus").font(.system(size: 13, weight: .medium))
                    .padding(.horizontal, 12).frame(height: 32)
                    .overlay(Capsule().strokeBorder(.primary.opacity(0.14)))
                    .contentShape(Capsule())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            Spacer()
            Button { ask() } label: {
                Image(systemName: "sparkles").font(.system(size: 14, weight: .semibold)).frame(width: 32, height: 32)
            }
            .buttonStyle(.plain).foregroundStyle(.secondary)
            .help("Ask Chat (Apple Intelligence)")
            .disabled(query.isEmpty)
            Button(action: go) {
                HStack(spacing: 6) {
                    Text("Go").font(.system(size: 14, weight: .semibold))
                    Image(systemName: "return").font(.system(size: 12, weight: .semibold))
                }
                .padding(.horizontal, 16).frame(height: 32)
                .background(Capsule().fill(query.isEmpty ? Color.primary.opacity(0.1) : Color.primary))
                .foregroundStyle(query.isEmpty ? Color.secondary : Color(nsColor: .windowBackgroundColor))
            }
            .buttonStyle(.plain)
            .disabled(query.isEmpty)
        }
        .padding(.horizontal, 14)
        .padding(.top, rows.isEmpty ? 0 : 8)
        .padding(.bottom, 14)
    }

    @ViewBuilder private func rowView(_ row: Row, selected: Bool) -> some View {
        HStack(spacing: 12) {
            Group {
                switch row {
                case .tab(let t): Favicon(tab: t, size: 18)
                case .site(let u, _):
                    if let t = store.tabs.first(where: { $0.url.map(Self.bareHost) == Self.bareHost(u) }), t.favicon != nil {
                        Favicon(tab: t, size: 18)
                    } else {
                        Image(systemName: "globe").font(.system(size: 15)).foregroundStyle(.secondary)
                    }
                case .search: Image(systemName: "magnifyingglass").font(.system(size: 14, weight: .medium)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 22)
            Group {
                switch row {
                case .tab(let t): Text(t.displayTitle)
                case .site(let u, let title):
                    Text(title) + Text("  —  " + Self.bareHost(u)).foregroundStyle(.secondary)
                case .search(let s, _): Text(s)
                }
            }
            .font(.system(size: 14.5))
            .lineLimit(1)
            Spacer(minLength: 8)
            if selected {
                Group {
                    switch row {
                    case .tab: Text("Switch to Tab  →")
                    case .search(_, true): Text(Settings.shared.searchEngine.name + "  ↵")
                    default: Text("↵")
                    }
                }
                .font(.system(size: 12.5)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 40)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(selected ? Color.primary.opacity(0.09) : .clear))
        .contentShape(Rectangle())
    }

    // MARK: Behaviour

    private func textChanged() {
        // Typing more letters re-enables completion; deleting turns it off (like Dia/Safari).
        suppressCompletion = text.count < lastLength
        lastLength = text.count
        selection = 0
        pointerAtLastKey = NSEvent.mouseLocation
        fetch?.cancel()
        let q = query
        guard Settings.shared.searchSuggestions, q.count >= 2 else { remote = []; return }
        fetch = Task {
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled else { return }
            let r = await Suggestions.fetch(q)
            if !Task.isCancelled, query == q { remote = r }
        }
    }

    private func acceptCompletion() -> KeyPress.Result {
        guard !completion.isEmpty else { return .ignored }
        text += completion
        return .handled
    }

    private func intro() {
        appeared = false
        glow = 0
        withAnimation(Motion.scaled(.spring(response: 0.5, dampingFraction: 0.82))) { appeared = true }
        withAnimation(Motion.scaled(.easeOut(duration: 0.35))) { glow = 0.9 }
        withAnimation(Motion.scaled(.easeInOut(duration: 1.1).delay(0.45))) { glow = 0 }
        DispatchQueue.main.async { focused = true }
    }

    private func run(_ row: Row) {
        switch row {
        case .tab(let t):
            // Switching to an already-open tab: drop this empty new tab, like Dia.
            if let me = store.selectedTab, me.url == nil, me.id != t.id { store.select(t); store.close(me) } else { store.select(t) }
        case .site(let u, _): store.selectedTab?.load(u)
        case .search(let s, _): if let u = Settings.shared.searchURL(for: s) { store.selectedTab?.load(u) }
        }
    }

    private func go() {
        let list = rows
        if selection >= 0, selection < list.count { run(list[selection]); return }
        if let u = resolveInput(text) { store.selectedTab?.load(u) }
    }

    private func ask() {
        guard !query.isEmpty else { return }
        store.pendingChatQuestion = query
        withAnimation(Motion.smooth) { store.chatPlainRequest += 1; store.showChat = true }
        text = ""
    }
}

/// Shown when the selected tab was put to sleep with ⌘B.
struct SleepingTabView: View {
    let tab: BrowserTab
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "moon.zzz.fill").font(.system(size: 40)).foregroundStyle(Brand.periwinkle)
            Text("This tab is asleep").font(.title2.weight(.semibold))
            Text("Its memory was freed. It keeps its history and wakes up where you left off.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380)
            Button("Wake Tab") { withAnimation(Motion.smooth) { tab.wake() } }
                .buttonStyle(.glassProminent).controlSize(.large)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Find in page

struct FindBar: View {
    @Bindable var store: BrowserStore
    let webView: WKWebView
    @StateVar private var query = ""
    @StateVar private var notFound = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "text.magnifyingglass").foregroundStyle(.secondary)
            TextField("Find on page", text: $query)
                .textFieldStyle(.plain).frame(width: 200)
                .focused($focused)
                .onSubmit { find(backwards: NSEvent.modifierFlags.contains(.shift)) }
                .onChange(of: query) { find(backwards: false) }
                .onKeyPress(.escape) { close(); return .handled }
            if notFound && !query.isEmpty { Text("Not found").font(.caption).foregroundStyle(Brand.red) }
            IconButton(symbol: "chevron.up", help: "Previous (⇧↩)", size: 24) { find(backwards: true) }
            IconButton(symbol: "chevron.down", help: "Next (↩)", size: 24) { find(backwards: false) }
            IconButton(symbol: "xmark", help: "Close (esc)", size: 24) { close() }
        }
        .padding(.leading, 12).padding(.trailing, 4).padding(.vertical, 4)
        .glassEffect(.regular, in: Capsule())
        .onAppear { focused = true }
        .onChange(of: store.showFind) { if store.showFind { focused = true } }
    }

    private func find(backwards: Bool) {
        guard !query.isEmpty else { notFound = false; return }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.wraps = true
        config.caseSensitive = false
        webView.find(query, configuration: config) { result in
            MainActor.assumeIsolated { notFound = !result.matchFound }
        }
    }

    private func close() {
        withAnimation(Motion.snappy) { store.showFind = false }
        webView.evaluateJavaScript("window.getSelection().removeAllRanges()")
        webView.window?.makeFirstResponder(webView)
    }
}

/// Layout animations for the window shell (split out to keep type-checking fast).
struct ShellAnimations: ViewModifier {
    let store: BrowserStore
    let layout: TabLayout
    let tabColor: NSColor?
    let scheme: ColorScheme

    func body(content: Content) -> some View {
        content
            // Hold page layout still while these animate (see WebHost.freeze) so it stays smooth.
            .onChange(of: store.showSidebar) { WebHost.freeze() }
            .onChange(of: store.showChat) { WebHost.freeze() }
            .onChange(of: layout) { WebHost.freeze() }
            .animation(Motion.layout, value: layout)
            .animation(Motion.layout, value: store.showSidebar)
            .animation(Motion.layout, value: store.showChat)
            .animation(Motion.scaled(.easeInOut(duration: 0.5)), value: tabColor)
            .animation(Motion.scaled(.easeInOut(duration: 0.3)), value: scheme)
    }
}

/// Requests other parts of the browser send to the window shell.
struct ShellEvents: ViewModifier {
    let store: BrowserStore
    let chat: ChatModel

    func body(content: Content) -> some View {
        content
            .onChange(of: store.chatAttachRequest) { chat.attach(store.selectedTab) }
            .onChange(of: store.chatPlainRequest) {
                if let q = store.pendingChatQuestion { store.pendingChatQuestion = nil; chat.send(q) }
            }
            .onChange(of: store.openNotesRequest) { store.openNotes() }
            .onChange(of: store.selectedTab?.url) { if !U2load.isVideoPage(store.selectedTab?.url) { store.showU2load = false } }
            .onChange(of: store.chatAttachTabRequest) {
                if let id = store.chatAttachTabRequest, let t = store.tab(id) { chat.attach(t) }
                store.chatAttachTabRequest = nil
            }
    }
}

/// How profile switches move: a short glide + fade for the page, a drop-in from the top for the
/// tab list. Short distances read as smooth; full-width slides flicker.
enum ProfileTransition {
    static func page(direction: Int) -> AnyTransition {
        let d: CGFloat = direction >= 0 ? 1 : -1
        return .asymmetric(
            insertion: .offset(x: 70 * d).combined(with: .opacity).combined(with: .scale(scale: 0.985)),
            removal: .offset(x: -70 * d).combined(with: .opacity).combined(with: .scale(scale: 0.985)))
    }
    static let tabs: AnyTransition = .asymmetric(
        insertion: .offset(y: -28).combined(with: .opacity),
        removal: .opacity)
}
