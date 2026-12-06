import AppKit
import Observation
import WebKit
import Network

/// One profile's browsing state inside a window: its tabs, folders and selection. A normal
/// window holds one of these per profile (see WindowModel); private windows hold one with no profile.
@Observable @MainActor
final class BrowserStore: NSObject, Identifiable {
    let id = UUID()
    let isPrivate: Bool
    let isAnonymous: Bool
    /// The profile shown (nil in private windows) and the share holding its data.
    let profileID: UUID?
    let shareID: UUID?
    var profile: Profile? { profileID.flatMap { ProfileManager.shared.profile($0) } }
    /// Browsing history for this profile's share (private windows keep none).
    @ObservationIgnored let history: HistoryStore

    var tabs: [BrowserTab] = []
    var groups: [TabGroup] = []
    var selectedID: UUID?
    var showChat = false
    var showSidebar = true
    var showFind = false
    /// 0…1 while pulling down at the top of the page (pull to refresh).
    var pullProgress: Double = 0
    /// "<tab> went to sleep" notice (bottom-left).
    var sleepNotice: String?
    /// Chat history per tab: kept when the chat panel closes, dropped when the tab closes.
    @ObservationIgnored private var chats: [UUID: ChatModel] = [:]
    func chat(for tab: BrowserTab?) -> ChatModel {
        let key = tab?.id ?? id
        if let c = chats[key] { return c }
        let c = ChatModel()
        chats[key] = c
        return c
    }
    /// ⌘N "save this page to which note?" picker.
    var showNotePicker = false
    /// U2load (yt-dlp) panel under the toolbar.
    var showU2load = false
    /// Bumped to open the Notes window (e.g. after a clip when "open the note" is chosen).
    var openNotesRequest = 0
    /// The tab whose name is being edited inline in the sidebar.
    var renamingTabID: UUID?
    var showHistory = false
    var showShortcuts = false
    /// Bumped to open the assistant with / without the current tab attached.
    var chatAttachRequest = 0
    var chatPlainRequest = 0
    /// Attach a specific tab to Chat (home page "Add tabs").
    var chatAttachTabRequest: UUID?
    /// A question typed on the home page to send to Chat.
    var pendingChatQuestion: String?
    var isOrganizing = false
    var focusAddressBar = 0
    var toast: String?

    @ObservationIgnored let dataStore: WKWebsiteDataStore
    @ObservationIgnored weak var window: NSWindow?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var renameTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastAutoOrganize = Date.distantPast
    @ObservationIgnored private var restoring = false

    var extensionsEnabled: Bool { !isPrivate }
    /// Profiles whose session file is owned by a live store (a second window starts fresh).
    private static var ownedProfiles: Set<UUID> = []
    /// This store restores from and saves to its profile's session file.
    @ObservationIgnored private var ownsSession = false

    /// A private / anonymous window.
    init(isPrivate: Bool, anonymous: Bool = false) {
        self.isPrivate = true
        self.isAnonymous = anonymous
        self.profileID = nil
        self.shareID = nil
        self.dataStore = .nonPersistent()
        self.history = HistoryStore(file: nil)
        super.init()
        if anonymous { configureProxy() }
        for url in AppState.shared.pendingPrivateURLs { newTab(url: url) }
        AppState.shared.pendingPrivateURLs = []
        finishInit()
    }

    /// A profile in a normal window.
    init(profile: Profile) {
        self.isPrivate = false
        self.isAnonymous = false
        self.profileID = profile.id
        self.shareID = profile.shareID
        self.dataStore = ProfileManager.shared.dataStore(for: profile.shareID)
        self.history = ProfileManager.shared.history(for: profile.shareID)
        super.init()
        if let pending = AppState.shared.pendingWindowRestore, pending.profile == nil || pending.profile == profile.id {
            AppState.shared.pendingWindowRestore = nil
            apply(pending)
        }
        if !Self.ownedProfiles.contains(profile.id) {
            Self.ownedProfiles.insert(profile.id)
            ownsSession = true
            if tabs.isEmpty, let data = try? Data(contentsOf: Self.sessionURL(for: profile.id)),
               let snap = try? JSONDecoder().decode(Snapshot.self, from: data) {
                apply(snap)
            }
        }
        finishInit()
    }

    private func finishInit() {
        if tabs.isEmpty { newTab(url: nil) }
        AppState.shared.register(self)
        if extensionsEnabled { ExtensionManager.shared.controller.didOpenWindow(self) }
    }

    private func configureProxy() {
        let parts = Settings.shared.anonymousProxy.split(separator: ":")
        guard parts.count == 2, let port = NWEndpoint.Port(String(parts[1])) else { return }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(String(parts[0])), port: port)
        dataStore.proxyConfigurations = [ProxyConfiguration(socksv5Proxy: endpoint)]
    }

    // MARK: Queries

    var selectedTab: BrowserTab? { selectedID.flatMap(tab) }
    func tab(_ id: UUID) -> BrowserTab? { tabs.first { $0.id == id } }
    func group(_ id: UUID?) -> TabGroup? { id.flatMap { gid in groups.first { $0.id == gid } } }
    var pinnedTabs: [BrowserTab] { tabs.filter(\.isPinned) }
    var looseTabs: [BrowserTab] { tabs.filter { !$0.isPinned && $0.groupID == nil } }
    func tabs(in group: TabGroup) -> [BrowserTab] { tabs.filter { !$0.isPinned && $0.groupID == group.id } }

    /// Depth-first tree of `list` using parent links, so child tabs sit under their mother tab.
    func tree(_ list: [BrowserTab]) -> [(tab: BrowserTab, depth: Int)] {
        let ids = Set(list.map(\.id))
        var out: [(BrowserTab, Int)] = []
        func visit(_ t: BrowserTab, _ depth: Int) {
            out.append((t, depth))
            for c in list where c.parentID == t.id { visit(c, min(depth + 1, 4)) }
        }
        for t in list where t.parentID == nil || !ids.contains(t.parentID!) { visit(t, 0) }
        return out
    }

    enum SidebarItem: Identifiable {
        case group(TabGroup)
        case tab(BrowserTab, depth: Int)
        var id: UUID {
            switch self {
            case .group(let g): g.id
            case .tab(let t, _): t.id
            }
        }
    }

    /// Folders and loose tabs interleaved in tab order: a folder sits where its first tab is, so a
    /// folder made from tabs lower down stays there instead of jumping to the top.
    func sidebarItems(includeInternal: Bool = true) -> [SidebarItem] {
        var families: [UUID: [(tab: BrowserTab, depth: Int)]] = [:]
        var root: UUID?
        for item in tree(looseTabs.filter { includeInternal || !$0.isInternal }) {
            if item.depth == 0 { root = item.tab.id }
            if let root { families[root, default: []].append(item) }
        }
        var out: [SidebarItem] = []
        var placed = Set<UUID>()
        for t in tabs where !t.isPinned {
            if let gid = t.groupID {
                if let g = group(gid), placed.insert(gid).inserted { out.append(.group(g)) }
            } else if let family = families[t.id] {
                out += family.map { .tab($0.tab, depth: $0.depth) }
            }
        }
        // Folders without tabs (rare) go first, where every folder used to be.
        let empty = groups.filter { !placed.contains($0.id) }.map { SidebarItem.group($0) }
        return empty + out
    }

    /// Tabs in the order they appear on screen.
    var visualOrder: [BrowserTab] {
        pinnedTabs + sidebarItems().flatMap { item -> [BrowserTab] in
            switch item {
            case .group(let g): tree(tabs(in: g)).map(\.tab)
            case .tab(let t, _): [t]
            }
        }
    }

    // MARK: Tab operations

    @discardableResult
    func newTab(url: URL?, select: Bool = true, parentID: UUID? = nil, groupID: UUID? = nil, deferLoad: Bool = false, insertAfter: BrowserTab? = nil) -> BrowserTab {
        let t = BrowserTab(url: url, parentID: parentID, groupID: groupID)
        t.store = self
        if let insertAfter, let i = tabs.firstIndex(of: insertAfter) {
            tabs.insert(t, at: i + 1)
        } else {
            tabs.append(t)
        }
        if select {
            if !deferLoad { t.wake() }
            self.select(t)
        } else if !deferLoad, url != nil {
            t.wake() // background tabs load so they're ready; they hibernate later if unused
        }
        if url == nil && select { focusAddressBar += 1 }
        scheduleSave()
        return t
    }

    /// Opens a link from `parent` as a nested child tab and puts both in a link folder.
    @discardableResult
    func openChild(of opener: BrowserTab, url: URL?, select: Bool, deferLoad: Bool = false) -> BrowserTab {
        guard Settings.shared.nestLinkedTabs else {
            return newTab(url: url, select: select, deferLoad: deferLoad, insertAfter: opener)
        }
        // One level only: links opened from any tab in the family hang off the family's first
        // ("mother") tab, never off a child — so the folder stays a flat list under one tab.
        let parent = motherTab(of: opener)
        var groupID = parent.groupID
        if groupID == nil, !parent.isPinned {
            let g = TabGroup(name: shortName(parent.displayTitle), kind: .linked)
            groups.insert(g, at: 0)
            parent.groupID = g.id
            groupID = g.id
        }
        let anchor = lastDescendant(of: parent)
        let child = newTab(url: url, select: select, parentID: parent.isPinned ? nil : parent.id,
                           groupID: groupID, deferLoad: deferLoad, insertAfter: anchor)
        if let g = group(groupID) { scheduleRename(g) }
        return child
    }

    /// The top of a tab's family: follow parent links up to the first tab.
    func motherTab(of tab: BrowserTab) -> BrowserTab {
        var current = tab
        var seen: Set<UUID> = [tab.id]
        while let pid = current.parentID, let p = self.tab(pid), seen.insert(p.id).inserted { current = p }
        return current
    }

    private func lastDescendant(of tab: BrowserTab) -> BrowserTab {
        var last = tab
        for t in tabs where t.parentID == last.id || t.parentID == tab.id { last = t }
        return last
    }

    func select(_ tab: BrowserTab) {
        let previous = selectedTab
        guard previous?.id != tab.id || tab.isHibernated else { return }
        selectedID = tab.id
        tab.lastActive = Date()
        tab.wake()
        if let g = group(tab.groupID), g.isCollapsed { g.isCollapsed = false }
        if extensionsEnabled {
            ExtensionManager.shared.controller.didActivateTab(tab, previousActiveTab: previous)
        }
        scheduleSave()
    }

    func close(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(of: tab) else { return }
        let order = visualOrder
        let wasSelected = tab.id == selectedID
        // Children are adopted by the closed tab's own parent.
        // If a mother tab closes, her first child becomes the new mother of the rest.
        let kids = tabs.filter { $0.parentID == tab.id }
        if let heir = kids.first {
            heir.parentID = tab.parentID
            for c in kids.dropFirst() { c.parentID = tab.parentID ?? heir.id }
        }
        if !isPrivate, tab.url != nil {
            AppState.shared.recordClosed(.tab(Snapshot.T(tab), interaction: tab.webView?.interactionState ?? tab.savedInteractionState, groupName: group(tab.groupID)?.name))
        }
        tab.close()
        chats[tab.id] = nil
        tabs.remove(at: index)
        let gid = tab.groupID
        cleanUpGroup(gid)
        if wasSelected {
            let next = tab.parentID.flatMap(self.tab)
                ?? order.drop(while: { $0.id != tab.id }).dropFirst().first(where: { !$0.isPinned })
                ?? order.last(where: { $0.id != tab.id && !$0.isPinned })
            if let next { select(next) } else { selectedID = nil; newTab(url: nil) }
        }
        if let g = group(gid) { scheduleRename(g) }
        scheduleSave()
    }

    func closeSelected() {
        guard let t = selectedTab else { return }
        Haptics.play(.closeTab)
        if t.isInternal { closeNotes() } else { close(t) }
    }

    /// ⌘T: a fresh home-page tab with the address bar focused.
    func openNewTab() { newTab(url: nil); Haptics.play(.newTab) }

    /// ⌥⌘T: a new tab inside the current tab's folder (makes a folder if there isn't one).
    func openNewTabInGroup() {
        guard let current = selectedTab, !current.isPinned else { openNewTab(); return }
        let g = group(current.groupID) ?? newFolder(with: [current])
        let anchor = tabs(in: g).last ?? current
        newTab(url: nil, groupID: g.id, insertAfter: anchor)
    }

    func zoom(by delta: Double) {
        guard let w = selectedTab?.webView else { return }
        w.pageZoom = min(max(w.pageZoom + delta, 0.3), 3)
        flash("Zoom \(Int((w.pageZoom * 100).rounded()))%")
    }

    /// The built-in Notes tab's address.
    static let notesURL = URL(string: "explofari://notes")!

    var notesTab: BrowserTab? { tabs.first { $0.isInternal } }

    /// Springy move used when the Notes icon flies between the bottom bar and the sidebar.
    static var notesSpring: Animation { Motion.scaled(.spring(response: 0.55, dampingFraction: 0.78)) }

    /// Shows Notes inside this window (reusing the Notes tab if one is open), optionally on a note.
    func openNotes(select noteID: String? = nil) {
        if let noteID { NotesStore.shared.selectedID = noteID }
        withAnimation(Self.notesSpring) {
            if let t = notesTab { select(t) }
            else {
                let t = newTab(url: Self.notesURL, select: false, deferLoad: true)
                t.title = "Notes"
                select(t)
            }
        }
    }

    /// Closes Notes; its icon slides back down to the bottom bar.
    func closeNotes() {
        guard let t = notesTab else { return }
        withAnimation(Self.notesSpring) { close(t) }
    }

    /// ⌘B: put the current tab to sleep (frees its memory; click to wake).
    func sleepSelected() {
        guard let t = selectedTab, t.url != nil, !t.isInternal else { return }
        if t.neverSleep { flash("“\(t.displayTitle)” is set to never sleep"); return }
        t.hibernate()
    }

    /// Bottom-left notice when tabs go to sleep (batched if several sleep at once).
    @ObservationIgnored private var sleepBatch: [String] = []
    @ObservationIgnored private var sleepNoticeTask: Task<Void, Never>?
    func noteSleep(_ tab: BrowserTab) {
        sleepBatch.append(tab.displayTitle)
        let text = sleepBatch.count == 1 ? "“\(sleepBatch[0])” went to sleep" : "\(sleepBatch.count) tabs went to sleep"
        withAnimation(Motion.snappy) { sleepNotice = text }
        Haptics.play(.tabSleep)
        sleepNoticeTask?.cancel()
        sleepNoticeTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled, let self else { return }
            self.sleepBatch = []
            withAnimation(Motion.smooth) { self.sleepNotice = nil }
        }
    }

    /// ⇧⌘T: reopen the most recently closed tab (or window).
    func reopenClosed(openWindow: () -> Void) {
        guard let item = AppState.shared.closedItems.popLast() else { flash("Nothing to reopen"); return }
        switch item {
        case .tab(let t, let interaction, let groupName):
            let gid = group(t.group)?.id ?? groups.first(where: { $0.name == groupName })?.id
            let tab = newTab(url: t.url, select: false, deferLoad: true, insertAfter: nil)
            tab.title = t.title
            tab.groupID = gid
            tab.savedInteractionState = interaction
            select(tab)
        case .window(let snap):
            AppState.shared.pendingWindowRestore = snap
            openWindow()
        }
    }

    func togglePin(_ tab: BrowserTab) {
        withAnimation {
            tab.isPinned.toggle()
            if tab.isPinned {
                tab.pinnedURL = tab.url
                let gid = tab.groupID
                tab.groupID = nil
                tab.parentID = nil
                cleanUpGroup(gid)
            } else {
                tab.pinnedURL = nil
            }
        }
        scheduleSave()
    }

    func duplicate(_ tab: BrowserTab) {
        newTab(url: tab.url, groupID: tab.groupID, insertAfter: tab)
    }

    func selectRelative(_ offset: Int) {
        let order = visualOrder
        guard !order.isEmpty, let i = order.firstIndex(where: { $0.id == selectedID }) else { return }
        select(order[(i + offset + order.count) % order.count])
    }

    func selectIndex(_ n: Int) {
        let order = visualOrder
        guard !order.isEmpty else { return }
        select(n >= 9 ? order.last! : order[min(n - 1, order.count - 1)])
    }

    // MARK: Folders

    @discardableResult
    func newFolder(with members: [BrowserTab], name: String = "New Folder", kind: TabGroup.Kind = .manual) -> TabGroup {
        let g = TabGroup(name: name, kind: kind)
        withAnimation(Motion.scaled(.smooth)) {
            groups.insert(g, at: 0)
            for t in members where !t.isPinned { let old = t.groupID; t.groupID = g.id; cleanUpGroup(old) }
        }
        if kind != .manual || name == "New Folder" { scheduleRename(g) }
        scheduleSave()
        return g
    }

    func move(_ tab: BrowserTab, to group: TabGroup?) {
        let old = tab.groupID
        withAnimation(Motion.scaled(.smooth)) {
            tab.isPinned = false
            tab.groupID = group?.id
            if group == nil { tab.parentID = nil }
            cleanUpGroup(old)
        }
        if let group { scheduleRename(group) }
        if let g = self.group(old) { scheduleRename(g) }
        scheduleSave()
    }

    func ungroup(_ group: TabGroup) {
        withAnimation(Motion.scaled(.smooth)) {
            for t in tabs(in: group) { t.groupID = nil }
            groups.removeAll { $0.id == group.id }
        }
        scheduleSave()
    }

    func closeGroup(_ group: TabGroup) {
        for t in tabs(in: group) { close(t) }
        groups.removeAll { $0.id == group.id }
        scheduleSave()
    }

    func rename(_ group: TabGroup, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        group.name = n
        group.userNamed = true
        scheduleSave()
    }

    /// Asks the on-device model to rename the folder from its contents again.
    func smartRename(_ group: TabGroup) {
        group.userNamed = false
        scheduleRename(group, delay: 0)
    }

    // MARK: Moving between profiles

    /// Other profiles open in this window that use the same Share (same logins and cookies), so a
    /// tab can move to them live, without reloading or signing in again.
    func siblingStores() -> [BrowserStore] {
        guard !isPrivate, let shareID, let model = WindowModel.model(containing: self) else { return [] }
        return model.stores.filter { $0 !== self && !$0.isPrivate && $0.shareID == shareID }
    }

    func send(_ tab: BrowserTab, to target: BrowserStore) { send([tab], group: nil, to: target) }
    func send(_ group: TabGroup, to target: BrowserStore) { send(tabs(in: group), group: group, to: target) }

    private func send(_ moving: [BrowserTab], group: TabGroup?, to target: BrowserStore) {
        guard target !== self, target.shareID == shareID, !moving.isEmpty else { return }
        let ids = Set(moving.map(\.id))
        let order = visualOrder
        let selectedMoves = selectedID.map(ids.contains) ?? false
        let oldGroups = Set(moving.compactMap(\.groupID))
        withAnimation(Motion.scaled(.smooth)) {
            for t in moving {
                // Tabs staying behind that hung off a moving tab become top-level here.
                for c in tabs where c.parentID == t.id && !ids.contains(c.id) { c.parentID = nil }
                if group == nil {
                    t.groupID = nil
                    t.parentID = nil
                } else if let p = t.parentID, !ids.contains(p) {
                    t.parentID = nil
                }
                chats[t.id] = nil
                t.store = target
            }
            tabs.removeAll { ids.contains($0.id) }
            if let group {
                groups.removeAll { $0.id == group.id }
                target.groups.append(group)
            } else {
                oldGroups.forEach { cleanUpGroup($0) }
            }
            target.tabs.append(contentsOf: moving)
        }
        if selectedMoves {
            let next = order.drop(while: { !ids.contains($0.id) }).first(where: { !ids.contains($0.id) && !$0.isPinned })
                ?? order.last(where: { !ids.contains($0.id) && !$0.isPinned })
            if let next { select(next) } else { selectedID = nil; newTab(url: nil) }
        }
        if target.selectedID == nil { target.selectedID = moving.first?.id }
        if group == nil { for g in oldGroups.compactMap(self.group) { scheduleRename(g) } }
        scheduleSave()
        target.scheduleSave()
        let what = group.map { "“\($0.name)”" } ?? (moving.count == 1 ? "Tab" : "\(moving.count) tabs")
        flash("\(what) moved to \(target.profile?.name ?? "profile")")
    }

    private func cleanUpGroup(_ gid: UUID?) {
        guard let g = group(gid) else { return }
        let count = tabs(in: g).count
        if count == 0 || (count == 1 && g.kind != .manual) {
            for t in tabs(in: g) { t.groupID = nil }
            groups.removeAll { $0.id == g.id }
        }
    }

    private func shortName(_ s: String) -> String {
        let cut = s.split(whereSeparator: { "|–—-:·".contains($0) }).first.map(String.init) ?? s
        let words = cut.split(separator: " ").prefix(3).joined(separator: " ")
        return words.isEmpty ? "Links" : words
    }

    // MARK: Change tracking

    func tabDidChange(_ tab: BrowserTab, titleChanged: Bool) {
        // A tab that joined a folder blank (⌥⌘T) counts as "added" once its first page has a title.
        if titleChanged, !tab.reportedFirstTitle {
            tab.reportedFirstTitle = true
            if let g = group(tab.groupID) { scheduleRename(g) }
        }
        if titleChanged { maybeAutoOrganize() }
        scheduleSave()
    }

    /// AI rename of a folder after tabs are added or removed. Waits 5 seconds after the latest
    /// change (so opening several tabs in a row produces one rename), then waits for the new
    /// tabs' titles to load, then names the folder from every tab in it. Never touches a folder
    /// the user renamed, until they choose "Rename with Apple Intelligence".
    func scheduleRename(_ group: TabGroup, delay: Double = 5) {
        guard Settings.shared.autoRenameFolders || delay == 0, !group.userNamed else { return }
        renameTasks[group.id]?.cancel()
        renameTasks[group.id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            // Give freshly opened tabs up to 8 more seconds to report their titles.
            for _ in 0..<16 {
                let loading = self.tabs(in: group).contains { $0.url != nil && $0.title.isEmpty && !$0.isHibernated }
                if !loading { break }
                try? await Task.sleep(for: .milliseconds(500))
                if Task.isCancelled { return }
            }
            guard self.groups.contains(where: { $0.id == group.id }), !group.userNamed else { return }
            let members = self.tabs(in: group).filter { !$0.title.isEmpty || $0.customTitle != nil }
            guard !members.isEmpty else { return }
            group.isRenaming = true
            defer { group.isRenaming = false }
            let result = await AIService.shared.folderName(for: members.map { ($0.displayTitle, $0.host ?? "") })
            if let result, !group.userNamed, !Task.isCancelled {
                withAnimation(Motion.scaled(.smooth)) {
                    group.name = result.name
                    if let sym = result.symbol { group.symbol = sym }
                }
                Haptics.play(.folderNamed)
                self.scheduleSave()
            }
        }
    }

    // MARK: Tab names

    func renameTab(_ tab: BrowserTab, to name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        tab.customTitle = n.isEmpty ? nil : n
        scheduleSave()
    }

    func smartRenameTab(_ tab: BrowserTab) {
        tab.isRenaming = true
        Task {
            defer { tab.isRenaming = false }
            let page = await PageContext.read(tab)
            if let name = await AIService.shared.tabName(title: tab.title, host: tab.host ?? "", excerpt: page?.text ?? "") {
                withAnimation(Motion.scaled(.smooth)) { tab.customTitle = name }
                scheduleSave()
            } else {
                flash(AIService.shared.isAvailable ? "Couldn’t name this tab" : AIService.shared.statusText)
            }
        }
    }

    /// Auto folders: when enough loose tabs pile up, cluster them.
    func maybeAutoOrganize() {
        guard Settings.shared.autoFolders, !isOrganizing,
              looseTabs.filter({ !$0.title.isEmpty }).count >= 6,
              Date().timeIntervalSince(lastAutoOrganize) > 90 else { return }
        lastAutoOrganize = Date()
        Task { await organize(silent: true) }
    }

    /// Groups loose tabs into topic folders (on-device model, or by site as a fallback).
    func organize(silent: Bool = false) async {
        let loose = looseTabs.filter { $0.url != nil }
        guard loose.count >= 2 else { if !silent { flash("Nothing to organize") }; return }
        isOrganizing = true
        defer { isOrganizing = false }
        let clusters = await AIService.shared.clusterTabs(loose.map { ($0.displayTitle, $0.host ?? "") })
        var made = 0
        withAnimation(Motion.scaled(.smooth(duration: 0.45))) {
            for c in clusters where c.indices.count >= 2 {
                let members: [BrowserTab] = c.indices.filter { loose.indices.contains($0) }.map { loose[$0] }.filter { (t: BrowserTab) -> Bool in t.groupID == nil }
                guard members.count >= 2 else { continue }
                let g = TabGroup(name: c.name, kind: .auto)
                groups.append(g)
                for m in members { m.groupID = g.id }
                made += 1
            }
        }
        if !silent { flash(made == 0 ? "No clear topics yet" : "Created \(made) folder\(made == 1 ? "" : "s")") }
        scheduleSave()
    }

    func flash(_ message: String) {
        withAnimation(Motion.scaled(.spring)) { toast = message }
        Task { try? await Task.sleep(for: .seconds(2.2)); withAnimation(Motion.scaled(.easeOut)) { if self.toast == message { self.toast = nil } } }
    }

    // MARK: Memory

    func hibernateIdleTabs(olderThan minutes: Int, force: Bool = false) {
        let cutoff = Date().addingTimeInterval(-Double(minutes) * 60)
        for t in tabs where t.id != selectedID && !t.isHibernated && !t.neverSleep && !t.isInternal && (force || t.lastActive < cutoff) {
            t.webView?.requestMediaPlaybackState { state in
                MainActor.assumeIsolated { if state != .playing { t.hibernate() } }
            }
        }
    }

    // MARK: Persistence

    struct Snapshot: Codable {
        struct T: Codable {
            var id: UUID; var url: URL?; var title: String; var pinned: Bool; var pinnedURL: URL?; var parent: UUID?; var group: UUID?
            var color: [Double]?
            /// Small PNG of the favicon, so sleeping/restored tabs (and pinned tiles) keep their icon.
            var icon: Data?
            var custom: String?
            var noSleep: Bool?
            @MainActor init(_ t: BrowserTab) {
                custom = t.customTitle
                noSleep = t.neverSleep ? true : nil
                icon = t.favicon.flatMap(Self.png)
                id = t.id; url = t.url; title = t.title; pinned = t.isPinned; pinnedURL = t.pinnedURL; parent = t.parentID; group = t.groupID
                color = t.pageColor.map { [$0.redComponent, $0.greenComponent, $0.blueComponent] }
            }

            @MainActor static func png(_ img: NSImage) -> Data? {
                let size = 32
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                img.draw(in: NSRect(x: 0, y: 0, width: size, height: size))
                NSGraphicsContext.restoreGraphicsState()
                return rep.representation(using: .png, properties: [:])
            }
        }
        struct G: Codable { var id: UUID; var name: String; var kind: TabGroup.Kind; var collapsed: Bool; var userNamed: Bool; var color: Int; var symbol: String? }
        var tabs: [T]; var groups: [G]; var selected: UUID?
        var profile: UUID? = nil
    }

    /// ~/Library/Application Support/2d.explofari (migrated from the old "Halo" folder once).
    static let supportDirectory: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let dir = base.appending(path: "2d.explofari")
        let old = base.appending(path: "Halo")
        if !fm.fileExists(atPath: dir.path), fm.fileExists(atPath: old.path) { try? fm.moveItem(at: old, to: dir) }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static var sessionURL: URL { supportDirectory.appending(path: "session.json") }

    /// Each profile's tabs are saved separately. The first profile takes over the original
    /// session file from before profiles existed.
    static func sessionURL(for profile: UUID) -> URL {
        let dir = supportDirectory.appending(path: "sessions")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: profile.uuidString + ".json")
        if !FileManager.default.fileExists(atPath: url.path),
           ProfileManager.shared.profiles.first?.id == profile,
           FileManager.default.fileExists(atPath: sessionURL.path) {
            try? FileManager.default.moveItem(at: sessionURL, to: url)
        }
        return url
    }

    /// Called when this store's window closes, so another window can take over the profile.
    func releaseSession() {
        if ownsSession, let p = profileID { Self.ownedProfiles.remove(p); ownsSession = false }
    }

    var snapshot: Snapshot {
        Snapshot(
            tabs: tabs.map(Snapshot.T.init),
            groups: groups.map { .init(id: $0.id, name: $0.name, kind: $0.kind, collapsed: $0.isCollapsed, userNamed: $0.userNamed, color: $0.colorIndex, symbol: $0.symbol) },
            selected: selectedID, profile: profileID)
    }

    func scheduleSave() {
        guard !isPrivate, !restoring, ownsSession else { return }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.saveNow()
        }
    }

    func saveNow() {
        guard !isPrivate, ownsSession, let p = profileID else { return }
        if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: Self.sessionURL(for: p), options: .atomic) }
    }

    private func apply(_ snap: Snapshot) {
        restoring = true
        defer { restoring = false }
        groups = snap.groups.map {
            let g = TabGroup(id: $0.id, name: $0.name, kind: $0.kind, colorIndex: $0.color)
            g.isCollapsed = $0.collapsed; g.userNamed = $0.userNamed; g.symbol = $0.symbol
            return g
        }
        // Restored tabs stay asleep (no web view) until selected — keeps launch light.
        tabs = snap.tabs.map {
            let t = BrowserTab(id: $0.id, url: $0.url, title: $0.title, isPinned: $0.pinned, parentID: $0.parent, groupID: $0.group)
            t.pinnedURL = $0.pinnedURL
            t.customTitle = $0.custom
            t.neverSleep = $0.noSleep ?? false
            if let d = $0.icon, let img = NSImage(data: d) { t.favicon = img }
            else if let host = $0.url?.host(), let ico = URL(string: "https://\(host)/favicon.ico") {
                Task { [weak t] in
                    if let img = await FaviconCache.shared.icon(for: ico, privateMode: false) { t?.favicon = img; t?.store?.scheduleSave() }
                }
            }
            if let c = $0.color, c.count == 3 { t.pageColor = NSColor(srgbRed: c[0], green: c[1], blue: c[2], alpha: 1) } // re-checked when the page loads
            t.store = self
            return t
        }
        // Flatten older multi-level nesting: every child hangs directly off its mother tab.
        for t in tabs where t.parentID != nil {
            let root = motherTab(of: t)
            t.parentID = root.id == t.id ? nil : root.id
        }
        if let sel = snap.selected.flatMap(tab) ?? tabs.last { select(sel) }
    }
}

// MARK: - Web Extension window bridge

extension BrowserStore: WKWebExtensionWindow {
    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { visualOrder }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { selectedTab }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .normal }
    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState { .normal }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { isPrivate }
    func frame(for context: WKWebExtensionContext) -> CGRect { window?.frame ?? .null }
    func focus(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        window?.makeKeyAndOrderFront(nil); completionHandler(nil)
    }
    func close(for context: WKWebExtensionContext, completionHandler: @escaping (Error?) -> Void) {
        window?.performClose(nil); completionHandler(nil)
    }
}

import SwiftUI
