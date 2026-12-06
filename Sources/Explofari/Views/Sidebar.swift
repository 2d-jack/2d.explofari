import AppKit
import SwiftUI

// MARK: - Vertical layout

struct Sidebar: View {
    @Bindable var store: BrowserStore
    @Environment(\.openWindow) private var openWindow
    @Namespace private var ns

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Traffic lights get the title-bar row to themselves; the profile sits on its own row below.
            HStack(spacing: 6) {
                Spacer()
                DownloadsButton()
            }
            .frame(height: ChromeMetrics.titleBarHeight)
            ProfileSwitcher(store: store)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.leading, 4)
                .padding(.top, -10)
            ZStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 10) {
                    if !store.pinnedTabs.isEmpty { PinnedGrid(store: store, ns: ns) }
                    if let notes = store.notesTab {
                        NotesTabRow(store: store, tab: notes, ns: ns)
                            .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.6, anchor: .leading)),
                                                    removal: .opacity.combined(with: .scale(scale: 0.6, anchor: .bottomLeading))))
                    }

                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(store.sidebarItems(includeInternal: false)) { item in
                                switch item {
                                case .group(let g):
                                    FolderSection(store: store, group: g, ns: ns)
                                case .tab(let tab, let depth):
                                    TabRow(store: store, tab: tab, depth: depth, ns: ns)
                                        .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .opacity.combined(with: .scale(scale: 0.95))))
                                }
                            }
                            NewTabRow { store.openNewTab() }
                        }
                        .padding(.bottom, 12)
                        .animation(Motion.snappy, value: store.tabs.map(\.id))
                        .animation(Motion.snappy, value: store.groups.map(\.id))
                    }
                    .scrollIndicators(.never)
                    .dropDestination(for: String.self) { ids, _ in
                        drop(ids, into: nil); return true
                    }
                }
                .id(store.id)
                .transition(ProfileTransition.tabs)
            }
            .frame(maxHeight: .infinity, alignment: .top)

            BottomBar(store: store, ns: ns, openSettings: { openWindow(id: "settings") })
        }
        .padding(.horizontal, 9)
        .padding(.bottom, 8)
    }

    private func drop(_ ids: [String], into group: TabGroup?) {
        for id in ids { if let t = UUID(uuidString: id).flatMap(store.tab) { store.move(t, to: group) } }
    }
}

struct NewTabRow: View {
    let action: () -> Void
    @StateVar private var hover = false
    var body: some View {
        Button(action: action) {
            HStack(spacing: 9) {
                Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).frame(width: 16)
                Text("New Tab").font(.system(size: 13))
                Spacer()
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 8).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(hover ? 0.07 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
    }
}

/// Arc / Zen-style pinned tabs: a grid of favicon tiles at the top of the sidebar.
struct PinnedGrid: View {
    @Bindable var store: BrowserStore
    let ns: Namespace.ID

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 7), count: 3), spacing: 7) {
            ForEach(store.pinnedTabs) { tab in
                PinnedTile(store: store, tab: tab)
            }
        }
        .dropDestination(for: String.self) { ids, _ in
            for id in ids { if let t = UUID(uuidString: id).flatMap(store.tab), !t.isPinned { store.togglePin(t) } }
            return true
        }
        .animation(Motion.snappy, value: store.pinnedTabs.map(\.id))
    }
}

struct PinnedTile: View {
    @Bindable var store: BrowserStore
    let tab: BrowserTab
    @StateVar private var hover = false
    @Environment(\.colorScheme) private var scheme
    var selected: Bool { store.selectedID == tab.id }

    /// Outline colours: the favicon's own colours (Dia-style), else the site colour, else brand red.
    private var ring: [Color] {
        let p = tab.faviconPalette.map { Color(nsColor: $0) }
        if p.count >= 2 { return p + [p[0]] }
        let c = p.first ?? tab.pageColor.map { Color(nsColor: $0) } ?? Brand.red
        return [c, c.opacity(0.55), c]
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        Button { store.select(tab) } label: {
            Favicon(tab: tab, size: 19)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .background(shape.fill(.primary.opacity(hover ? 0.12 : 0.075)))
        .background {
            if selected {
                shape.fill((ring.first ?? Brand.red).opacity(scheme == .dark ? 0.22 : 0.16))
            }
        }
        .overlay {
            if selected {
                shape.strokeBorder(AngularGradient(colors: ring, center: .center), lineWidth: 1.6)
                    .shadow(color: (ring.first ?? Brand.red).opacity(0.55), radius: 4)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(Motion.snappy, value: selected)
        .onHover { h in withAnimation(Motion.scaled(.easeOut(duration: 0.15))) { hover = h } }
        .help(tab.displayTitle)
        .draggable(tab.id.uuidString)
        .contextMenu { TabContextMenu(store: store, tab: tab) }
    }
}

/// A tab in the sidebar list. `depth` indents child tabs under their mother tab.
struct TabRow: View {
    @Bindable var store: BrowserStore
    let tab: BrowserTab
    var depth: Int = 0
    let ns: Namespace.ID
    @StateVar private var hover = false
    @Environment(\.colorScheme) private var scheme

    var selected: Bool { store.selectedID == tab.id }
    private var tabTint: Color? { Settings.shared.matchPageColor ? Theme.tab(tab.pageColor, scheme) : nil }

    var body: some View {
        HStack(spacing: 8) {
            if depth > 0 {
                Image(systemName: "arrow.turn.down.right")
                    .font(.system(size: 9, weight: .semibold)).foregroundStyle(.tertiary)
                    .frame(width: 10)
            }
            ZStack {
                Favicon(tab: tab)
                if tab.isLoading { ProgressView().controlSize(.mini).scaleEffect(0.8).offset(x: 9, y: 8) }
            }
            if store.renamingTabID == tab.id {
                TabNameEditor(store: store, tab: tab)
            } else {
                Text(tab.displayTitle)
                    .font(.system(size: 13, weight: selected ? .medium : .regular))
                    .lineLimit(1)
                    .foregroundStyle(tab.isHibernated && !selected ? .secondary : .primary)
                    .contentTransition(.interpolate)
            }
            Spacer(minLength: 0)
            if tab.neverSleep && !(hover || selected) {
                Image(systemName: "bolt.fill").font(.system(size: 8)).foregroundStyle(.tertiary).help("Never sleeps")
            }
            if hover || selected {
                Button { Haptics.play(.closeTab); withAnimation(Motion.snappy) { store.close(tab) } } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18)
                        .background(Circle().fill(.primary.opacity(0.08)))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .transition(.opacity.combined(with: .scale))
            }
        }
        .padding(.leading, 8 + CGFloat(depth) * 14)
        .padding(.trailing, 6)
        .frame(height: 32)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(tabTint?.opacity(scheme == .dark ? 0.75 : 0.9) ?? Color.primary.opacity(0.1))
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(.primary.opacity(0.08)))
                    .shadow(color: .black.opacity(scheme == .dark ? 0.25 : 0.08), radius: 2, y: 1)
                    .matchedGeometryEffect(id: "selection", in: ns)
                    .animation(Motion.scaled(.easeInOut(duration: 0.4)), value: tab.pageColor)
            } else if hover {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.07))
            }
        }
        .intelligenceGlow(tab.isRenaming)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(Motion.snappy) { store.select(tab) } }
        .onHover { h in withAnimation(Motion.scaled(.easeOut(duration: 0.12))) { hover = h } }
        .draggable(tab.id.uuidString) { Label(tab.displayTitle, systemImage: "globe").padding(6) }
        .contextMenu { TabContextMenu(store: store, tab: tab) }
        .help(tab.url?.absoluteString ?? "")
    }
}

/// A folder: collapsible, AI-named, holds normal or nested link tabs.
struct FolderSection: View {
    @Bindable var store: BrowserStore
    @Bindable var group: TabGroup
    let ns: Namespace.ID
    @StateVar private var editing = false
    @StateVar private var draft = ""
    @StateVar private var hover = false
    @StateVar private var targeted = false
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            header
            if !group.isCollapsed {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(store.tree(store.tabs(in: group)), id: \.tab.id) { item in
                        TabRow(store: store, tab: item.tab, depth: item.depth, ns: ns)
                    }
                }
                .padding(.leading, 10)
                .overlay(alignment: .leading) {
                    Capsule().fill(group.color.opacity(0.55)).frame(width: 2).padding(.vertical, 4).padding(.leading, 3)
                }
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
        }
        .padding(.vertical, 2)
        .background(RoundedRectangle(cornerRadius: 10).fill(targeted ? group.color.opacity(0.15) : .clear))
        .dropDestination(for: String.self) { ids, _ in
            for id in ids { if let t = UUID(uuidString: id).flatMap(store.tab) { store.move(t, to: group) } }
            return true
        } isTargeted: { targeted = $0 }
    }

    private var header: some View {
        HStack(spacing: 7) {
            // Left side toggles collapse; the ⋯ menu on the right is separate so it can open.
            HStack(spacing: 7) {
                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .bold))
                    .rotationEffect(.degrees(group.isCollapsed ? 0 : 90))
                    .foregroundStyle(.secondary)
                    .frame(width: 10)
                Image(systemName: group.displaySymbol)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(group.color)
                    .frame(width: 16)
                    .contentTransition(.symbolEffect(.replace))
                if editing {
                    TextField("Folder name", text: $draft)
                        .textFieldStyle(.plain).font(.system(size: 12, weight: .semibold))
                        .focused($nameFocused)
                        .onSubmit { store.rename(group, to: draft); editing = false }
                        .onExitCommand { editing = false }
                        .onAppear { nameFocused = true }
                } else {
                    Text(group.name)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                        .contentTransition(.interpolate)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { draft = group.name; editing = true }
            .onTapGesture { withAnimation(Motion.snappy) { group.isCollapsed.toggle() } }

            ZStack {
                Text("\(store.tabs(in: group).count)").font(.system(size: 10, weight: .medium)).foregroundStyle(.tertiary)
                    .opacity(hover ? 0 : 1)
                Menu { folderMenu } label: {
                    Image(systemName: "ellipsis").font(.system(size: 12, weight: .semibold))
                        .frame(width: 22, height: 22).contentShape(Rectangle())
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .opacity(hover ? 1 : 0)
                .allowsHitTesting(hover)
            }
            .frame(width: 22)
        }
        .padding(.leading, 8).padding(.trailing, 4)
        .frame(height: 28)
        .background(RoundedRectangle(cornerRadius: 8).fill(.primary.opacity(hover ? 0.06 : 0)))
        .intelligenceGlow(group.isRenaming, cornerRadius: 8)
        .onHover { hover = $0 }
        .contextMenu { folderMenu }
        .animation(Motion.smooth, value: group.name)
    }

    @ViewBuilder private var folderMenu: some View {
        Button("Rename…") { draft = group.name; editing = true }
        Button("Rename with Apple Intelligence") { store.smartRename(group) }
        Button(group.isCollapsed ? "Expand" : "Collapse") { withAnimation(Motion.snappy) { group.isCollapsed.toggle() } }
        Menu("Color") {
            ForEach(0..<TabGroup.palette.count, id: \.self) { i in Button(["Blue", "Purple", "Pink", "Orange", "Green", "Teal", "Indigo", "Mint", "Red", "Yellow"][i]) { group.colorIndex = i } }
        }
        Divider()
        MoveToProfileMenu(store: store, title: "Move Folder to Profile") { store.send(group, to: $0) }
        Button("Ungroup Tabs") { store.ungroup(group) }
        Button("Close All Tabs in Folder", role: .destructive) { store.closeGroup(group) }
    }
}

/// "Move to Profile ▸" listing only the profiles that use this profile's Share (moving a tab
/// to a profile with a different Share would mean different logins, so it isn't offered).
struct MoveToProfileMenu: View {
    let store: BrowserStore
    let title: String
    let action: (BrowserStore) -> Void

    var body: some View {
        let targets = store.siblingStores()
        if !targets.isEmpty {
            Menu(title) {
                ForEach(targets) { s in
                    Button("\(s.profile?.emoji ?? "")  \(s.profile?.name ?? "Profile")") { action(s) }
                }
            }
        }
    }
}

struct TabContextMenu: View {
    let store: BrowserStore
    let tab: BrowserTab

    var body: some View {
        Button(tab.isPinned ? "Unpin Tab" : "Pin Tab") { store.togglePin(tab) }
        if tab.isPinned, let home = tab.pinnedURL, home != tab.url {
            Button("Go Back to Pinned Page") { tab.load(home) }
        }
        Button("Rename…") {
            if Settings.shared.tabLayout == .vertical { store.renamingTabID = tab.id }
            else if let n = promptName("Rename Tab", current: tab.displayTitle) { store.renameTab(tab, to: n) }
        }
        Button("Rename with Apple Intelligence") { store.smartRenameTab(tab) }
        if tab.customTitle != nil { Button("Use Page Title") { store.renameTab(tab, to: "") } }
        Divider()
        Button("Duplicate Tab") { store.duplicate(tab) }
        Button("Copy Link") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(tab.url?.absoluteString ?? "", forType: .string)
        }
        Divider()
        Menu("Move to Folder") {
            Button("New Folder") { store.newFolder(with: [tab]) }
            if !store.groups.isEmpty { Divider() }
            ForEach(store.groups) { g in Button(g.name) { store.move(tab, to: g) } }
        }
        if tab.groupID != nil { Button("Remove from Folder") { store.move(tab, to: nil) } }
        MoveToProfileMenu(store: store, title: "Move Tab to Profile") { store.send(tab, to: $0) }
        if tab.url != nil, !tab.isInternal {
            Toggle("Never Sleep This Tab", isOn: Binding(get: { tab.neverSleep }, set: { tab.neverSleep = $0; store.scheduleSave() }))
        }
        if !tab.isHibernated && tab.url != nil && !tab.neverSleep {
            Button("Sleep Tab (free memory)") { if store.selectedID == tab.id { store.sleepSelected() } else { tab.hibernate() } }
        } else if tab.isHibernated && tab.url != nil {
            Button("Wake Tab") { tab.wake() }
        }
        Divider()
        Button("Close Tab") { store.close(tab) }
        let kids = store.tabs.filter { $0.parentID == tab.id }
        if !kids.isEmpty { Button("Close \(kids.count) Linked Tab\(kids.count == 1 ? "" : "s")") { kids.forEach(store.close) } }
    }
}

struct BottomBar: View {
    @Bindable var store: BrowserStore
    let ns: Namespace.ID
    let openSettings: () -> Void
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        HStack(spacing: 2) {
            Spacer()
            ProfileDots()
            Spacer()
            IconButton(symbol: store.isOrganizing ? "sparkles" : "wand.and.sparkles", help: "Organize tabs into folders (⌃⌘O)") {
                Task { await store.organize() }
            }
            .symbolEffect(.pulse, options: .repeating, isActive: store.isOrganizing)
            if store.notesTab == nil {
                // The same icon flies up into the sidebar when Notes opens (and back when it closes).
                Button { store.openNotes() } label: {
                    NotesGlyph().matchedGeometryEffect(id: "notes-icon", in: ns).frame(width: 28, height: 28).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Notes (⇧⌘O) · ⌘N saves this page to a note")
            }
            IconButton(symbol: "gauge.with.dots.needle.33percent", help: "Task manager (⌘.)") { openWindow(id: "tasks") }
            IconButton(symbol: "gearshape", help: "Settings", action: openSettings)
        }
        .foregroundStyle(.secondary)
    }
}

/// Recent downloads (sidebar top-right, like Dia).
struct DownloadsButton: View {
    private let dl = DownloadManager.shared
    var body: some View {
        Menu {
            if dl.items.isEmpty { Text("No downloads yet") }
            ForEach(dl.items.prefix(8)) { item in
                Button((item.failed ? "⚠︎ " : item.done ? "" : "↓ ") + item.name) {
                    if let u = item.url { NSWorkspace.shared.activateFileViewerSelecting([u]) }
                }
            }
            Divider()
            Button("Open Downloads Folder") {
                NSWorkspace.shared.open(FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0])
            }
        } label: {
            Image(systemName: "arrow.down.circle").font(.system(size: 15)).foregroundStyle(.secondary).frame(width: 28, height: 28)
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help("Downloads")
    }
}

// MARK: - Horizontal layout

struct TabStrip: View {
    @Bindable var store: BrowserStore
    let ns: Namespace.ID

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 4) {
                ForEach(store.pinnedTabs) { tab in
                    Button { store.select(tab) } label: { Favicon(tab: tab, size: 16).frame(width: 34, height: 30) }
                        .buttonStyle(.plain)
                        .glassEffect(store.selectedID == tab.id ? .regular.tint(.accentColor.opacity(0.25)) : .regular,
                                     in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        .contextMenu { TabContextMenu(store: store, tab: tab) }
                        .help(tab.displayTitle)
                }
                if !store.pinnedTabs.isEmpty { Divider().frame(height: 18).padding(.horizontal, 3) }
                ForEach(store.sidebarItems()) { item in
                    switch item {
                    case .group(let g):
                        GroupChip(store: store, group: g)
                        if !g.isCollapsed {
                            ForEach(store.tree(store.tabs(in: g)), id: \.tab.id) { sub in
                                HTab(store: store, tab: sub.tab, accent: g.color, nested: sub.depth > 0, ns: ns)
                            }
                        }
                    case .tab(let tab, let depth):
                        HTab(store: store, tab: tab, accent: nil, nested: depth > 0, ns: ns)
                    }
                }
                IconButton(symbol: "plus", help: "New tab (⌘T)") { store.openNewTab() }
            }
            .padding(.vertical, 1)
            .animation(Motion.snappy, value: store.tabs.map(\.id))
            .animation(Motion.snappy, value: store.groups.map(\.isCollapsed))
        }
        .scrollIndicators(.never)
        .frame(height: 32)
    }
}

struct GroupChip: View {
    @Bindable var store: BrowserStore
    @Bindable var group: TabGroup

    var body: some View {
        // A Button, not a tap gesture: tap gestures don't fire in the title-bar strip.
        Button { withAnimation(Motion.snappy) { group.isCollapsed.toggle() } } label: {
            HStack(spacing: 5) {
                Image(systemName: group.displaySymbol).font(.system(size: 10))
                Text(group.name).font(.system(size: 11, weight: .semibold)).lineLimit(1).contentTransition(.interpolate)
                if group.isCollapsed { Text("\(store.tabs(in: group).count)").font(.system(size: 10)).opacity(0.7) }
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 9).frame(height: 24)
            .background(Capsule().fill(group.color.gradient))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .intelligenceGlow(group.isRenaming, cornerRadius: 12)
        .contextMenu {
            Button("Rename…") { if let n = promptName("Rename Folder", current: group.name) { store.rename(group, to: n) } }
            Button("Rename with Apple Intelligence") { store.smartRename(group) }
            Button(group.isCollapsed ? "Expand" : "Collapse") { withAnimation(Motion.snappy) { group.isCollapsed.toggle() } }
            Divider()
            MoveToProfileMenu(store: store, title: "Move Folder to Profile") { store.send(group, to: $0) }
            Button("Ungroup Tabs") { store.ungroup(group) }
            Button("Close All Tabs in Folder", role: .destructive) { store.closeGroup(group) }
        }
        .dropDestination(for: String.self) { ids, _ in
            for id in ids { if let t = UUID(uuidString: id).flatMap(store.tab) { store.move(t, to: group) } }
            return true
        }
        .animation(Motion.smooth, value: group.name)
    }
}

struct HTab: View {
    @Bindable var store: BrowserStore
    let tab: BrowserTab
    let accent: Color?
    let nested: Bool
    let ns: Namespace.ID
    @StateVar private var hover = false
    @Environment(\.colorScheme) private var scheme
    var selected: Bool { store.selectedID == tab.id }
    private var tabTint: Color? { Settings.shared.matchPageColor ? Theme.tab(tab.pageColor, scheme) : nil }

    var body: some View {
        HStack(spacing: 6) {
            if nested { Image(systemName: "arrow.turn.down.right").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary) }
            Favicon(tab: tab, size: 14)
            Text(tab.displayTitle).font(.system(size: 12, weight: selected ? .medium : .regular)).lineLimit(1)
            Spacer(minLength: 0)
            if hover || selected {
                Button { withAnimation(Motion.snappy) { store.close(tab) } } label: {
                    Image(systemName: "xmark").font(.system(size: 8, weight: .bold)).frame(width: 16, height: 16)
                }.buttonStyle(.plain).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 9)
        .frame(minWidth: 110, idealWidth: 190, maxWidth: 210, minHeight: 30, maxHeight: 30)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.clear)
                    .glassEffect(.regular.tint(tabTint?.opacity(0.9)).interactive(), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .matchedGeometryEffect(id: "hselection", in: ns)
            } else if hover {
                RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.primary.opacity(0.07))
            }
        }
        .overlay(alignment: .bottom) {
            if let accent { Capsule().fill(accent).frame(height: 2).padding(.horizontal, 10) }
        }
        .intelligenceGlow(tab.isRenaming)
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(Motion.snappy) { store.select(tab) } }
        .onHover { h in withAnimation(Motion.scaled(.easeOut(duration: 0.12))) { hover = h } }
        .draggable(tab.id.uuidString)
        .contextMenu { TabContextMenu(store: store, tab: tab) }
        .help(tab.displayTitle)
    }
}

/// Inline tab-name editor (Rename… in the tab's right-click menu). Empty = back to the page title.
struct TabNameEditor: View {
    @Bindable var store: BrowserStore
    let tab: BrowserTab
    @StateVar private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField("Tab name", text: $draft)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .medium))
            .focused($focused)
            .onSubmit { store.renameTab(tab, to: draft); store.renamingTabID = nil }
            .onExitCommand { store.renamingTabID = nil }
            .onChange(of: focused) { if !focused { store.renamingTabID = nil } }
            .onAppear { draft = tab.displayTitle; DispatchQueue.main.async { focused = true } }
    }
}

/// The note icon shared by the bottom bar and the Notes tab (matched geometry moves it between them).
struct NotesGlyph: View {
    var body: some View {
        Image(systemName: "note.text")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(Brand.red)
            .frame(width: 18, height: 18)
    }
}

/// Notes docked in the sidebar as a tab while it's open.
struct NotesTabRow: View {
    @Bindable var store: BrowserStore
    let tab: BrowserTab
    let ns: Namespace.ID
    @StateVar private var hover = false
    @Environment(\.colorScheme) private var scheme
    private var selected: Bool { store.selectedID == tab.id }

    var body: some View {
        HStack(spacing: 8) {
            NotesGlyph().matchedGeometryEffect(id: "notes-icon", in: ns)
            Text("Notes").font(.system(size: 13, weight: selected ? .semibold : .medium))
            Text("\(NotesStore.shared.notes.count)").font(.system(size: 11, weight: .medium)).foregroundStyle(.tertiary)
            Spacer(minLength: 0)
            if hover || selected {
                Button { store.closeNotes() } label: {
                    Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).frame(width: 18, height: 18)
                        .background(Circle().fill(.primary.opacity(0.08)))
                }
                .buttonStyle(.plain).foregroundStyle(.secondary)
                .help("Close Notes (⌘W)")
            }
        }
        .padding(.horizontal, 8).frame(height: 34)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(.clear)
                .glassEffect(selected ? .regular.tint(Brand.red.opacity(scheme == .dark ? 0.22 : 0.12)).interactive() : .regular.interactive(),
                             in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .contentShape(Rectangle())
        .onTapGesture { withAnimation(Motion.snappy) { store.select(tab) } }
        .onHover { hover = $0 }
    }
}

// MARK: - Profiles

/// Profile name next to the traffic lights (like Dia's space name). Click to switch or add.
struct ProfileSwitcher: View {
    let store: BrowserStore
    @Environment(WindowModel.self) private var model: WindowModel?
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        if store.isPrivate {
            Label(store.isAnonymous ? "Anonymous" : "Private", systemImage: store.isAnonymous ? "theatermasks.fill" : "eyeglasses")
                .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(.purple)
        } else if let model, let p = store.profile {
            Menu {
                ForEach(Array(model.stores.enumerated()), id: \.element.id) { i, s in
                    if let sp = s.profile {
                        Button { model.select(i) } label: {
                            Text("\(sp.emoji)  \(sp.name)" + (i == model.index ? "  ✓" : ""))
                        }
                    }
                }
                Divider()
                Text("⌥← ⌥→ or swipe the sidebar to switch")
                Button("New Profile…") { openWindow(id: "settings"); Settings.shared.settingsPane = "Profiles" }
                Button("Manage Profiles & Shares…") { openWindow(id: "settings"); Settings.shared.settingsPane = "Profiles" }
            } label: {
                HStack(spacing: 5) {
                    Text(p.emoji).font(.system(size: 13))
                    Text(p.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.tertiary)
                }
.contentTransition(.interpolate)
                .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help("Profile: \(p.name) · share: \(ProfileManager.shared.share(p.shareID)?.name ?? "")")
        }
    }
}

/// One dot per profile at the bottom of the sidebar (Arc-style); the current one is wider.
struct ProfileDots: View {
    @Environment(WindowModel.self) private var model: WindowModel?

    var body: some View {
        if let model, model.stores.count > 1 {
            HStack(spacing: 5) {
                ForEach(Array(model.stores.enumerated()), id: \.element.id) { i, s in
                    let color = s.profile?.color ?? .secondary
                    Capsule()
                        .fill(i == model.index ? color : Color.primary.opacity(0.25))
                        .frame(width: i == model.index ? 14 : 6, height: 6)
                        .contentShape(Rectangle().inset(by: -4))
                        .onTapGesture { model.select(i) }
                        .help(s.profile.map { "\($0.emoji) \($0.name)" } ?? "")
                }
            }
            .animation(Motion.snappy, value: model.index)
        }
    }
}
