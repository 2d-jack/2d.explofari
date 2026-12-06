import AppKit
import Foundation
import FoundationModels
import Observation
import WebKit

/// Everything Halo does with Apple's on-device Foundation Model (Apple Intelligence).
/// Nothing leaves the Mac: page text, tab titles and chat stay on device.
@MainActor
final class AIService {
    static let shared = AIService()
    private var model: SystemLanguageModel { .default }

    var isAvailable: Bool { model.isAvailable }

    var statusText: String {
        switch model.availability {
        case .available: return "Apple Intelligence on-device model is ready"
        case .unavailable(.deviceNotEligible): return "This Mac doesn’t support Apple Intelligence"
        case .unavailable(.appleIntelligenceNotEnabled): return "Turn on Apple Intelligence in System Settings to use the assistant"
        case .unavailable(.modelNotReady): return "The on-device model is still downloading"
        case .unavailable: return "The on-device model is unavailable"
        }
    }

    // MARK: Folder naming

    /// SF Symbols the model may pick a folder icon from.
    static let folderSymbols = [
        "gamecontroller", "play.rectangle", "music.note", "film", "tv", "book", "graduationcap", "briefcase",
        "chart.line.uptrend.xyaxis", "dollarsign.circle", "cart", "bag", "airplane", "map", "fork.knife",
        "cup.and.saucer", "heart", "cross.case", "figure.run", "sportscourt", "newspaper", "globe", "hammer",
        "chevron.left.forwardslash.chevron.right", "terminal", "cpu", "paintbrush", "photo", "camera", "house",
        "car", "pawprint", "leaf", "sun.max", "bubble.left.and.bubble.right", "envelope", "calendar", "doc.text",
        "lightbulb", "shield", "building.2", "person.2", "gift", "ticket", "flask", "atom", "brain", "building.columns",
        "star", "wrench.and.screwdriver", "megaphone", "headphones", "mic", "tshirt", "ruler", "scalemass", "bolt",
    ]

    /// A specific 2–3 word folder name and a fitting SF Symbol, from every tab in the folder.
    /// (Telling the model the old name made it keep that name even after new topics arrived,
    /// so it now always reads the full current list fresh.)
    func folderName(for tabs: [(title: String, host: String)], current: String? = nil) async -> (name: String, symbol: String?)? {
        guard !tabs.isEmpty else { return nil }
        guard isAvailable else { return Self.fallbackName(tabs).map { ($0, nil) } }
        let list = tabs.prefix(14).enumerated().map { "\($0.offset + 1). \($0.element.title.prefix(90)) (\($0.element.host))" }
            .joined(separator: "\n")
        let session = LanguageModelSession(instructions: """
            You label a group of browser tabs. Read every tab title and say what the group is about overall.
            Reply with exactly one line: Name | icon
            Name: 2 to 3 specific words in Title Case (for example "GTA 6 Videos", "Paris Trip", "Swift Concurrency"). \
            Never a generic word like "Games", "Videos" or "Websites" on its own.
            If the tabs cover two topics, name both briefly (for example "GTA 6 & Paris").
            icon: one of: \(Self.folderSymbols.joined(separator: ", "))
            """)
        do {
            let r = try await session.respond(to: "Tab titles:\n\(list)", options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 32))
            let line = r.content.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
            let parts = line.split(separator: "|", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            guard let name = parts.first.flatMap({ Self.clean($0) }) ?? Self.fallbackName(tabs) else { return nil }
            // The model sometimes lists several icons; take the first valid one anywhere in the reply.
            let tokens = r.content.lowercased().split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == ".") }).map(String.init)
            let symbol = tokens.first { Self.folderSymbols.contains($0) && NSImage(systemSymbolName: $0, accessibilityDescription: nil) != nil }
            return (name, symbol)
        } catch {
            return Self.fallbackName(tabs).map { ($0, nil) }
        }
    }

    /// ⇧⌘N notes: a short title and exactly three lines describing the page.
    func noteSummary(title: String, host: String, text: String) async -> (title: String, lines: [String])? {
        guard isAvailable else { return nil }
        let session = LanguageModelSession(instructions: """
            You write short notes about web pages. Reply in exactly this format and nothing else:
            Title: <3 to 6 words>
            1. <one sentence>
            2. <one sentence>
            3. <one sentence>
            The three sentences describe what the page is and the most useful points in it.
            """)
        let prompt = "Page title: \(title.prefix(150))\nSite: \(host)\nPage text:\n\(text.prefix(5000))"
        guard let r = try? await session.respond(to: prompt, options: GenerationOptions(temperature: 0.3, maximumResponseTokens: 220)) else { return nil }
        var name: String?
        var lines: [String] = []
        for raw in r.content.split(whereSeparator: \.isNewline) {
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.lowercased().hasPrefix("title:") { name = Self.clean(String(l.dropFirst(6))) }
            else if let f = l.first, f.isNumber, l.count > 3 {
                lines.append(String(l.drop(while: { $0.isNumber || $0 == "." || $0 == ")" || $0 == " " })))
            }
        }
        guard let name else { return nil }
        return (name, Array(lines.prefix(3)))
    }

    /// A short, clear name for one tab (2–5 words) from its page.
    func tabName(title: String, host: String, excerpt: String) async -> String? {
        guard isAvailable else { return nil }
        let session = LanguageModelSession(instructions: """
            You give browser tabs short, clear names. Reply with only the name: 2 to 5 words, no quotes, no emoji, \
            no site name unless it is essential.
            """)
        let prompt = "Page title: \(title.prefix(150))\nSite: \(host)\nPage start: \(excerpt.prefix(600))\n\nTab name:"
        guard let r = try? await session.respond(to: prompt, options: GenerationOptions(temperature: 0.2, maximumResponseTokens: 16)) else { return nil }
        return Self.clean(r.content)
    }

    /// Topic clusters for "auto folders". Returns names with 0-based indices into `tabs`.
    func clusterTabs(_ tabs: [(title: String, host: String)]) async -> [(name: String, indices: [Int])] {
        guard isAvailable, tabs.count >= 3 else { return Self.clusterByDomain(tabs) }
        let list = tabs.prefix(40).enumerated().map { "\($0.offset + 1). \($0.element.title.prefix(80)) (\($0.element.host))" }.joined(separator: "\n")
        let session = LanguageModelSession(instructions: """
            You organize browser tabs into folders by topic or task. Output one line per folder in exactly this form:
            Folder Name: 1, 4, 6
            Use 1 to 3 word names. Each tab number appears at most once. Only make folders with 2 or more tabs. \
            Leave unrelated tabs out. Output nothing else.
            """)
        do {
            let r = try await session.respond(to: "Tabs:\n\(list)", options: GenerationOptions(temperature: 0.1, maximumResponseTokens: 200))
            var used = Set<Int>()
            var out: [(String, [Int])] = []
            for line in r.content.split(whereSeparator: \.isNewline) {
                let parts = line.split(separator: ":", maxSplits: 1)
                guard parts.count == 2, let name = Self.clean(String(parts[0])) else { continue }
                let idx = parts[1].split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.map { $0 - 1 }
                    .filter { $0 >= 0 && $0 < tabs.count && used.insert($0).inserted }
                if idx.count >= 2 { out.append((name, idx)) }
            }
            return out.isEmpty ? Self.clusterByDomain(tabs) : out
        } catch {
            return Self.clusterByDomain(tabs)
        }
    }

    private static func clean(_ s: String) -> String? {
        var t = s.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        for p in ["Folder name:", "Folder Name:", "Name:", "Folder:"] where t.hasPrefix(p) { t = String(t.dropFirst(p.count)) }
        t = t.trimmingCharacters(in: CharacterSet(charactersIn: " \"'“”‘’*.#-:").union(.whitespaces))
        guard !t.isEmpty else { return nil }
        let words = t.split(separator: " ").prefix(4).joined(separator: " ")
        return String(words.prefix(32))
    }

    static func siteName(_ host: String) -> String {
        let parts = host.replacingOccurrences(of: "www.", with: "").split(separator: ".")
        let core = parts.count >= 2 ? parts[parts.count - 2] : parts.first ?? "Web"
        return core.prefix(1).uppercased() + core.dropFirst()
    }

    private static func fallbackName(_ tabs: [(title: String, host: String)]) -> String? {
        let hosts = Set(tabs.map { siteName($0.host) })
        return hosts.count == 1 ? hosts.first : nil
    }

    private static func clusterByDomain(_ tabs: [(title: String, host: String)]) -> [(name: String, indices: [Int])] {
        Dictionary(grouping: tabs.indices, by: { siteName(tabs[$0].host) })
            .filter { $0.value.count >= 2 }
            .map { ($0.key, $0.value) }
            .sorted { $0.name < $1.name }
    }
}

// MARK: - Page chat

/// The assistant panel: answers questions about the current tab using the on-device model.
@Observable @MainActor
final class ChatModel {
    struct Message: Identifiable, Equatable {
        enum Role { case user, assistant, context }
        let id = UUID()
        var role: Role
        var text: String
    }

    var messages: [Message] = []
    var isResponding = false
    /// The tab whose page is attached as context (nil = plain chat).
    var attached: BrowserTab?

    func attach(_ tab: BrowserTab?) {
        attached = tab
        session = nil // next question builds a session with the new context
        contextKey = nil
    }
    private var session: LanguageModelSession?
    private var contextKey: String?
    private var responseTask: Task<Void, Never>?

    func reset() {
        responseTask?.cancel()
        messages = []
        session = nil
        contextKey = nil
        isResponding = false
    }

    func stop() { responseTask?.cancel(); isResponding = false }

    func send(_ question: String) {
        let tab = attached
        let q = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, !isResponding else { return }
        guard AIService.shared.isAvailable else {
            messages.append(.init(role: .assistant, text: AIService.shared.statusText)); return
        }
        messages.append(.init(role: .user, text: q))
        isResponding = true
        responseTask = Task { await respond(q, tab: tab) }
    }

    private func respond(_ q: String, tab: BrowserTab?, budget: Int = 7000) async {
        defer { isResponding = false }
        let page = await PageContext.read(tab)
        let key = page?.url ?? "none"
        if session == nil || key != contextKey {
            contextKey = key
            session = LanguageModelSession(instructions: Self.instructions(for: page, budget: budget))
            if let page {
                messages.insert(.init(role: .context, text: "Reading “\(page.title)”"), at: messages.count - 1)
            }
        }
        guard let session else { return }
        let prompt = page?.selection.isEmpty == false ? "Selected text on the page:\n\(page!.selection.prefix(1500))\n\nQuestion: \(q)" : q
        messages.append(.init(role: .assistant, text: ""))
        let i = messages.count - 1
        do {
            for try await snap in session.streamResponse(to: prompt, options: GenerationOptions(temperature: 0.4)) {
                if Task.isCancelled { break }
                messages[i].text = snap.content
            }
        } catch let e as LanguageModelSession.GenerationError {
            switch e {
            case .exceededContextWindowSize where budget > 1500:
                messages.remove(at: i)
                self.session = nil
                await respond(q, tab: tab, budget: budget / 2)
            case .guardrailViolation:
                messages[i].text = "The on-device model declined to answer that."
            default:
                messages[i].text = "Something went wrong: \(e.localizedDescription)"
            }
        } catch {
            if !Task.isCancelled { messages[i].text = "Something went wrong: \(error.localizedDescription)" }
        }
    }

    private static func instructions(for page: PageContext?, budget: Int) -> String {
        var s = """
        You are the assistant built into the 2d.explofari web browser. Be concise; use short Markdown lists when helpful.
        """
        if let page {
            s += """
             The user attached the web page below. Answer using its content first. If the page doesn’t contain \
            the answer, say so briefly and then answer from general knowledge.
            """
            s += "\n\nPAGE TITLE: \(page.title)\nPAGE URL: \(page.url)"
            if !page.description.isEmpty { s += "\nDESCRIPTION: \(page.description.prefix(300))" }
            s += "\nPAGE CONTENT:\n\(page.text.prefix(budget))"
        }
        return s
    }
}

/// Readable text of a tab, extracted with JavaScript in the browser's isolated world.
struct PageContext: Decodable {
    var title: String
    var url: String
    var selection: String
    var description: String
    var text: String

    @MainActor
    static func read(_ tab: BrowserTab?) async -> PageContext? {
        guard let wv = tab?.webView, wv.url != nil,
              let json = try? await wv.evaluateJavaScript(Scripts.pageText, in: nil, contentWorld: WebEngine.shared.appWorld) as? String,
              let data = json.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(PageContext.self, from: data)
    }
}
