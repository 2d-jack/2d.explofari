import AppKit
import Foundation
import Observation
import WebKit

/// One note: a Markdown file on disk (Scratch-style — plain files you own).
struct Note: Identifiable, Hashable {
    var id: String { fileName }
    let fileName: String
    var title: String
    var snippet: String
    var modified: Date
    var isFavorite: Bool
}

/// Notes live as Markdown files in a folder (default ~/Library/Application Support/2d.explofari/Notes,
/// changeable in Settings). Page screenshots go in an `assets` subfolder and are referenced with
/// relative Markdown image links, so the folder works in any Markdown editor.
@Observable @MainActor
final class NotesStore {
    static let shared = NotesStore()

    var notes: [Note] = []
    /// Note to show when the Notes window opens (set after a clip when "open the note" is chosen).
    var selectedID: String?
    var folderPath: String { didSet { UserDefaults.standard.set(folderPath, forKey: "notes.folder"); reload() } }
    private var favorites: Set<String> { didSet { UserDefaults.standard.set(Array(favorites), forKey: "notes.favorites") } }

    var folder: URL { URL(fileURLWithPath: folderPath, isDirectory: true) }
    var assets: URL { folder.appending(path: "assets") }

    private init() {
        folderPath = UserDefaults.standard.string(forKey: "notes.folder")
            ?? BrowserStore.supportDirectory.appending(path: "Notes").path
        favorites = Set(UserDefaults.standard.stringArray(forKey: "notes.favorites") ?? [])
        reload()
    }

    // MARK: Reading

    func reload() {
        let fm = FileManager.default
        try? fm.createDirectory(at: assets, withIntermediateDirectories: true)
        let files = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        notes = files.filter { $0.pathExtension.lowercased() == "md" }.map { url in
            let text = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return Note(fileName: url.lastPathComponent, title: Self.title(of: text, fallback: url.deletingPathExtension().lastPathComponent),
                        snippet: Self.snippet(of: text), modified: date, isFavorite: favorites.contains(url.lastPathComponent))
        }
        .sorted { $0.modified > $1.modified }
    }

    func text(of note: Note) -> String {
        (try? String(contentsOf: folder.appending(path: note.fileName), encoding: .utf8)) ?? ""
    }

    var favoriteNotes: [Note] { notes.filter(\.isFavorite) }
    func recent(_ n: Int, excluding: Set<String> = []) -> [Note] { Array(notes.filter { !excluding.contains($0.id) }.prefix(n)) }

    func search(_ q: String) -> [Note] {
        let s = q.lowercased()
        guard !s.isEmpty else { return notes }
        return notes.filter { $0.title.lowercased().contains(s) || $0.snippet.lowercased().contains(s) }
    }

    static func title(of text: String, fallback: String) -> String {
        for line in text.split(whereSeparator: \.isNewline) {
            let t = line.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || t.hasPrefix("![") { continue }
            return String(t.drop(while: { $0 == "#" || $0 == " " }).prefix(80))
        }
        return fallback
    }

    static func snippet(of text: String) -> String {
        let lines = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("#") && !$0.hasPrefix("![") }
        // Readable preview: drop bullets and turn [text](url) links into just their text.
        let plain = lines.joined(separator: " ")
            .replacingOccurrences(of: "\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "• ", with: "")
        return String(plain.prefix(140))
    }

    // MARK: Writing

    @discardableResult
    func create(title: String, body: String = "") -> Note {
        let base = title.replacingOccurrences(of: "[/:\\\\?%*|\"<>]", with: "-", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces).prefix(60)
        var name = (base.isEmpty ? "Untitled" : String(base)) + ".md"
        var n = 2
        while FileManager.default.fileExists(atPath: folder.appending(path: name).path) {
            name = "\(base.isEmpty ? "Untitled" : String(base)) \(n).md"; n += 1
        }
        let text = body.isEmpty ? "# \(title)\n\n" : body
        try? text.write(to: folder.appending(path: name), atomically: true, encoding: .utf8)
        reload()
        return notes.first { $0.fileName == name } ?? Note(fileName: name, title: title, snippet: "", modified: Date(), isFavorite: false)
    }

    func save(_ note: Note, text: String) {
        try? text.write(to: folder.appending(path: note.fileName), atomically: true, encoding: .utf8)
        if let i = notes.firstIndex(where: { $0.id == note.id }) {
            notes[i].title = Self.title(of: text, fallback: notes[i].title)
            notes[i].snippet = Self.snippet(of: text)
            notes[i].modified = Date()
            notes.sort { $0.modified > $1.modified }
        }
    }

    func append(_ markdown: String, to note: Note) {
        var text = self.text(of: note)
        if !text.hasSuffix("\n") { text += "\n" }
        save(note, text: text + markdown)
    }

    func delete(_ note: Note) {
        try? FileManager.default.trashItem(at: folder.appending(path: note.fileName), resultingItemURL: nil)
        favorites.remove(note.id)
        reload()
    }

    func toggleFavorite(_ note: Note) {
        if favorites.contains(note.id) { favorites.remove(note.id) } else { favorites.insert(note.id) }
        if let i = notes.firstIndex(where: { $0.id == note.id }) { notes[i].isFavorite.toggle() }
    }

    /// Stores a PNG in assets/ and returns its relative Markdown path.
    func saveImage(_ png: Data) -> String? {
        let name = "clip-\(Int(Date().timeIntervalSince1970))-\(UUID().uuidString.prefix(6)).png"
        do { try png.write(to: assets.appending(path: name)); return "assets/" + name } catch { return nil }
    }

    func imageURL(for relativePath: String) -> URL { folder.appending(path: relativePath) }
}

// MARK: - Clipping pages into notes

@MainActor
enum Clipper {
    /// Screenshot of what's visible in the tab right now, as PNG.
    static func snapshot(_ tab: BrowserTab) async -> Data? {
        guard let wv = tab.webView, let img = try? await wv.takeSnapshot(configuration: nil),
              let tiff = img.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private static func stamp() -> String { Date().formatted(date: .abbreviated, time: .shortened) }

    private static func markdownLink(_ tab: BrowserTab) -> String {
        let title = tab.displayTitle.replacingOccurrences(of: "]", with: ")").replacingOccurrences(of: "[", with: "(")
        return "[\(title)](\(tab.url?.absoluteString ?? ""))"
    }

    /// ⌘N: add the visible part of the page + its link to an existing note, as a new "•" entry.
    static func clip(_ tab: BrowserTab, to note: Note) async {
        let notes = NotesStore.shared
        var block = "\n• \(markdownLink(tab)) — \(stamp())\n"
        if let png = await snapshot(tab), let path = notes.saveImage(png) { block += "\n![\(tab.displayTitle)](\(path))\n" }
        notes.append(block, to: note)
        finish(tab.store, note: notes.notes.first { $0.id == note.id } ?? note, message: "Saved to “\(note.title)”")
    }

    /// ⇧⌘N: a new note named and summarised by Apple Intelligence, with the screenshot and link.
    static func clipToNewNote(_ tab: BrowserTab) async {
        let store = tab.store
        store?.flash("Saving to Notes…")
        tab.isRenaming = true // reuse the sidebar glow while the model works
        defer { tab.isRenaming = false }
        let png = await snapshot(tab)
        let page = await PageContext.read(tab)
        let summary = await AIService.shared.noteSummary(title: tab.displayTitle, host: tab.host ?? "", text: page?.text ?? "")
        let notes = NotesStore.shared
        let name = summary?.title ?? tab.displayTitle
        var body = "# \(name)\n\n"
        if let lines = summary?.lines, !lines.isEmpty { body += lines.joined(separator: "\n") + "\n\n" }
        body += "• \(markdownLink(tab)) — \(stamp())\n"
        if let png, let path = notes.saveImage(png) { body += "\n![\(tab.displayTitle)](\(path))\n" }
        let note = notes.create(title: name, body: body)
        finish(store, note: note, message: "New note: “\(name)”")
    }

    private static func finish(_ store: BrowserStore?, note: Note, message: String) {
        if Settings.shared.openNoteAfterClip {
            store?.openNotes(select: note.id)
        } else {
            store?.flash(message)
        }
    }
}
