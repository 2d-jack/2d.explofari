import Foundation

/// Converts Adblock Plus / uBlock Origin filter syntax into WebKit content-blocker rules.
/// Supports the common subset WebKit can express natively: network rules with anchors,
/// wildcards, separators, $third-party, resource types, $domain=, $match-case; exception
/// rules (@@); and element hiding (##, domain##). Scriptlets, procedural cosmetics,
/// $redirect/$removeparam/$csp and regex filters are skipped (uBlock Origin's own engine handles what it can).
struct FilterConverter {
    struct Output {
        var block: [[String: Any]] = []
        var exceptions: [[String: Any]] = []
        var cosmeticGeneric: [String] = []
        var cosmeticSpecific: [[String: Any]] = []
        var cosmeticExceptions: [[String: Any]] = []
    }

    private static let typeMap: [String: [String]] = [
        "script": ["script"], "image": ["image"], "stylesheet": ["style-sheet"], "css": ["style-sheet"],
        "font": ["font"], "media": ["media"], "xmlhttprequest": ["fetch"], "xhr": ["fetch"],
        "subdocument": ["document"], "frame": ["document"], "websocket": ["websocket"], "ping": ["ping"],
        "beacon": ["ping"], "other": ["other"], "object": ["media"], "popup": ["popup"],
    ]
    private static let allTypes = ["image", "style-sheet", "script", "font", "media", "fetch", "websocket", "ping", "other"]
    private static let ignorableOptions: Set<String> = ["important", "~important", "badfilter", "all", "first-party", "1p", "3p",
                                                        "third-party", "~third-party", "match-case", "strict1p", "strict3p"]
    private static let badSelectorTokens = [":has-text", ":upward", ":xpath", ":style(", ":matches-", ":-abp-", ":remove(", ":watch-attr",
                                            ":min-text", ":others", ":if(", ":if-not", ":nth-ancestor", ":matches-path", ":shadow",
                                            ":remove-attr", ":remove-class", ":matches-attr", ":matches-prop", ":has(", "^", "+js", ":is(", ":where("]

    static func convert(_ text: String, into out: inout Output) {
        for raw in text.split(whereSeparator: \.isNewline) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("!") || line.hasPrefix("[") || line.hasPrefix("#") && !line.hasPrefix("##") { continue }
            if let r = line.range(of: "#@#") {
                cosmeticException(domains: String(line[..<r.lowerBound]), into: &out); continue
            }
            if line.contains("#?#") || line.contains("#$#") || line.contains("#%#") || line.contains("$$") || line.contains("#+js") { continue }
            if let r = line.range(of: "##") {
                cosmetic(domains: String(line[..<r.lowerBound]), selector: String(line[r.upperBound...]), into: &out); continue
            }
            network(line, into: &out)
        }
    }

    // MARK: Cosmetic

    private static func validSelector(_ s: String) -> Bool {
        guard !s.isEmpty, s.count < 400, !s.contains("{"), !s.contains("}") else { return false }
        return !badSelectorTokens.contains { s.contains($0) }
    }

    private static func cosmetic(domains: String, selector: String, into out: inout Output) {
        guard validSelector(selector) else { return }
        if domains.isEmpty { out.cosmeticGeneric.append(selector); return }
        let ds = domains.split(separator: ",").map(String.init)
        let pos = ds.filter { !$0.hasPrefix("~") && !$0.contains("*") && !$0.contains("/") }
        guard !pos.isEmpty else { return }
        out.cosmeticSpecific.append([
            "trigger": ["url-filter": ".*", "if-domain": pos.map { "*" + $0.lowercased() }],
            "action": ["type": "css-display-none", "selector": selector],
        ])
    }

    private static func cosmeticException(domains: String, into out: inout Output) {
        // Domain-scoped "#@#" exceptions can't target one selector in WebKit; we only honour
        // full-site cosmetic exceptions expressed as @@...$elemhide, so skip these.
    }

    // MARK: Network

    private static func network(_ line: String, into out: inout Output) {
        var s = line
        let isException = s.hasPrefix("@@")
        if isException { s.removeFirst(2) }

        var options: [String] = []
        if let dollar = s.lastIndex(of: "$"), !s.hasPrefix("/") || s[s.index(before: dollar)] == "/" {
            options = s[s.index(after: dollar)...].split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
            s = String(s[..<dollar])
        }
        if s.hasPrefix("/") && s.hasSuffix("/") && s.count > 2 { return } // regex filters unsupported

        var trigger: [String: Any] = [:]
        var types: [String] = []
        var negTypes: Set<String> = []
        var ifDomains: [String] = [], unlessDomains: [String] = []
        var caseSensitive = false
        var elemhide = false

        for o in options {
            let neg = o.hasPrefix("~")
            let name = neg ? String(o.dropFirst()) : o
            switch name {
            case "third-party", "3p", "strict3p": trigger["load-type"] = [neg ? "first-party" : "third-party"]
            case "first-party", "1p", "strict1p": trigger["load-type"] = [neg ? "third-party" : "first-party"]
            case "match-case": caseSensitive = true
            case "important", "all", "badfilter": if name == "badfilter" { return }
            case "elemhide", "ehide", "generichide", "ghide", "specifichide", "shide":
                if isException { elemhide = true } else { return }
            case "document", "doc":
                if !isException { return } // never block whole pages from list rules
            default:
                if name.hasPrefix("domain=") || name.hasPrefix("from=") {
                    for d in name.split(separator: "=", maxSplits: 1)[1].split(separator: "|") {
                        let dom = String(d)
                        if dom.contains("*") || dom.contains("/") { continue }
                        if dom.hasPrefix("~") { unlessDomains.append("*" + dom.dropFirst()) } else { ifDomains.append("*" + dom) }
                    }
                } else if let mapped = typeMap[name] {
                    if neg { negTypes.formUnion(mapped) } else { types.append(contentsOf: mapped) }
                } else if !ignorableOptions.contains(o) {
                    return // unsupported option ($redirect, $csp, $removeparam, …)
                }
            }
        }

        guard let urlFilter = regex(from: s) else { return }
        trigger["url-filter"] = urlFilter
        if caseSensitive { trigger["url-filter-is-case-sensitive"] = true }
        if !types.isEmpty {
            let t = Set(types).subtracting(negTypes)
            if t.isEmpty { return }
            trigger["resource-type"] = Array(t).sorted()
            if t == ["document"] { trigger["load-context"] = ["child-frame"] }
        } else if !negTypes.isEmpty {
            trigger["resource-type"] = allTypes.filter { !negTypes.contains($0) }
        }
        if !ifDomains.isEmpty { trigger["if-domain"] = ifDomains } else if !unlessDomains.isEmpty { trigger["unless-domain"] = unlessDomains }

        if isException {
            let rule: [String: Any] = ["trigger": trigger, "action": ["type": "ignore-previous-rules"]]
            if elemhide { out.cosmeticExceptions.append(rule) } else { out.exceptions.append(rule) }
        } else {
            out.block.append(["trigger": trigger, "action": ["type": "block"]])
        }
    }

    /// ABP pattern → WebKit's regex subset (no alternation, no {n} quantifiers, no lookarounds).
    static func regex(from pattern: String) -> String? {
        var p = pattern
        guard !p.isEmpty, p != "*", p != "|", p != "||" else { return nil }
        var prefix = "", suffix = ""
        var hostAnchored = false
        if p.hasPrefix("||") { p.removeFirst(2); prefix = "^[^:]+://+([^:/]+\\.)?"; hostAnchored = true }
        else if p.hasPrefix("|") { p.removeFirst(); prefix = "^" }
        if p.hasSuffix("|") { p.removeLast(); suffix = "$" }
        while p.hasPrefix("*") { p.removeFirst(); if prefix == "^" { prefix = "" } }
        while p.hasSuffix("*") { p.removeLast() }
        guard p.count >= 3 || hostAnchored && p.count >= 2 else { return nil }
        guard p.allSatisfy({ $0.isASCII }), !p.contains("|") else { return nil }

        var r = ""
        var inHost = hostAnchored
        for (i, ch) in p.enumerated() {
            switch ch {
            case "*": r += ".*"; inHost = false
            case "^":
                if i == p.count - 1 { r += inHost ? "[:/]" : "" } else { r += "[/:?=&]" }
                inHost = false
            case ".", "+", "?", "(", ")", "[", "]", "{", "}", "\\", "$", "|": r += "\\" + String(ch)
            case "/": r += "/"; inHost = false
            default: r += String(ch)
            }
        }
        return prefix + r + suffix
    }
}
