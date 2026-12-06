import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

// MARK: - Building blocks (Dia-style rows in rounded cards)

struct SettingsCard<Content: View>: View {
    var title: String? = nil
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.headline).padding(.leading, 4) }
            VStack(alignment: .leading, spacing: 10) { content }
                .padding(.horizontal, 16).padding(.vertical, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.primary.opacity(0.05)))
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(.primary.opacity(0.05)))
        }
    }
}

struct SettingsRow<Trailing: View>: View {
    let icon: String
    let color: Color
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color.gradient))
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

struct ToggleRow: View {
    let icon: String
    let color: Color
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool
    var body: some View {
        SettingsRow(icon: icon, color: color, title: title, subtitle: subtitle) {
            Toggle("", isOn: $isOn).toggleStyle(.switch).labelsHidden().tint(Brand.red)
        }
    }
}

// MARK: - Window

struct SettingsView: View {
    enum Pane: String, CaseIterable, Identifiable {
        case general = "General", profiles = "Profiles", linkRules = "Link Rules", appearance = "Appearance", search = "Search", privacy = "Privacy"
        case extensions = "Extensions", intelligence = "AI & Folders", passwords = "Passwords"
        case performance = "Performance", shortcuts = "Shortcuts"
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .general: "gearshape"
            case .profiles: "person.2.crop.square.stack"
            case .linkRules: "arrow.triangle.branch"
            case .appearance: "paintbrush"
            case .search: "magnifyingglass"
            case .privacy: "hand.raised"
            case .extensions: "puzzlepiece.extension"
            case .intelligence: "apple.intelligence"
            case .passwords: "key"
            case .performance: "gauge.with.dots.needle.33percent"
            case .shortcuts: "keyboard"
            }
        }
    }

    @StateVar private var pane: Pane = .general
    @Bindable private var settings = Settings.shared

    private func jump() {
        if let p = settings.settingsPane, let pane = Pane(rawValue: p) { self.pane = pane }
        settings.settingsPane = nil
    }

    // Plain state (saved by hand) so toggling it animates; @AppStorage changes didn't.
    @StateVar private var collapsed = UserDefaults.standard.bool(forKey: "settingsSidebarCollapsed")

    var body: some View {
        HStack(spacing: 0) {
            sidebar
            // Collapsed, the rail is narrower than the traffic lights, so the rail (and this line)
            // start below the title-bar strip and the lights sit on one even top bar.
            Rectangle().fill(.separator).frame(width: 1)
                .padding(.top, collapsed ? ChromeMetrics.titleBarHeight : 0)
            detail
        }
        .background(WindowOpenAnimator())
        .onAppear { jump() }
        .onChange(of: settings.settingsPane) { jump() }
        .tint(Brand.red)
        .frame(minWidth: 820, minHeight: 600)
        .ignoresSafeArea()
    }

    // Our own sidebar instead of NavigationSplitView: its toggle hid the whole column, this one
    // folds down to just the icons.
    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 2) {
            Color.clear.frame(height: ChromeMetrics.titleBarHeight) // traffic lights
            Button {
                withAnimation(Motion.layout) { collapsed.toggle() }
                UserDefaults.standard.set(collapsed, forKey: "settingsSidebarCollapsed")
            } label: {
                Image(systemName: "sidebar.left")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 34, height: 28)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(collapsed ? "Show labels" : "Show icons only")
            .accessibilityLabel(collapsed ? "Show labels" : "Show icons only")
            .padding(.leading, collapsed ? 11 : 13)
            .padding(.bottom, 6)
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Pane.allCases) { p in
                        SettingsSidebarRow(pane: p, selected: pane == p, collapsed: collapsed) { pane = p }
                    }
                }
                .padding(.horizontal, collapsed ? 8 : 10)
            }
            .scrollIndicators(.never)
        }
        // Collapsed it's just wide enough for the icons; the traffic lights then sit over the
        // title row, which has room for them.
        .frame(width: collapsed ? 56 : 210)
        .clipped()
        .frame(maxHeight: .infinity, alignment: .top)
        .background(alignment: .bottom) {
            Rectangle().fill(.regularMaterial)
                .padding(.top, collapsed ? ChromeMetrics.titleBarHeight : 0)
        }
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(pane.rawValue)
                .font(.system(size: 15, weight: .semibold))
                .frame(height: ChromeMetrics.titleBarHeight)
                .padding(.leading, collapsed ? ChromeMetrics.trafficLightsWidth - 56 + 20 : 28)
                .padding(.trailing, 28)
                .contentTransition(.interpolate)
            Divider().opacity(0.5)
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    switch pane {
                    case .general: GeneralPane()
                    case .appearance: AppearancePane()
                    case .search: SearchPane()
                    case .privacy: PrivacyPane()
                    case .extensions: ExtensionsPane()
                    case .intelligence: IntelligencePane()
                    case .passwords: PasswordsPane()
                    case .performance: PerformancePane()
                    case .shortcuts: ShortcutsPane()
                    case .profiles: ProfilesPane()
                    case .linkRules: LinkRulesPane()
                    }
                }
                .padding(.horizontal, 28).padding(.vertical, 20)
                .frame(maxWidth: 720, alignment: .leading)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct SettingsSidebarRow: View {
    let pane: SettingsView.Pane
    let selected: Bool
    let collapsed: Bool
    let action: () -> Void
    @StateVar private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: pane.icon)
                    .font(.system(size: 13.5))
                    .foregroundStyle(selected ? Brand.red : .primary)
                    .frame(width: 22)
                if !collapsed {
                    Text(pane.rawValue)
                        .font(.system(size: 13))
                        .lineLimit(1)
                        .fixedSize()
                        .transition(.opacity.combined(with: .scale(scale: 0.6, anchor: .leading)))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selected ? Brand.red.opacity(0.14) : (hover ? Color.primary.opacity(0.06) : .clear))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(collapsed ? pane.rawValue : "")
        .accessibilityLabel(pane.rawValue)
    }
}

/// Opens the Settings window by growing it out of the browser window (and fading it in) instead
/// of having it pop up at full size.
struct WindowOpenAnimator: NSViewRepresentable {
    final class Probe: NSView {
        private var done = false
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, !done else { return }
            done = true
            window.isMovableByWindowBackground = true
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            guard Motion.speed > 0 else { return }
            window.alphaValue = 0
            DispatchQueue.main.async { [weak window] in
                guard let window else { return }
                let target = window.frame
                let browser = NSApp.windows.first { $0 !== window && $0.isVisible && $0.canBecomeMain && $0.title != "Settings" }
                let from = browser?.frame ?? target
                let start = NSRect(x: from.midX - target.width * 0.42, y: from.midY - target.height * 0.42,
                                   width: target.width * 0.84, height: target.height * 0.84)
                window.setFrame(start, display: false)
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.32 / Motion.speed
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                    window.animator().setFrame(target, display: true)
                    window.animator().alphaValue = 1
                }
            }
        }
    }
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Panes

struct GeneralPane: View {
    @Bindable var s = Settings.shared
    var body: some View {
        SettingsCard(title: "Haptics & gestures") {
            ToggleRow(icon: "hand.tap", color: .pink, title: "Haptic feedback",
                      subtitle: "Gentle taps on a Force Touch trackpad when things happen", isOn: $s.hapticsEnabled)
            if s.hapticsEnabled {
                ForEach(Haptics.Event.allCases) { e in
                    Toggle(e.rawValue, isOn: Binding(get: { !s.disabledHaptics.contains(e.rawValue) },
                                                     set: { on in s.disabledHaptics.removeAll { $0 == e.rawValue }; if !on { s.disabledHaptics.append(e.rawValue) } }))
                        .toggleStyle(.checkbox).padding(.leading, 40)
                }
            }
            Divider()
            ToggleRow(icon: "arrow.clockwise", color: .blue, title: "Pull down to refresh",
                      subtitle: "At the top of a page, pull down with two fingers and release", isOn: $s.pullToRefresh)
        }
        SettingsCard(title: "Browsing") {
            ToggleRow(icon: "point.3.connected.trianglepath.dotted", color: .teal, title: "Nest links under the tab they came from",
                      subtitle: "Links opened in a new tab join a folder with their mother tab", isOn: $s.nestLinkedTabs)
            Divider()
            SettingsRow(icon: "note.text", color: .yellow, title: "After saving a page to Notes (⌘N / ⇧⌘N)",
                        subtitle: "Saving happens in the background either way") {
                Picker("", selection: $s.openNoteAfterClip) {
                    Text("Stay on page").tag(false)
                    Text("Open the note").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 230)
            }
            Divider()
            SettingsRow(icon: "folder", color: .brown, title: "Notes folder", subtitle: NotesStore.shared.folderPath) {
                HStack {
                    Button("Show") { NSWorkspace.shared.open(NotesStore.shared.folder) }
                    Button("Change…") {
                        let p = NSOpenPanel(); p.canChooseDirectories = true; p.canChooseFiles = false; p.canCreateDirectories = true
                        if p.runModal() == .OK, let u = p.url { NotesStore.shared.folderPath = u.path }
                    }
                }
            }
            Divider()
            SettingsRow(icon: "arrow.down.to.line.circle", color: Brand.red, title: "U2load downloads",
                        subtitle: U2load.shared.folderPath) {
                Button("Update yt-dlp") { Task { await U2load.shared.update() } }
            }
            Divider()
            SettingsRow(icon: "arrow.up.forward.square", color: .indigo, title: "When you open a link in a new tab",
                        subtitle: "Right-click → Open Link in New Tab, or ⌘-click. Hold ⇧ to do the opposite.") {
                Picker("", selection: $s.openLinksInBackground) {
                    Text("Switch to it").tag(false)
                    Text("Stay on this page").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 230)
            }
            Divider()
            SettingsRow(icon: "globe", color: .blue, title: "Default browser", subtitle: "Open web links from other apps in \(Brand.appName)") {
                Button("Make Default") {
                    let url = Bundle.main.bundleURL
                    NSWorkspace.shared.setDefaultApplication(at: url, toOpenURLsWithScheme: "http") { _ in }
                    NSWorkspace.shared.setDefaultApplication(at: url, toOpenURLsWithScheme: "https") { _ in }
                }
            }
        }
        SettingsCard(title: "Downloads") {
            SettingsRow(icon: "arrow.down.circle", color: .green, title: "Save files to", subtitle: "Downloads folder") {
                Button("Show") { NSWorkspace.shared.open(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]) }
            }
        }
    }
}

struct AppearancePane: View {
    @Bindable var s = Settings.shared
    var body: some View {
        SettingsCard(title: "Tabs") {
            SettingsRow(icon: "sidebar.left", color: Brand.crimson, title: "Tab layout", subtitle: "⌥⌘, switches between them") {
                Picker("", selection: $s.tabLayout) { ForEach(TabLayout.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 180)
            }
            Divider()
            SettingsRow(icon: "arrow.left.and.right", color: .indigo, title: "Sidebar width", subtitle: "You can also drag the sidebar’s edge") {
                Slider(value: $s.sidebarWidth, in: 200...460).frame(width: 180)
            }
        }
        SettingsCard(title: "Sites") {
            ToggleRow(icon: "play.rectangle.fill", color: .red, title: "Spatial YouTube",
                      subtitle: "Frosted glass header and menu, pill filters and rounder thumbnails. Reload YouTube to see a change.",
                      isOn: $s.youtubeSpatial)
        }
        SettingsCard(title: "Mode") {
            SettingsRow(icon: "circle.lefthalf.filled", color: .gray, title: "Appearance",
                        subtitle: "System follows your Mac’s light/dark setting. Web pages follow it too.") {
                Picker("", selection: $s.appearance) { ForEach(AppAppearance.allCases) { Text($0.label).tag($0) } }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 210)
            }
        }
        SettingsCard(title: "Motion") {
            SettingsRow(icon: "hare", color: .teal, title: "Animation speed",
                        subtitle: "How fast everything moves — tabs, panels, profiles, folders. Off switches animations off.") {
                Picker("", selection: Bindable(Settings.shared).animationSpeed) {
                    Text("Off").tag(0.0); Text("Slow").tag(0.7); Text("Normal").tag(1.0); Text("Fast").tag(1.4)
                }
                .pickerStyle(.segmented).labelsHidden().frame(width: 240)
            }
        }
        SettingsCard(title: "Sidebar colour") {
            SettingsRow(icon: "drop.halffull", color: .purple, title: "How the sidebar follows the website",
                        subtitle: "Match uses the site’s own colour (dark sites → dark sidebar). Subtle keeps your light/dark mode with a hint of it.") {
                Picker("", selection: Bindable(Settings.shared).strongColorMatch) {
                    Text("Match").tag(true)
                    Text("Subtle").tag(false)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 150)
            }
        }
        SettingsCard(title: "Colour") {
            ToggleRow(icon: "paintpalette", color: .orange, title: "Tint tabs with their website’s colour",
                      subtitle: "Each tab keeps the colour of the site it opened with. The sidebar takes a subtle wash of the selected tab’s colour, adjusted for light or dark mode.",
                      isOn: $s.matchPageColor)
        }
    }
}

struct SearchPane: View {
    @Bindable var s = Settings.shared
    private let sx = SearXNG.shared
    @StateVar private var showSXSettings = false

    var body: some View {
        SettingsCard(title: "Open-source search") { searxngCard }
        SettingsCard(title: "Search engine") {
            ForEach(SearchEngine.builtIn) { e in
                engineRow(id: e.id, name: e.name, subtitle: e.openSource ? "Open source · " + e.note : (e.note.isEmpty ? nil : e.note),
                          openSource: e.openSource)
                Divider()
            }
            engineRow(id: SearchEngine.customID, name: "Custom", subtitle: "Any engine — use %s where the query goes", openSource: false)
            if s.searchEngineID == SearchEngine.customID {
                TextField("https://searx.example.org/search?q=%s", text: $s.customSearchTemplate)
                    .textFieldStyle(.roundedBorder)
            }
        }
        SettingsCard(title: "Suggestions") {
            ToggleRow(icon: "text.bubble", color: .purple, title: "Search suggestions",
                      subtitle: "Ask your search engine for suggestions as you type in the link bar", isOn: $s.searchSuggestions)
        }
    }

    private func engineRow(id: String, name: String, subtitle: String?, openSource: Bool) -> some View {
        Button { s.searchEngineID = id } label: {
            HStack(spacing: 12) {
                Image(systemName: s.searchEngineID == id ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(s.searchEngineID == id ? Brand.red : .secondary).font(.title3)
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(name)
                        if openSource { Text("OPEN SOURCE").font(.system(size: 9, weight: .bold)).padding(.horizontal, 5).padding(.vertical, 2)
                            .background(Capsule().fill(.green.opacity(0.25))) }
                    }
                    if let subtitle { Text(subtitle).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private var searxngCard: some View {
        SettingsRow(icon: "magnifyingglass.circle.fill", color: Brand.plum, title: "SearXNG",
                    subtitle: "Private, open-source metasearch running on this Mac. Nothing leaves your computer except the searches it makes for you.") {
            switch sx.status {
            case .notInstalled, .failed:
                Button("Install") { Task { await sx.install() } }.buttonStyle(.glassProminent)
            case .installing:
                ProgressView().controlSize(.small)
            default:
                HStack {
                    if s.searchEngineID == SearchEngine.searxngID {
                        Text("In use").font(.caption.weight(.semibold)).foregroundStyle(Brand.red)
                    } else {
                        Button("Use") { s.searchEngineID = SearchEngine.searxngID; sx.ensureRunning() }.buttonStyle(.glassProminent)
                    }
                    Button("Settings") { withAnimation(Motion.snappy) { showSXSettings.toggle() } }
                    Button("Remove", role: .destructive) {
                        let a = NSAlert(); a.messageText = "Remove SearXNG?"
                        a.informativeText = "This stops the server and deletes it from this Mac (\(sx.dir.path))."
                        a.addButton(withTitle: "Remove"); a.addButton(withTitle: "Cancel")
                        if a.runModal() == .alertFirstButtonReturn { sx.remove() }
                    }
                }
            }
        }
        switch sx.status {
        case .installing(let text):
            VStack(alignment: .leading, spacing: 6) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.primary.opacity(0.08))
                        LightingEffect(speed: 1.5).frame(width: max(14, g.size.width * sx.progress)).clipShape(Capsule())
                            .animation(Motion.scaled(.easeInOut(duration: 0.6)), value: sx.progress)
                    }
                }
                .frame(height: 8)
                Text(text).font(.caption).foregroundStyle(.secondary)
            }
        case .failed(let msg):
            Text("Install or start failed: \(msg)").font(.caption).foregroundStyle(Brand.red).textSelection(.enabled)
        case .notInstalled:
            Text("Install downloads SearXNG from GitHub and sets up its own Python environment with uv (about 150 MB).")
                .font(.caption).foregroundStyle(.secondary)
        default:
            HStack(spacing: 6) {
                Circle().fill(sx.status == .running ? .green : sx.status == .starting ? .orange : .gray).frame(width: 7, height: 7)
                Text(sx.status == .running ? "Running at \(sx.baseURL)" : sx.status == .starting ? "Starting…" : "Stopped")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if sx.status == .running { Button("Stop") { sx.stop() }.controlSize(.small) }
                else if sx.status == .stopped { Button("Start") { sx.start() }.controlSize(.small) }
            }
        }
        if showSXSettings && sx.isInstalled { SearXNGSettings() }
    }
}

struct SearXNGSettings: View {
    @Bindable var sx = SearXNG.shared
    @StateVar private var portText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            HStack {
                Text("Port")
                Spacer()
                TextField("8888", text: $portText).textFieldStyle(.roundedBorder).frame(width: 80)
                    .onSubmit { if let p = Int(portText), (1024...65535).contains(p) { sx.port = p } }
            }
            HStack {
                Text("Safe search")
                Spacer()
                Picker("", selection: $sx.safeSearch) { Text("Off").tag(0); Text("Moderate").tag(1); Text("Strict").tag(2) }
                    .labelsHidden().frame(width: 140)
            }
            HStack {
                Text("Autocomplete source")
                Spacer()
                Picker("", selection: $sx.autocomplete) {
                    ForEach(SearXNG.autocompleteBackends, id: \.self) { Text($0.isEmpty ? "None" : $0.capitalized).tag($0) }
                }.labelsHidden().frame(width: 140)
            }
            HStack {
                Text("Language")
                Spacer()
                Picker("", selection: $sx.language) {
                    ForEach(["auto", "all", "en", "de", "fr", "es", "it", "pt", "nl", "ja", "zh", "ru", "bn", "hi"], id: \.self) { Text($0).tag($0) }
                }.labelsHidden().frame(width: 140)
            }
            HStack {
                Button("Apply & Restart") {
                    if let p = Int(portText), (1024...65535).contains(p) { sx.port = p }
                    sx.applySettingsAndRestart()
                }.buttonStyle(.glassProminent)
                Button("Engines & Preferences…") { AppState.shared.primaryStore?.newTab(url: URL(string: sx.baseURL + "/preferences")!) }
                Button("Edit settings.yml") { NSWorkspace.shared.open(sx.settingsFile) }
                Button("Log") { NSWorkspace.shared.open(sx.logFile) }
            }
            .controlSize(.small)
        }
        .onAppear { portText = String(sx.port) }
        .transition(.opacity.combined(with: .move(edge: .top)))
    }
}

struct PrivacyPane: View {
    @Bindable var s = Settings.shared
    private let blocker = ContentBlocker.shared
    private let ext = ExtensionManager.shared
    @StateVar private var newSite = ""

    var body: some View {
        SettingsCard(title: "Content blocking") {
            ToggleRow(icon: "hand.raised.fill", color: Brand.red, title: "Block ads", isOn: $s.blockAds)
            Divider()
            ToggleRow(icon: "circle.hexagongrid.fill", color: .orange, title: "Block cookie banners", isOn: $s.blockCookieBanners)
            Divider()
            ToggleRow(icon: "eyeglasses", color: .yellow, title: "Block trackers", isOn: $s.blockTrackers)
            Divider()
            HStack {
                Text(blocker.status).font(.caption).foregroundStyle(.secondary)
                if let d = s.lastFilterUpdate { Text("· updated \(d.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if blocker.isWorking { ProgressView().controlSize(.small) }
                Button("Update Filter Lists") { Task { await blocker.update() } }.disabled(blocker.isWorking)
            }
        }
        SettingsCard(title: "uBlock Origin Lite") {
            ToggleRow(icon: "shield.lefthalf.filled", color: Brand.crimson, title: "uBlock Origin Lite",
                      subtitle: ext.installed.first { $0.isBuiltIn }.map { "Version \($0.version) · built in" } ?? (ext.busy ?? "Not installed"),
                      isOn: $s.uBlockLiteEnabled)
            HStack {
                if let e = ext.lastError { Text(e).font(.caption).foregroundStyle(Brand.red) }
                Spacer()
                Button("Update uBlock Origin Lite") { Task { await ext.updateUBlockLite() } }.disabled(ext.busy != nil)
            }
        }
        SettingsCard(title: "Fingerprinting") {
            ToggleRow(icon: "touchid", color: .pink, title: "Anti-fingerprinting",
                      subtitle: "Canvas, WebGL, audio and font noise; Safari-like hardware values", isOn: $s.antiFingerprinting)
            Divider()
            ToggleRow(icon: "hand.raised.square", color: .mint, title: "Send Global Privacy Control", isOn: $s.globalPrivacyControl)
        }
        SettingsCard(title: "Anonymous windows") {
            SettingsRow(icon: "theatermasks.fill", color: .purple, title: "SOCKS5 proxy",
                        subtitle: "Anonymous windows send all traffic through this (Tor Browser: 127.0.0.1:9150)") {
                TextField("host:port", text: $s.anonymousProxy).textFieldStyle(.roundedBorder).frame(width: 150)
            }
        }
        SettingsCard(title: "Sites where blocking is off") {
            ForEach(s.allowlist, id: \.self) { h in
                HStack { Text(h); Spacer(); Button("Remove") { s.toggleAllowlist(h) } }
            }
            HStack {
                TextField("example.com", text: $newSite).textFieldStyle(.roundedBorder)
                Button("Add") { if !newSite.isEmpty { s.toggleAllowlist(newSite); newSite = "" } }
            }
        }
        SettingsCard(title: "Data") {
            SettingsRow(icon: "clock.arrow.circlepath", color: .gray, title: "Browsing history") {
                Button("Clear History") { HistoryStore.shared.clear() }
            }
            Divider()
            SettingsRow(icon: "trash", color: Brand.red, title: "Cookies & website data", subtitle: "Signs you out of websites") {
                Button("Clear…", role: .destructive) {
                    let a = NSAlert(); a.messageText = "Clear all cookies and website data?"
                    a.informativeText = "You’ll be signed out of websites. This can’t be undone."
                    a.addButton(withTitle: "Clear"); a.addButton(withTitle: "Cancel")
                    if a.runModal() == .alertFirstButtonReturn {
                        WKWebsiteDataStore.default().removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
                    }
                }
            }
        }
    }
}

struct ExtensionsPane: View {
    private let ext = ExtensionManager.shared
    @Bindable private var settings = Settings.shared

    var body: some View {
        SettingsCard(title: "Extensions") {
            if ext.installed.isEmpty {
                HStack { if ext.busy != nil { ProgressView().controlSize(.small) }; Text(ext.busy ?? "Turn on uBlock Origin Lite in Privacy").foregroundStyle(.secondary) }
            }
            ForEach(ext.installed) { item in
                HStack(spacing: 12) {
                    Group {
                        if let icon = item.icon { Image(nsImage: icon).resizable() } else { Image(systemName: "puzzlepiece.extension") }
                    }.frame(width: 28, height: 28)
                    VStack(alignment: .leading) {
                        Text(item.name)
                        Text(item.version + " · built in").font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Toggle("Pin to toolbar", isOn: Binding(get: { settings.isPinned(extension: item.id) },
                                                            set: { settings.setPinned($0, extension: item.id) }))
                        .toggleStyle(.checkbox)
                    if item.context.optionsPageURL != nil {
                        Button("Options") { if let u = item.context.optionsPageURL { AppState.shared.primaryStore?.newTab(url: u) } }
                    }
                    Button("Update") { Task { await ext.updateUBlockLite() } }.disabled(ext.busy != nil)
                }
            }
            if let e = ext.lastError { Text(e).foregroundStyle(Brand.red).font(.caption) }
            Text("2d.explofari runs uBlock Origin Lite on WebKit’s extension engine (the one Safari uses). Chrome Web Store extensions aren’t offered: WebKit is missing too many Chrome-only APIs for them to work reliably.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct IntelligencePane: View {
    @Bindable var s = Settings.shared
    var body: some View {
        SettingsCard(title: "Apple Intelligence") {
            SettingsRow(icon: "apple.intelligence", color: .purple, title: AIService.shared.statusText,
                        subtitle: "Chat, folder names and topic grouping run on Apple’s on-device model. Nothing is sent to a server.") {
                Image(systemName: AIService.shared.isAvailable ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                    .foregroundStyle(AIService.shared.isAvailable ? .green : .orange)
            }
        }
        SettingsCard(title: "Folders") {
            ToggleRow(icon: "sparkles.rectangle.stack", color: .blue, title: "Auto folders",
                      subtitle: "Group loose tabs by topic when they pile up (⌃⌘O any time)", isOn: $s.autoFolders)
            Divider()
            ToggleRow(icon: "character.cursor.ibeam", color: .teal, title: "Auto-rename folders",
                      subtitle: "Folders you rename yourself keep your name", isOn: $s.autoRenameFolders)
            Divider()
            ToggleRow(icon: "point.3.connected.trianglepath.dotted", color: Brand.crimson, title: "Link folders",
                      subtitle: "Links opened from a tab are grouped with their mother tab", isOn: $s.nestLinkedTabs)
        }
    }
}

struct PasswordsPane: View {
    @StateVar private var items: [Credential] = []
    var body: some View {
        SettingsCard(title: "Apple Passwords") {
            SettingsRow(icon: "key.fill", color: .gray, title: "Open the Passwords app",
                        subtitle: "Logins saved here go to your Keychain. iCloud sync and passkeys need an Apple-approved signed build.") {
                Button("Open") { PasswordManager.openPasswordsApp() }
            }
        }
        SettingsCard(title: "Saved by \(Brand.appName)") {
            if items.isEmpty { Text("None yet").foregroundStyle(.secondary) }
            ForEach(items) { c in
                HStack { Text(c.host); Text(c.user).foregroundStyle(.secondary); Spacer()
                    Button("Delete", role: .destructive) { PasswordManager.shared.delete(host: c.host, user: c.user); reload() } }
            }
        }
        .onAppear(perform: reload)
    }
    private func reload() { items = PasswordManager.shared.allCredentials() }
}

struct PerformancePane: View {
    @Bindable var s = Settings.shared
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        SettingsCard(title: "Memory") {
            SettingsRow(icon: "moon.zzz.fill", color: .indigo, title: "Put background tabs to sleep after",
                        subtitle: "Sleeping tabs free their memory and wake where you left off") {
                Picker("", selection: $s.hibernateAfterMinutes) {
                    Text("5 minutes").tag(5); Text("15 minutes").tag(15); Text("30 minutes").tag(30)
                    Text("1 hour").tag(60); Text("Never").tag(0)
                }.labelsHidden().frame(width: 140)
            }
            Divider()
            SettingsRow(icon: "gauge.with.dots.needle.33percent", color: .green, title: "Task manager", subtitle: "Memory and CPU per tab (⌘.)") {
                Button("Open") { openWindow(id: "tasks") }
            }
        }
    }
}

struct ShortcutsPane: View {
    var body: some View {
        ForEach(Shortcuts.all, id: \.0) { section, items in
            SettingsCard(title: section) {
                ForEach(items) { s in
                    HStack {
                        Text(s.title)
                        Spacer()
                        Text(s.keys).font(.system(.body, design: .rounded).weight(.semibold))
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.08)))
                    }
                    if s.id != items.last?.id { Divider() }
                }
            }
        }
    }
}

// MARK: - Profiles & Shares

struct ProfilesPane: View {
    @Bindable private var pm = ProfileManager.shared
    @StateVar private var name = ""
    @StateVar private var emoji = "✦"
    @StateVar private var color = 1
    @StateVar private var shareChoice: UUID?
    @StateVar private var newShareName = ""
    @StateVar private var editing: UUID?

    var body: some View {
        SettingsCard(title: "Profiles") {
            Text("A profile is a named space with its own tabs, folders and pinned tabs. Switch with ⌥← / ⌥→, a two-finger swipe over the sidebar, or the name at the top of the sidebar.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(pm.profiles) { p in
                ProfileRow(profile: p, editing: $editing)
                Divider()
            }
        }
        SettingsCard(title: "New profile") {
            HStack(spacing: 10) {
                TextField("🙂", text: $emoji).textFieldStyle(.roundedBorder).frame(width: 46).multilineTextAlignment(.center)
                TextField("Name (e.g. Work, Study)", text: $name).textFieldStyle(.roundedBorder)
                HStack(spacing: 4) {
                    ForEach(0..<6, id: \.self) { i in
                        Circle().fill(Profile.palette[i]).frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(.primary.opacity(color == i ? 0.8 : 0), lineWidth: 2))
                            .onTapGesture { color = i }
                    }
                }
            }
            HStack {
                Text("Share").foregroundStyle(.secondary)
                Picker("", selection: $shareChoice) {
                    Text("New share…").tag(UUID?.none)
                    ForEach(pm.shares) { sh in Text(sh.name).tag(Optional(sh.id)) }
                }
                .labelsHidden().frame(width: 200)
                if shareChoice == nil {
                    TextField("New share name", text: $newShareName).textFieldStyle(.roundedBorder)
                }
                Spacer()
                Button("Create Profile") {
                    let shareID = shareChoice ?? pm.addShare(name: newShareName.isEmpty ? name : newShareName).id
                    pm.addProfile(name: name, emoji: emoji, colorIndex: color, shareID: shareID)
                    name = ""; newShareName = ""; emoji = "✦"; shareChoice = nil
                }
                .buttonStyle(.glassProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            Label("A profile’s share is chosen once, when it’s created, and can’t be changed later.", systemImage: "lock")
                .font(.caption).foregroundStyle(.secondary)
        }
        SettingsCard(title: "Shares") {
            Text("A share holds logins & cookies, saved passwords, history and history-based suggestions. Profiles on the same share share these; different shares never see each other’s.")
                .font(.caption).foregroundStyle(.secondary)
            ForEach(pm.shares) { sh in
                ShareRow(share: sh)
                Divider()
            }
        }
    }
}

struct ProfileRow: View {
    let profile: Profile
    @Binding var editing: UUID?
    @StateVar private var name = ""
    @StateVar private var emoji = ""
    private var pm: ProfileManager { ProfileManager.shared }

    var body: some View {
        HStack(spacing: 10) {
            Text(profile.emoji).font(.title3).frame(width: 30, height: 30)
                .background(Circle().fill(profile.color.opacity(0.25)))
            if editing == profile.id {
                TextField("", text: $emoji).textFieldStyle(.roundedBorder).frame(width: 44)
                TextField("", text: $name).textFieldStyle(.roundedBorder)
                Button("Save") { pm.update(profile.id, name: name, emoji: emoji, colorIndex: profile.colorIndex); editing = nil }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(profile.name).font(.system(size: 13, weight: .semibold))
                    Label("Share: \(pm.share(profile.shareID)?.name ?? "?")", systemImage: "lock.fill")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Menu {
                    ForEach(0..<Profile.palette.count, id: \.self) { i in
                        Button(["Red", "Blue", "Purple", "Green", "Orange", "Teal", "Pink", "Indigo", "Mint", "Yellow"][i]) {
                            pm.update(profile.id, name: profile.name, emoji: profile.emoji, colorIndex: i)
                        }
                    }
                } label: { Circle().fill(profile.color).frame(width: 14, height: 14) }
                    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                Button("Rename") { name = profile.name; emoji = profile.emoji; editing = profile.id }
                Button("Delete", role: .destructive) {
                    let a = NSAlert()
                    a.messageText = "Delete the profile “\(profile.name)”?"
                    a.informativeText = "Its tabs and folders are closed. Its share (logins, history) is kept."
                    a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
                    if a.runModal() == .alertFirstButtonReturn { pm.deleteProfile(profile.id) }
                }
                .disabled(pm.profiles.count <= 1)
            }
        }
    }
}

struct ShareRow: View {
    let share: Share
    @StateVar private var renaming = false
    @StateVar private var name = ""
    private var pm: ProfileManager { ProfileManager.shared }

    var body: some View {
        let users = pm.profiles(using: share)
        HStack(spacing: 10) {
            Image(systemName: "externaldrive.fill.badge.person.crop").foregroundStyle(.secondary).frame(width: 30)
            if renaming {
                TextField("", text: $name).textFieldStyle(.roundedBorder)
                Button("Save") { pm.renameShare(share.id, to: name); renaming = false }
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(share.name).font(.system(size: 13, weight: .semibold))
                    Text(users.isEmpty ? "Not used by any profile" : "Used by " + users.map { "\($0.emoji) \($0.name)" }.joined(separator: ", "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Rename") { name = share.name; renaming = true }
                Button("Clear Data…") {
                    let a = NSAlert()
                    a.messageText = "Clear cookies, logins and history in “\(share.name)”?"
                    a.informativeText = "Every profile using this share is signed out of websites. This can’t be undone."
                    a.addButton(withTitle: "Clear"); a.addButton(withTitle: "Cancel")
                    if a.runModal() == .alertFirstButtonReturn { pm.clearData(of: share.id) }
                }
                Button("Delete", role: .destructive) { pm.deleteShare(share.id) }
                    .disabled(share.isDefault || !users.isEmpty)
                    .help(users.isEmpty ? "" : "Delete or move the profiles using it first")
            }
        }
    }
}

// MARK: - Link rules

struct LinkRulesPane: View {
    @Bindable private var pm = ProfileManager.shared
    @StateVar private var pattern = ""
    @StateVar private var target: LinkRule.Target?

    var body: some View {
        SettingsCard(title: "Link rules") {
            Text("Links to these sites or addresses always open where you choose — in a profile, or in a private window. A domain also covers its subdomains; add a path (example.com/docs) to match only part of a site.")
                .font(.caption).foregroundStyle(.secondary)
            if pm.linkRules.isEmpty { Text("No rules yet").foregroundStyle(.secondary) }
            ForEach(pm.linkRules) { r in
                HStack(spacing: 10) {
                    Image(systemName: "link").foregroundStyle(.secondary)
                    Text(r.pattern).font(.system(size: 13, weight: .medium))
                    Image(systemName: "arrow.right").font(.caption).foregroundStyle(.tertiary)
                    Text(label(r.target)).foregroundStyle(.secondary)
                    Spacer()
                    Button(role: .destructive) { pm.linkRules.removeAll { $0.id == r.id } } label: { Image(systemName: "trash") }
                        .buttonStyle(.plain).foregroundStyle(.secondary)
                }
                Divider()
            }
        }
        SettingsCard(title: "Add a rule") {
            HStack {
                TextField("example.com or example.com/path", text: $pattern).textFieldStyle(.roundedBorder)
                Picker("", selection: $target) {
                    Text("Choose…").tag(LinkRule.Target?.none)
                    ForEach(pm.profiles) { p in Text("\(p.emoji) \(p.name)").tag(Optional(LinkRule.Target.profile(p.id))) }
                    Text("🕶 Private window").tag(Optional(LinkRule.Target.privateWindow))
                }
                .labelsHidden().frame(width: 190)
                Button("Add") {
                    if let target { pm.linkRules.append(LinkRule(pattern: pattern.trimmingCharacters(in: .whitespaces), target: target)) }
                    pattern = ""; target = nil
                }
                .buttonStyle(.glassProminent)
                .disabled(pattern.trimmingCharacters(in: .whitespaces).isEmpty || target == nil)
            }
        }
    }

    private func label(_ t: LinkRule.Target) -> String {
        switch t {
        case .privateWindow: "Private window"
        case .profile(let id): pm.profile(id).map { "\($0.emoji) \($0.name)" } ?? "Deleted profile"
        }
    }
}
