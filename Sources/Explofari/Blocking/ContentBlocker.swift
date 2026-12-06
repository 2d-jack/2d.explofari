import Foundation
import Observation
import WebKit

/// Native ad, tracker and cookie-banner blocking. Downloads EasyList, EasyPrivacy, uBlock
/// filters, Peter Lowe's list and cookie-notice lists, converts them to WebKit content-blocker rules and compiles them. Compiled
/// lists run inside WebKit's network stack, so blocking costs almost no CPU or memory.
@Observable @MainActor
final class ContentBlocker {
    static let shared = ContentBlocker()

    enum Category: String, CaseIterable { case ads, trackers, cookies }

    struct FilterList: Identifiable { var id: String; var name: String; var url: URL; var category: Category }
    static let lists: [FilterList] = [
        .init(id: "easylist", name: "EasyList", url: URL(string: "https://easylist.to/easylist/easylist.txt")!, category: .ads),
        .init(id: "ublock", name: "uBlock filters", url: URL(string: "https://ublockorigin.github.io/uAssets/filters/filters.txt")!, category: .ads),
        .init(id: "easyprivacy", name: "EasyPrivacy", url: URL(string: "https://easylist.to/easylist/easyprivacy.txt")!, category: .trackers),
        .init(id: "ublock-privacy", name: "uBlock filters – Privacy", url: URL(string: "https://ublockorigin.github.io/uAssets/filters/privacy.txt")!, category: .trackers),
        .init(id: "peterlowe", name: "Peter Lowe’s list",
              url: URL(string: "https://pgl.yoyo.org/adservers/serverlist.php?hostformat=adblockplus&showintro=0&mimetype=plaintext")!, category: .trackers),
        .init(id: "cookies", name: "EasyList Cookie", url: URL(string: "https://secure.fanboy.co.nz/fanboy-cookiemonster.txt")!, category: .cookies),
        .init(id: "ublock-cookies", name: "uBlock filters – Cookie notices",
              url: URL(string: "https://ublockorigin.github.io/uAssets/filters/annoyances-cookies.txt")!, category: .cookies),
    ]

    var isWorking = false
    var status = "Starting…"
    var ruleCount = 0
    /// Compiled lists per category.
    private(set) var compiled: [Category: [WKContentRuleList]] = [:]

    /// Lists to install for the current settings.
    var activeLists: [WKContentRuleList] {
        let s = Settings.shared
        return (s.blockAds ? compiled[.ads] ?? [] : []) + (s.blockTrackers ? compiled[.trackers] ?? [] : [])
            + (s.blockCookieBanners ? compiled[.cookies] ?? [] : [])
    }

    private var dir: URL {
        let d = BrowserStore.supportDirectory.appending(path: "filters")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }
    private let store = WKContentRuleListStore.default()!

    /// Loads previously compiled lists (instant), or compiles what's on disk / built in.
    func start() async {
        let ids = UserDefaults.standard.stringArray(forKey: "ruleListIDs.v2") ?? []
        var loaded: [Category: [WKContentRuleList]] = [:]
        var count = 0
        for id in ids {
            guard let l = try? await store.contentRuleList(forIdentifier: id),
                  let cat = Category(rawValue: id.split(separator: "-")[1].description) else { continue }
            loaded[cat, default: []].append(l); count += 1
        }
        if !ids.isEmpty, count == ids.count {
            compiled = loaded
            WebEngine.shared.rulesChanged()
            ruleCount = UserDefaults.standard.integer(forKey: "ruleCount")
            status = "\(ruleCount.formatted()) rules active"
            if let last = Settings.shared.lastFilterUpdate, Date().timeIntervalSince(last) > 4 * 86_400 { await update() }
            return
        }
        let haveFiles = Self.lists.contains { FileManager.default.fileExists(atPath: dir.appending(path: $0.id + ".txt").path) }
        if haveFiles { await recompile() }
        if Settings.shared.lastFilterUpdate == nil || !haveFiles { await update() }
    }

    /// The "update" button: fetches fresh filter lists and recompiles.
    func update() async {
        guard !isWorking else { return }
        isWorking = true
        status = "Downloading filter lists…"
        await withTaskGroup(of: Void.self) { group in
            for list in Self.lists {
                let dest = dir.appending(path: list.id + ".txt")
                group.addTask {
                    var req = URLRequest(url: list.url); req.timeoutInterval = 30
                    if let (data, resp) = try? await URLSession.shared.data(for: req),
                       (resp as? HTTPURLResponse)?.statusCode == 200, data.count > 1000 {
                        try? data.write(to: dest, options: .atomic)
                    }
                }
            }
        }
        isWorking = false
        Settings.shared.lastFilterUpdate = Date()
        await recompile()
    }

    func recompile() async {
        isWorking = true
        defer { isWorking = false }
        status = "Compiling rules…"
        var result: [Category: [WKContentRuleList]] = [:]
        var ids: [String] = []
        var total = 0
        for cat in Category.allCases {
            var texts = Self.lists.filter { $0.category == cat }
                .compactMap { try? String(contentsOf: dir.appending(path: $0.id + ".txt"), encoding: .utf8) }
            if cat == .ads { texts.append(BuiltInFilters.text) }
            let chunks = await Task.detached(priority: .userInitiated) { Self.buildChunks(texts) }.value
            for (i, chunk) in chunks.enumerated() {
                let (lists, count) = await compile(body: chunk.body, tail: chunk.tail, id: "xf-\(cat.rawValue)-\(i)")
                result[cat, default: []] += lists
                ids += lists.map(\.identifier)
                total += count
            }
        }
        if let existing = try? await store.availableIdentifiers() {
            for id in existing where !ids.contains(id) { try? await store.removeContentRuleList(forIdentifier: id) }
        }
        UserDefaults.standard.set(ids, forKey: "ruleListIDs.v2")
        UserDefaults.standard.set(total, forKey: "ruleCount")
        ruleCount = total
        compiled = result
        WebEngine.shared.rulesChanged()
        status = "\(total.formatted()) rules active"
    }

    /// Compiles a chunk; if WebKit rejects it (e.g. one bad selector) it bisects and drops the culprit.
    private func compile(body: [String], tail: [String], id: String, depth: Int = 0) async -> ([WKContentRuleList], Int) {
        guard !body.isEmpty else { return ([], 0) }
        let json = "[" + (body + tail).joined(separator: ",") + "]"
        if let list = try? await store.compileContentRuleList(forIdentifier: id, encodedContentRuleList: json) {
            return ([list], body.count)
        }
        guard body.count > 1, depth < 14 else { return ([], 0) }
        let mid = body.count / 2
        let a = await compile(body: Array(body[..<mid]), tail: tail, id: id + "a", depth: depth + 1)
        let b = await compile(body: Array(body[mid...]), tail: tail, id: id + "b", depth: depth + 1)
        return (a.0 + b.0, a.1 + b.1)
    }

    /// Splits converted rules into lists WebKit can compile. Exceptions only apply within the
    /// same list, so each network chunk carries the exception rules as its tail.
    nonisolated static func buildChunks(_ sources: [String]) -> [(body: [String], tail: [String])] {
        var out = FilterConverter.Output()
        for s in sources { FilterConverter.convert(s, into: &out) }
        func enc(_ r: [String: Any]) -> String? {
            (try? JSONSerialization.data(withJSONObject: r)).flatMap { String(data: $0, encoding: .utf8) }
        }
        var seen = Set<String>()
        let block = out.block.compactMap(enc).filter { seen.insert($0).inserted }
        let exceptions = out.exceptions.compactMap(enc)
        var chunks: [(body: [String], tail: [String])] = []
        stride(from: 0, to: block.count, by: 45_000).forEach {
            chunks.append((Array(block[$0..<min($0 + 45_000, block.count)]), exceptions))
        }
        // Cosmetic rules: generic selectors batched together, then site-specific ones.
        let generic = Array(Set(out.cosmeticGeneric)).sorted()
        var cosmetic: [String] = stride(from: 0, to: generic.count, by: 20).compactMap {
            enc(["trigger": ["url-filter": ".*"], "action": ["type": "css-display-none",
                 "selector": generic[$0..<min($0 + 20, generic.count)].joined(separator: ", ")]])
        }
        cosmetic += out.cosmeticSpecific.compactMap(enc)
        stride(from: 0, to: cosmetic.count, by: 45_000).forEach {
            chunks.append((Array(cosmetic[$0..<min($0 + 45_000, cosmetic.count)]), out.cosmeticExceptions.compactMap(enc)))
        }
        return chunks
    }
}

/// A compact built-in list so blocking works on first launch, before lists are downloaded.
enum BuiltInFilters {
    static let text = """
    ||doubleclick.net^
    ||googlesyndication.com^
    ||googleadservices.com^
    ||google-analytics.com^
    ||googletagmanager.com^
    ||googletagservices.com^
    ||adservice.google.com^
    ||pagead2.googlesyndication.com^
    ||adnxs.com^
    ||adsrvr.org^
    ||amazon-adsystem.com^
    ||criteo.com^
    ||criteo.net^
    ||taboola.com^
    ||outbrain.com^
    ||scorecardresearch.com^
    ||quantserve.com^
    ||rubiconproject.com^
    ||pubmatic.com^
    ||openx.net^
    ||casalemedia.com^
    ||moatads.com^
    ||hotjar.com^
    ||mixpanel.com^
    ||segment.io^
    ||cdn.segment.com^
    ||fullstory.com^
    ||branch.io^
    ||app-measurement.com^
    ||connect.facebook.net^$third-party
    ||facebook.com/tr^
    ||analytics.tiktok.com^
    ||ads-twitter.com^
    ||static.ads-twitter.com^
    ||bat.bing.com^
    ||clarity.ms^
    ||yandex.ru/metrika^
    ||mc.yandex.ru^
    ||adform.net^
    ||smartadserver.com^
    ||yieldmo.com^
    ||teads.tv^
    ||sharethrough.com^
    ||indexww.com^
    ||3lift.com^
    ||media.net^
    ||zedo.com^
    ||popads.net^
    ||propellerads.com^
    ||exoclick.com^
    ||chartbeat.com^
    ||newrelic.com^$third-party
    ||nr-data.net^
    ||optimizely.com^$third-party
    ||crazyegg.com^
    ||mouseflow.com^
    ||kissmetrics.com^
    ||adroll.com^
    ||bidswitch.net^
    ||everesttech.net^
    ||demdex.net^
    ||omtrdc.net^
    ##.adsbygoogle
    ##ins.adsbygoogle
    ##[id^="google_ads_iframe"]
    ##[id^="div-gpt-ad"]
    ##.ad-banner
    ##.advertisement
    ##[data-ad-slot]
    """
}
