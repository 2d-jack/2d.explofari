import AppKit
import SwiftUI

/// Notes, embedded in the browser as a built-in tab — a minimalist, offline-first Markdown
/// notes app in the spirit of Scratch.
struct NotesView: View {
    @Bindable private var notes = NotesStore.shared
    @StateVar private var query = ""
    @StateVar private var selection: String?

    private var list: [Note] { notes.search(query) }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Text("Notes").font(.system(size: 15, weight: .bold))
                    Spacer()
                    IconButton(symbol: "square.and.pencil", help: "New note") { selection = notes.create(title: "Untitled").id }
                }
                .padding(.leading, 14).padding(.trailing, 8).frame(height: 44)
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary).font(.system(size: 12))
                    TextField("Search notes", text: $query).textFieldStyle(.plain)
                }
                .padding(.horizontal, 10).frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(0.06)))
                .padding(.horizontal, 10).padding(.bottom, 8)
                List(selection: $selection) {
                    let favs = list.filter(\.isFavorite)
                    if !favs.isEmpty && query.isEmpty {
                        Section("Favorites") { ForEach(favs) { NoteRow(note: $0).tag($0.id) } }
                    }
                    Section(query.isEmpty ? "All notes" : "Results") {
                        ForEach(query.isEmpty ? list.filter { !$0.isFavorite } : list) { NoteRow(note: $0).tag($0.id) }
                    }
                }
                .scrollContentBackground(.hidden)
                .overlay {
                    if notes.notes.isEmpty {
                        ContentUnavailableView("No notes yet", systemImage: "note.text",
                                               description: Text("Press ⌘N on any page to clip it, or ✎ to write one."))
                    }
                }
            }
            .frame(width: 270)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .padding(10)
            Group {
                if let id = selection, let note = notes.notes.first(where: { $0.id == id }) {
                    NoteEditor(note: note).id(note.id)
                } else {
                    ContentUnavailableView("Select a note", systemImage: "note.text")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .tint(Brand.red)
        .onAppear { notes.reload(); selection = notes.selectedID ?? selection ?? notes.notes.first?.id }
        .onChange(of: notes.selectedID) { if let id = notes.selectedID { selection = id } }
    }
}

struct NoteRow: View {
    let note: Note
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                if note.isFavorite { Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.yellow) }
                Text(note.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }
            Text(note.snippet.isEmpty ? "No text" : note.snippet).font(.system(size: 11.5)).foregroundStyle(.secondary).lineLimit(2)
            Text(note.modified.formatted(.relative(presentation: .named))).font(.system(size: 10.5)).foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
        .contextMenu {
            Button(note.isFavorite ? "Remove from Favorites" : "Add to Favorites") { NotesStore.shared.toggleFavorite(note) }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([NotesStore.shared.folder.appending(path: note.fileName)]) }
            Divider()
            Button("Move to Trash", role: .destructive) { NotesStore.shared.delete(note) }
        }
    }
}

/// Markdown editor with a rendered preview. Saves automatically as you type.
struct NoteEditor: View {
    let note: Note
    @StateVar private var text = ""
    @StateVar private var preview = false
    @StateVar private var saveTask: Task<Void, Never>?
    @StateVar private var editor = MarkdownEditorController()
    private var notes: NotesStore { NotesStore.shared }

    private var current: Note { notes.notes.first { $0.id == note.id } ?? note }

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if preview {
                    ScrollView { MarkdownPreview(text: text).padding(.horizontal, 36).padding(.top, 76).padding(.bottom, 28) }
                } else {
                    MarkdownEditor(text: $text, controller: editor) { url in
                        AppState.shared.focusedStore?.newTab(url: url)
                    }
                    .padding(.top, 60)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            // Floating Liquid Glass toolbar: formatting on the left, note actions on the right.
            HStack(spacing: 8) {
                GlassEffectContainer(spacing: 6) {
                    HStack(spacing: 2) {
                        fmt("bold", "Bold (⌘B)") { editor.wrap("**") }
                        fmt("italic", "Italic (⌘I)") { editor.wrap("*") }
                        fmt("strikethrough", "Strikethrough") { editor.wrap("~~") }
                        fmt("chevron.left.forwardslash.chevron.right", "Code") { editor.wrap("`", placeholder: "code") }
                        Divider().frame(height: 16).padding(.horizontal, 3)
                        fmtText("H1", "Heading 1") { editor.linePrefix("# ") }
                        fmtText("H2", "Heading 2") { editor.linePrefix("## ") }
                        fmt("list.bullet", "Bulleted list") { editor.linePrefix("- ") }
                        fmt("checklist", "Checklist") { editor.linePrefix("- [ ] ") }
                        fmt("text.quote", "Quote") { editor.linePrefix("> ") }
                        fmt("link", "Link (⌘K)") { editor.link() }
                        fmt("minus", "Divider") { editor.insertBlock("---") }
                    }
                    .padding(.horizontal, 6).frame(height: 34)
                    .glassEffect(.regular, in: Capsule())
                    .opacity(preview ? 0.4 : 1)
                    .disabled(preview)
                }
                Spacer(minLength: 8)
                HStack(spacing: 2) {
                    IconButton(symbol: preview ? "pencil" : "eye", help: preview ? "Edit" : "Reading view") { withAnimation(Motion.snappy) { preview.toggle() } }
                    IconButton(symbol: current.isFavorite ? "star.fill" : "star", help: "Favorite", active: current.isFavorite) { notes.toggleFavorite(note) }
                    IconButton(symbol: "folder", help: "Show in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([notes.folder.appending(path: note.fileName)])
                    }
                }
                .padding(.horizontal, 4).frame(height: 34)
                .glassEffect(.regular, in: Capsule())
            }
            .padding(.horizontal, 14).padding(.top, 10)
        }
        .onAppear { text = notes.text(of: note) }
        .onChange(of: text) {
            saveTask?.cancel()
            let t = text
            saveTask = Task { try? await Task.sleep(for: .milliseconds(500)); if !Task.isCancelled { notes.save(note, text: t) } }
        }
        .onDisappear { notes.save(note, text: text) }
    }
}

/// Small Markdown renderer for notes: headings, bullets (• and -), quotes, images, links, rules.
struct MarkdownPreview: View {
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(text.components(separatedBy: "\n").enumerated()), id: \.offset) { _, raw in
                line(raw)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: 760, alignment: .leading)
    }

    @ViewBuilder private func line(_ raw: String) -> some View {
        let l = raw.trimmingCharacters(in: .whitespaces)
        if l.isEmpty {
            Color.clear.frame(height: 2)
        } else if l.hasPrefix("![") , let path = Self.imagePath(l) {
            NoteImage(path: path)
        } else if l.hasPrefix("### ") {
            Text(inline(String(l.dropFirst(4)))).font(.system(size: 16, weight: .semibold))
        } else if l.hasPrefix("## ") {
            Text(inline(String(l.dropFirst(3)))).font(.system(size: 19, weight: .semibold)).padding(.top, 4)
        } else if l.hasPrefix("# ") {
            Text(inline(String(l.dropFirst(2)))).font(.system(size: 26, weight: .bold)).padding(.bottom, 2)
        } else if l.hasPrefix("• ") || l.hasPrefix("- ") || l.hasPrefix("* ") {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(Brand.red).frame(width: 6, height: 6).offset(y: -2)
                Text(inline(String(l.dropFirst(2)))).font(.system(size: 14))
            }
        } else if l.hasPrefix("> ") {
            Text(inline(String(l.dropFirst(2)))).font(.system(size: 14)).foregroundStyle(.secondary)
                .padding(.leading, 10).overlay(alignment: .leading) { Capsule().fill(.secondary.opacity(0.4)).frame(width: 3) }
        } else if l == "---" || l == "***" {
            Divider()
        } else {
            Text(inline(l)).font(.system(size: 14)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }

    static func imagePath(_ l: String) -> String? {
        guard let open = l.firstIndex(of: "("), let close = l.lastIndex(of: ")"), open < close else { return nil }
        return String(l[l.index(after: open)..<close])
    }
}

struct NoteImage: View {
    let path: String
    var body: some View {
        if let img = NSImage(contentsOf: NotesStore.shared.imageURL(for: path)) {
            Image(nsImage: img).resizable().aspectRatio(contentMode: .fit)
                .frame(maxWidth: 640)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.primary.opacity(0.1)))
                .shadow(color: .black.opacity(0.1), radius: 6, y: 2)
        } else {
            Label(path, systemImage: "photo").font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - ⌘N picker

/// "Save this page to…" — favorites and recent notes first, search for any other, or a new note.
struct NotePicker: View {
    @Bindable var store: BrowserStore
    @StateVar private var query = ""
    @StateVar private var selection = 0
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    enum Choice: Identifiable { case note(Note, String), new
        var id: String { switch self { case .note(let n, let s): s + n.id; case .new: "new" } }
    }

    private var choices: [Choice] {
        let notes = NotesStore.shared
        var out: [Choice] = []
        if query.isEmpty {
            let favs = Array(notes.favoriteNotes.prefix(2))
            out += favs.map { .note($0, "Favorite") }
            out += notes.recent(2, excluding: Set(favs.map(\.id))).map { .note($0, "Recent") }
        } else {
            out += notes.search(query).prefix(6).map { .note($0, "") }
        }
        out.append(.new)
        return out
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.12).ignoresSafeArea().onTapGesture { close() }
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "note.text.badge.plus").font(.system(size: 16)).foregroundStyle(Brand.red)
                    TextField("Save this page to… (search notes)", text: $query)
                        .textFieldStyle(.plain).font(.system(size: 16))
                        .focused($focused)
                        .onSubmit { pick(choices[min(selection, choices.count - 1)]) }
                        .onKeyPress(.downArrow) { selection = min(selection + 1, choices.count - 1); return .handled }
                        .onKeyPress(.upArrow) { selection = max(selection - 1, 0); return .handled }
                        .onKeyPress(.escape) { close(); return .handled }
                        .onChange(of: query) { selection = 0 }
                }
                .padding(.horizontal, 18).frame(height: 54)
                Rectangle().fill(.primary.opacity(0.07)).frame(height: 1)
                VStack(spacing: 2) {
                    ForEach(Array(choices.enumerated()), id: \.element.id) { i, c in
                        row(c, selected: i == selection)
                            .onTapGesture { pick(c) }
                            .onHover { if $0 { selection = i } }
                    }
                }
                .padding(8)
                Text("The visible part of the page and its link are saved as a new • entry. ⇧⌘N makes a new note named by Apple Intelligence.")
                    .font(.system(size: 11)).foregroundStyle(.tertiary)
                    .padding(.horizontal, 18).padding(.bottom, 12)
            }
            .frame(width: 520)
            .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            .shadow(color: .black.opacity(0.2), radius: 30, y: 10)
            .padding(.top, 110)
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .onAppear { NotesStore.shared.reload(); DispatchQueue.main.async { focused = true } }
    }

    @ViewBuilder private func row(_ c: Choice, selected: Bool) -> some View {
        HStack(spacing: 10) {
            switch c {
            case .note(let n, let tag):
                Image(systemName: n.isFavorite ? "star.fill" : "note.text")
                    .font(.system(size: 13)).foregroundStyle(n.isFavorite ? .yellow : .secondary).frame(width: 20)
                VStack(alignment: .leading, spacing: 1) {
                    Text(n.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                    if !n.snippet.isEmpty { Text(n.snippet).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1) }
                }
                Spacer()
                if !tag.isEmpty { Text(tag).font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.tertiary) }
            case .new:
                Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(Brand.red).frame(width: 20)
                Text(query.isEmpty ? "New note" : "New note “\(query)”").font(.system(size: 13.5, weight: .medium))
                Spacer()
            }
            if selected { Text("↵").font(.system(size: 12)).foregroundStyle(.secondary) }
        }
        .padding(.horizontal, 10).frame(height: 44)
        .background {
            if selected {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.clear)
                    .glassEffect(.regular.tint(Brand.red.opacity(0.15)).interactive(), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
        }
        .contentShape(Rectangle())
    }

    private func pick(_ c: Choice) {
        guard let tab = store.selectedTab, tab.url != nil, !tab.isInternal else { store.flash("Open a page to save it to Notes"); close(); return }
        close()
        Task {
            switch c {
            case .note(let n, _): await Clipper.clip(tab, to: n)
            case .new:
                let title = query.isEmpty ? tab.displayTitle : query
                let note = NotesStore.shared.create(title: title)
                await Clipper.clip(tab, to: note)
            }
        }
    }

    private func close() { withAnimation(Motion.snappy) { store.showNotePicker = false } }
}

extension NoteEditor {
    fileprivate func fmt(_ symbol: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12.5, weight: .semibold)).frame(width: 28, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }
    fileprivate func fmtText(_ label: String, _ help: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(label).font(.system(size: 12, weight: .heavy, design: .rounded)).frame(width: 28, height: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help)
    }
}
