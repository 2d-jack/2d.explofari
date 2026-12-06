import AppKit
import SwiftUI

/// Live Markdown editor: you type Markdown and it's formatted as you go (headings, bold,
/// italic, strike, code, links, lists, checkboxes, quotes, dividers). Markers stay in the text
/// (so the file is plain Markdown) but are faded. Clipped screenshots are drawn under their
/// `![](assets/…)` line. Click a `[ ]` to tick it.
struct MarkdownEditor: NSViewRepresentable {
    @Binding var text: String
    let controller: MarkdownEditorController
    var onOpenLink: (URL) -> Void = { NSWorkspace.shared.open($0) }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.autohidesScrollers = true

        let tv = MarkdownTextView()
        tv.isRichText = false
        tv.allowsUndo = true
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 36, height: 26)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.textContainer?.widthTracksTextView = true
        tv.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        tv.linkTextAttributes = [.foregroundColor: NSColor(Brand.red), .cursor: NSCursor.pointingHand]
        tv.delegate = context.coordinator
        tv.string = text
        tv.restyle()
        scroll.documentView = tv
        controller.textView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tv = scroll.documentView as? MarkdownTextView, tv.string != text else { return }
        tv.string = text
        tv.restyle()
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: MarkdownEditor
        init(_ p: MarkdownEditor) { parent = p }

        func textDidChange(_ n: Notification) {
            guard let tv = n.object as? MarkdownTextView else { return }
            tv.restyle()
            parent.text = tv.string
        }

        func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
            if let url = (link as? URL) ?? (link as? String).flatMap(URL.init(string:)) { parent.onOpenLink(url) }
            return true
        }
    }
}

/// Formatting commands for the toolbar (and ⌘B / ⌘I / ⌘K). Every edit goes through the text
/// view so it can be undone.
@MainActor
final class MarkdownEditorController {
    weak var textView: MarkdownTextView?

    func wrap(_ marker: String, placeholder: String = "text") {
        guard let tv = textView else { return }
        let r = tv.selectedRange()
        let s = tv.string as NSString
        let selected = s.substring(with: r)
        // Toggle off if the selection is already wrapped.
        if r.location >= marker.count, r.location + r.length + marker.count <= s.length,
           s.substring(with: NSRange(location: r.location - marker.count, length: marker.count)) == marker,
           s.substring(with: NSRange(location: r.location + r.length, length: marker.count)) == marker {
            let outer = NSRange(location: r.location - marker.count, length: r.length + marker.count * 2)
            replace(outer, with: selected, select: NSRange(location: outer.location, length: r.length))
            return
        }
        let body = selected.isEmpty ? placeholder : selected
        replace(r, with: marker + body + marker,
                select: NSRange(location: r.location + marker.count, length: (body as NSString).length))
    }

    /// Sets/toggles a line prefix (heading, list, checkbox, quote) on every selected line.
    func linePrefix(_ prefix: String) {
        guard let tv = textView else { return }
        let s = tv.string as NSString
        let lines = s.lineRange(for: tv.selectedRange())
        let block = s.substring(with: lines)
        let known = ["### ", "## ", "# ", "- [ ] ", "- [x] ", "- ", "• ", "> "]
        var parts = block.components(separatedBy: "\n")
        let trailingNewline = parts.last == ""
        if trailingNewline { parts.removeLast() }
        let allHave = !parts.isEmpty && parts.allSatisfy { $0.hasPrefix(prefix) }
        parts = parts.map { line in
            var l = line
            for k in known where l.hasPrefix(k) { l.removeFirst(k.count); break }
            return allHave ? l : prefix + l
        }
        let out = parts.joined(separator: "\n") + (trailingNewline ? "\n" : "")
        replace(lines, with: out, select: NSRange(location: lines.location + (out as NSString).length - (trailingNewline ? 1 : 0), length: 0))
    }

    func link() {
        guard let tv = textView else { return }
        let r = tv.selectedRange()
        let sel = (tv.string as NSString).substring(with: r)
        let label = sel.isEmpty ? "link" : sel
        let text = "[\(label)](https://)"
        replace(r, with: text, select: NSRange(location: r.location + (label as NSString).length + 3, length: 8))
    }

    func insertBlock(_ block: String) {
        guard let tv = textView else { return }
        let r = tv.selectedRange()
        let s = tv.string as NSString
        let needsNewline = r.location > 0 && s.character(at: r.location - 1) != 10
        let text = (needsNewline ? "\n" : "") + block + "\n"
        replace(r, with: text, select: NSRange(location: r.location + (text as NSString).length, length: 0))
    }

    private func replace(_ range: NSRange, with text: String, select: NSRange) {
        guard let tv = textView, tv.shouldChangeText(in: range, replacementString: text) else { return }
        tv.textStorage?.replaceCharacters(in: range, with: text)
        tv.didChangeText()
        tv.setSelectedRange(select)
        tv.window?.makeFirstResponder(tv)
    }
}

/// NSTextView that styles its own Markdown and draws clipped screenshots inline.
final class MarkdownTextView: NSTextView {
    private var images: [(lineStart: Int, image: NSImage, size: NSSize)] = []
    private static var imageCache: [String: NSImage] = [:]
    weak var controllerRef: MarkdownEditorController?

    private let base = NSFont.systemFont(ofSize: 15)
    private var faded: NSColor { .tertiaryLabelColor }

    private static func rx(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p, options: [.anchorsMatchLines]) }
    private static let bold = rx("\\*\\*(?=\\S)(.+?)(?<=\\S)\\*\\*")
    private static let italic = rx("(?<![*\\w])\\*(?=[^*\\s])(.+?)(?<=[^*\\s])\\*(?![*\\w])|(?<![_\\w])_(?=\\S)(.+?)(?<=\\S)_(?![_\\w])")
    private static let strike = rx("~~(?=\\S)(.+?)(?<=\\S)~~")
    private static let code = rx("`([^`\\n]+)`")
    private static let link = rx("(?<!!)\\[([^\\]\\n]+)\\]\\(([^)\\s]+)\\)")
    private static let image = rx("^!\\[[^\\]]*\\]\\(([^)]+)\\)\\s*$")

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard window?.firstResponder === self, event.modifierFlags.intersection([.command, .shift, .option, .control]) == .command,
              let c = event.charactersIgnoringModifiers?.lowercased() else { return super.performKeyEquivalent(with: event) }
        let ctl = MarkdownEditorController(); ctl.textView = self
        switch c {
        case "b": ctl.wrap("**"); return true
        case "i": ctl.wrap("*"); return true
        case "k": ctl.link(); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }

    /// Click on "[ ]" / "[x]" in a checklist line toggles it.
    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        let i = characterIndexForInsertion(at: p)
        let s = string as NSString
        if i <= s.length {
            let line = s.lineRange(for: NSRange(location: min(i, max(s.length - 1, 0)), length: 0))
            let text = s.substring(with: line)
            if text.hasPrefix("- [ ] ") || text.hasPrefix("- [x] ") || text.hasPrefix("- [X] "),
               i >= line.location, i <= line.location + 6 {
                let box = NSRange(location: line.location + 3, length: 1)
                let new = text.hasPrefix("- [ ] ") ? "x" : " "
                if shouldChangeText(in: box, replacementString: new) {
                    textStorage?.replaceCharacters(in: box, with: new)
                    didChangeText()
                }
                return
            }
        }
        super.mouseDown(with: event)
    }

    func restyle() {
        guard let storage = textStorage else { return }
        let s = string as NSString
        let full = NSRange(location: 0, length: s.length)
        let para = NSMutableParagraphStyle(); para.lineSpacing = 3; para.paragraphSpacing = 6
        storage.beginEditing()
        storage.setAttributes([.font: base, .foregroundColor: NSColor.labelColor, .paragraphStyle: para], range: full)
        images.removeAll()

        s.enumerateSubstrings(in: full, options: [.byLines, .substringNotRequired]) { _, lineRange, _, _ in
            let line = s.substring(with: lineRange)
            func dim(_ len: Int) { storage.addAttribute(.foregroundColor, value: self.faded, range: NSRange(location: lineRange.location, length: min(len, lineRange.length))) }
            if let (level, marker) = [("### ", 3), ("## ", 2), ("# ", 1)].first(where: { line.hasPrefix($0.0) }).map({ ($0.1, $0.0.count) }) {
                let size: CGFloat = [1: 27, 2: 21, 3: 17][level]!
                let p = NSMutableParagraphStyle(); p.paragraphSpacingBefore = level == 1 ? 6 : 10; p.paragraphSpacing = 6
                storage.addAttributes([.font: NSFont.systemFont(ofSize: size, weight: level == 1 ? .bold : .semibold), .paragraphStyle: p], range: lineRange)
                dim(marker)
            } else if line.hasPrefix("- [ ] ") || line.hasPrefix("- [x] ") || line.hasPrefix("- [X] ") {
                let done = !line.hasPrefix("- [ ] ")
                storage.addAttribute(.foregroundColor, value: NSColor(Brand.red), range: NSRange(location: lineRange.location, length: 5))
                if done {
                    let rest = NSRange(location: lineRange.location + 6, length: max(0, lineRange.length - 6))
                    storage.addAttributes([.strikethroughStyle: NSUnderlineStyle.single.rawValue, .foregroundColor: NSColor.secondaryLabelColor], range: rest)
                }
            } else if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                storage.addAttributes([.foregroundColor: NSColor(Brand.red), .font: NSFont.systemFont(ofSize: 15, weight: .bold)],
                                      range: NSRange(location: lineRange.location, length: 1))
                let p = NSMutableParagraphStyle(); p.headIndent = 14; p.lineSpacing = 3; p.paragraphSpacing = 4
                storage.addAttribute(.paragraphStyle, value: p, range: lineRange)
            } else if line.hasPrefix("> ") {
                storage.addAttributes([.foregroundColor: NSColor.secondaryLabelColor,
                                       .font: NSFontManager.shared.convert(self.base, toHaveTrait: .italicFontMask)], range: lineRange)
                dim(2)
            } else if line == "---" || line == "***" {
                storage.addAttribute(.foregroundColor, value: self.faded, range: lineRange)
            } else if let m = Self.image.firstMatch(in: s as String, range: lineRange) {
                // Screenshot line: tiny, faded; the image itself is drawn underneath.
                storage.addAttributes([.font: NSFont.systemFont(ofSize: 10), .foregroundColor: self.faded], range: lineRange)
                let path = s.substring(with: m.range(at: 1))
                if let img = Self.loadImage(path) {
                    let avail = self.bounds.width > 100 ? self.bounds.width - self.textContainerInset.width * 2 - 10 : 600
                    let maxW = min(680, max(200, avail))
                    let scale = min(1, maxW / max(img.size.width, 1))
                    let size = NSSize(width: img.size.width * scale, height: img.size.height * scale)
                    let p = NSMutableParagraphStyle(); p.paragraphSpacing = size.height + 16
                    storage.addAttribute(.paragraphStyle, value: p, range: lineRange)
                    self.images.append((lineRange.location, img, size))
                }
            }
        }

        func each(_ re: NSRegularExpression, _ body: (NSTextCheckingResult) -> Void) {
            re.enumerateMatches(in: s as String, range: full) { m, _, _ in if let m { body(m) } }
        }
        func fadeMarkers(_ m: NSTextCheckingResult, _ n: Int) {
            storage.addAttribute(.foregroundColor, value: faded, range: NSRange(location: m.range.location, length: n))
            storage.addAttribute(.foregroundColor, value: faded, range: NSRange(location: m.range.location + m.range.length - n, length: n))
        }
        each(Self.bold) { m in
            let f = (storage.attribute(.font, at: m.range.location, effectiveRange: nil) as? NSFont) ?? base
            storage.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask), range: m.range)
            fadeMarkers(m, 2)
        }
        each(Self.italic) { m in
            let f = (storage.attribute(.font, at: m.range.location, effectiveRange: nil) as? NSFont) ?? base
            storage.addAttribute(.font, value: NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask), range: m.range)
            fadeMarkers(m, 1)
        }
        each(Self.strike) { m in
            storage.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: m.range)
            fadeMarkers(m, 2)
        }
        each(Self.code) { m in
            storage.addAttributes([.font: NSFont.monospacedSystemFont(ofSize: 13.5, weight: .regular),
                                   .backgroundColor: NSColor.quaternaryLabelColor.withAlphaComponent(0.15)], range: m.range)
            fadeMarkers(m, 1)
        }
        each(Self.link) { m in
            let urlRange = m.range(at: 2)
            let url = s.substring(with: urlRange)
            storage.addAttribute(.link, value: url, range: m.range(at: 1))
            storage.addAttributes([.foregroundColor: faded, .font: NSFont.systemFont(ofSize: 11)],
                                  range: NSRange(location: urlRange.location - 2, length: urlRange.length + 3))
            storage.addAttribute(.foregroundColor, value: faded, range: NSRange(location: m.range.location, length: 1))
        }
        storage.endEditing()
        typingAttributes = [.font: base, .foregroundColor: NSColor.labelColor, .paragraphStyle: para]
        needsDisplay = true
    }

    /// Screenshot widths depend on the editor's width, so re-lay them out when it changes.
    private var styledWidth: CGFloat = 0
    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - styledWidth) > 8, !images.isEmpty || styledWidth == 0 {
            styledWidth = newSize.width
            restyle()
        }
    }

    private static func loadImage(_ path: String) -> NSImage? {
        if let c = imageCache[path] { return c }
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : NotesStore.shared.imageURL(for: path)
        guard let img = NSImage(contentsOf: url) else { return nil }
        imageCache[path] = img
        return img
    }

    /// Draws each screenshot in the space left under its Markdown line.
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard let lm = layoutManager, let tc = textContainer else { return }
        for item in images {
            let glyph = lm.glyphIndexForCharacter(at: item.lineStart)
            guard glyph < lm.numberOfGlyphs else { continue }
            var frag = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            frag.origin.x += textContainerOrigin.x
            frag.origin.y += textContainerOrigin.y
            let usedH = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil).height
            let rect = NSRect(x: frag.minX + tc.lineFragmentPadding, y: frag.minY + usedH + 6, width: item.size.width, height: item.size.height)
            guard rect.intersects(dirtyRect) else { continue }
            NSGraphicsContext.saveGraphicsState()
            let path = NSBezierPath(roundedRect: rect, xRadius: 10, yRadius: 10)
            path.addClip()
            item.image.draw(in: rect)
            NSGraphicsContext.restoreGraphicsState()
            NSColor.separatorColor.setStroke()
            NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10).stroke()
        }
    }
}
