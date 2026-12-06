import AppKit
import SwiftUI

// MARK: - History (⌘H)

struct HistoryView: View {
    @Bindable var store: BrowserStore
    @Environment(\.dismiss) private var dismiss
    @StateVar private var query = ""
    @StateVar private var tick = 0

    private var days: [(String, [HistoryStore.Entry])] {
        _ = tick
        let q = query.lowercased()
        let list = store.history.entries
            .filter { q.isEmpty || $0.title.lowercased().contains(q) || $0.url.absoluteString.lowercased().contains(q) }
            .sorted { $0.last > $1.last }
        let groups = Dictionary(grouping: list) { Calendar.current.startOfDay(for: $0.last) }
        return groups.keys.sorted(by: >).map { day in
            let label = Calendar.current.isDateInToday(day) ? "Today" : Calendar.current.isDateInYesterday(day) ? "Yesterday"
                : day.formatted(date: .complete, time: .omitted)
            return (label, groups[day]!)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("History").font(.title2.weight(.bold))
                Spacer()
                Button("Clear History…", role: .destructive) {
                    let a = NSAlert(); a.messageText = "Clear all browsing history?"; a.informativeText = "This can’t be undone."
                    a.addButton(withTitle: "Clear"); a.addButton(withTitle: "Cancel")
                    if a.runModal() == .alertFirstButtonReturn { store.history.clear(); tick += 1 }
                }
                IconButton(symbol: "xmark", help: "Close") { dismiss() }
            }
            .padding([.horizontal, .top], 18)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search history", text: $query).textFieldStyle(.plain)
            }
            .padding(.horizontal, 12).frame(height: 34)
            .glassEffect(.regular, in: Capsule())
            .padding(14)
            List {
                ForEach(days, id: \.0) { day, entries in
                    Section(day) {
                        ForEach(entries, id: \.url) { e in
                            HStack(spacing: 10) {
                                Text(e.last.formatted(date: .omitted, time: .shortened)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                    .frame(width: 62, alignment: .leading)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(e.title.isEmpty ? e.url.host() ?? "" : e.title).lineLimit(1)
                                    Text(e.url.absoluteString).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                Button { store.history.remove(e); tick += 1 } label: { Image(systemName: "trash") }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Remove from history")
                            }
                            .contentShape(Rectangle())
                            .onTapGesture { store.newTab(url: e.url); dismiss() }
                        }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .overlay { if days.isEmpty { ContentUnavailableView("No history", systemImage: "clock") } }
        }
        .frame(width: 720, height: 560)
    }
}

// MARK: - Shortcuts (⌘/)

struct Shortcut: Identifiable {
    var id: String { title }
    let keys: String
    let title: String
}

enum Shortcuts {
    static let all: [(String, [Shortcut])] = [
        ("Tabs", [
            .init(keys: "⌘T", title: "New tab"), .init(keys: "⌥⌘T", title: "New tab in folder"),
            .init(keys: "⇧⌘T", title: "Reopen last closed tab or window"), .init(keys: "⌘W", title: "Close tab"),
            .init(keys: "⌘B", title: "Put tab to sleep"), .init(keys: "⇧⌘D", title: "Pin / unpin tab"),
            .init(keys: "⌃⌘O", title: "Organize tabs into folders"), .init(keys: "⌘1 … ⌘9", title: "Go to tab"),
            .init(keys: "⌃⇥ / ⌃⇧⇥", title: "Next / previous tab"),
        ]),
        ("Page", [
            .init(keys: "⌘R", title: "Reload"), .init(keys: "⇧⌘R", title: "Force reload"),
            .init(keys: "⌘+ / ⌘−", title: "Zoom in / out"), .init(keys: "⌘0", title: "Actual size"),
            .init(keys: "⌘F", title: "Find in page"), .init(keys: "⇧⌘C", title: "Copy URL"),
            .init(keys: "⌘L", title: "Focus the link bar"), .init(keys: "⌘[ / ⌘]", title: "Back / forward"),
        ]),
        ("Windows & panels", [
            .init(keys: "⌥⌘N", title: "New window"), .init(keys: "⌥⇧⌘N", title: "New private window"),
            .init(keys: "⌘N", title: "Save page to a note"), .init(keys: "⇧⌘N", title: "Save page as a new AI note"),
            .init(keys: "⇧⌘O", title: "Open Notes"), .init(keys: "⌘S", title: "Show / hide sidebar"),
            .init(keys: "⌥⌘,", title: "Switch between sidebar and top tab bar"), .init(keys: "⌘A", title: "Open chat"),
            .init(keys: "⇧⌘A", title: "Open chat with this page attached"), .init(keys: "⌘H", title: "History"),
            .init(keys: "⌘.", title: "Task manager"), .init(keys: "⌘/", title: "Show shortcuts"),
            .init(keys: "⌘,", title: "Settings"),
        ]),
    ]
}

struct ShortcutsView: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Keyboard Shortcuts").font(.title2.weight(.bold))
                Spacer()
                IconButton(symbol: "xmark", help: "Close") { dismiss() }
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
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
                                .padding(.vertical, 2)
                                if s.id != items.last?.id { Divider() }
                            }
                        }
                    }
                }
            }
        }
        .padding(20)
        .frame(width: 560, height: 620)
    }
}

// MARK: - Task manager (⌘.)

struct TaskManagerView: View {
    struct Row: Identifiable {
        let id: String
        let title: String
        let detail: String
        let pid: pid_t?
        let memory: Double?
        let cpu: Double?
        let tab: BrowserTab?
        let isSleeping: Bool
    }

    @StateVar private var rows: [Row] = []
    @StateVar private var sampler = ProcessSampler()
    @StateVar private var sort = SortKey.memory
    enum SortKey: String, CaseIterable { case memory = "Memory", cpu = "CPU", name = "Name" }

    private let timer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Task Manager").font(.title2.weight(.bold))
                    Text(summary).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Sort", selection: $sort) { ForEach(SortKey.allCases, id: \.self) { Text($0.rawValue) } }
                    .pickerStyle(.segmented).frame(width: 220)
                Button("Sleep All Background Tabs") {
                    AppState.shared.stores.forEach { $0.hibernateIdleTabs(olderThan: 0, force: true) }
                    refresh()
                }
            }
            .padding(16)
            Table(sorted) {
                TableColumn("Tab") { r in
                    HStack(spacing: 8) {
                        if let t = r.tab { Favicon(tab: t) } else { Image(systemName: "macwindow").foregroundStyle(Brand.red) }
                        VStack(alignment: .leading, spacing: 0) {
                            Text(r.title).lineLimit(1)
                            Text(r.detail).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .opacity(r.isSleeping ? 0.55 : 1)
                }
                .width(min: 240, ideal: 340)
                TableColumn("Memory") { r in
                    Text(r.memory.map { String(format: "%.0f MB", $0) } ?? "—").monospacedDigit()
                        .foregroundStyle((r.memory ?? 0) > 800 ? Brand.red : .primary)
                }.width(90)
                TableColumn("CPU") { r in
                    Text(r.cpu.map { String(format: "%.1f %%", $0) } ?? "—").monospacedDigit()
                        .foregroundStyle((r.cpu ?? 0) > 50 ? Brand.red : .primary)
                }.width(70)
                TableColumn("Process") { r in Text(r.pid.map(String.init) ?? "—").monospacedDigit().foregroundStyle(.secondary) }.width(64)
                TableColumn("") { r in
                    if let t = r.tab {
                        HStack(spacing: 6) {
                            if r.isSleeping {
                                Button("Wake") { t.wake(); refresh() }
                            } else {
                                Button("Sleep") {
                                    if t.store?.selectedID == t.id { t.store?.sleepSelected() } else { t.hibernate() }
                                    refresh()
                                }
                            }
                            Button("Close") { t.store?.close(t); refresh() }
                        }
                        .controlSize(.small)
                    }
                }.width(130)
            }
        }
        .frame(minWidth: 760, minHeight: 420)
        .onAppear(perform: refresh)
        .onReceive(timer) { _ in refresh() }
    }

    private var sorted: [Row] {
        let browser = rows.filter { $0.tab == nil }
        let tabs = rows.filter { $0.tab != nil }.sorted {
            switch sort {
            case .memory: ($0.memory ?? -1) > ($1.memory ?? -1)
            case .cpu: ($0.cpu ?? -1) > ($1.cpu ?? -1)
            case .name: $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
        }
        return browser + tabs
    }

    private var summary: String {
        var seen = Set<pid_t>()
        let total = rows.reduce(0.0) { acc, r in
            guard let p = r.pid, seen.insert(p).inserted else { return acc }
            return acc + (r.memory ?? 0)
        }
        let awake = rows.filter { $0.tab != nil && !$0.isSleeping }.count
        let asleep = rows.filter(\.isSleeping).count
        return String(format: "%.0f MB total · %d awake · %d asleep", total, awake, asleep)
    }

    private func refresh() {
        var out: [Row] = []
        let me = getpid()
        let s = sampler.sample(me)
        out.append(Row(id: "browser", title: Brand.appName, detail: "Browser interface", pid: me, memory: s?.memoryMB, cpu: s?.cpu, tab: nil, isSleeping: false))
        var pidCount: [pid_t: Int] = [:]
        let all = AppState.shared.stores.flatMap(\.tabs)
        for t in all { if let p = ProcessSampler.pid(of: t.webView) { pidCount[p, default: 0] += 1 } }
        var sampled: [pid_t: ProcessSampler.Sample] = [:]
        for p in pidCount.keys { sampled[p] = sampler.sample(p) }
        for store in AppState.shared.stores {
            for t in store.tabs where t.url != nil || t.webView != nil {
                let pid = ProcessSampler.pid(of: t.webView)
                let shared = pid.map { (pidCount[$0] ?? 0) > 1 } ?? false
                let smp = pid.flatMap { sampled[$0] }
                let detail = t.isHibernated ? "Asleep · using no memory"
                    : (t.host ?? "New tab") + (store.isPrivate ? " · private" : "") + (shared ? " · shares a process" : "")
                out.append(Row(id: t.id.uuidString, title: t.displayTitle, detail: detail, pid: pid,
                               memory: t.isHibernated ? 0 : smp?.memoryMB, cpu: t.isHibernated ? 0 : smp?.cpu,
                               tab: t, isSleeping: t.isHibernated))
            }
        }
        rows = out
    }
}
