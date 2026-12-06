import AppKit
import CoreText
// 2d.explofari icon: deep navy squircle, glowing brand-gradient orbit, "2d" mark.
let out = CommandLine.arguments[1]
func c(_ h: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((h >> 16) & 0xFF) / 255, green: CGFloat((h >> 8) & 0xFF) / 255, blue: CGFloat(h & 0xFF) / 255, alpha: a)
}
let img = NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { r in
    let sq = NSBezierPath(roundedRect: r.insetBy(dx: 100, dy: 100), xRadius: 185, yRadius: 185)
    NSGradient(colors: [c(0x111F35), c(0x1B2A48), c(0x3A1B33)])!.draw(in: sq, angle: -70)
    NSGraphicsContext.current?.saveGraphicsState()
    sq.addClip()
    // bottom glow
    NSGradient(colors: [c(0xF63049, 0.75), c(0xD02752, 0.25), c(0x8A244B, 0)])!
        .draw(fromCenter: NSPoint(x: 512, y: 150), radius: 0, toCenter: NSPoint(x: 512, y: 150), radius: 560, options: [])
    let cx = 512.0, cy = 520.0
    for (w, a) in [(110.0, 0.12), (60.0, 0.3), (26.0, 1.0)] {
        let ring = NSBezierPath(ovalIn: NSRect(x: cx - 270, y: cy - 270, width: 540, height: 540))
        let stroked = NSBezierPath(cgPath: ring.cgPath.copy(strokingWithWidth: w, lineCap: .round, lineJoin: .round, miterLimit: 10))
        NSGradient(colors: [c(0xF63049, a), c(0xD02752, a), c(0x8A244B, a), c(0x8E9CC9, a)])!.draw(in: stroked, angle: 35)
    }
    NSGraphicsContext.current?.restoreGraphicsState()
    let shadow = NSShadow(); shadow.shadowColor = c(0xF63049, 0.9); shadow.shadowBlurRadius = 40; shadow.shadowOffset = .zero
    if let name = NSFontManager.shared.availableFonts.first(where: { $0.lowercased().contains("dirtyline") }),
       let brand = NSFont(name: name, size: 310) {
        // The new-tab wordmark's "2d" in Dirtyline, rendered to pixels (the font itself isn't shipped).
        let mark = NSAttributedString(string: "2d", attributes: [.font: brand, .foregroundColor: NSColor.white, .shadow: shadow])
        let ink = CTLineGetImageBounds(CTLineCreateWithAttributedString(mark), nil)
        mark.draw(at: NSPoint(x: cx - ink.midX, y: cy - ink.midY + brand.descender))
    } else {
        let font = NSFont.systemFont(ofSize: 300, weight: .heavy)
        let rounded = NSFont(descriptor: font.fontDescriptor.withDesign(.rounded) ?? font.fontDescriptor, size: 300) ?? font
        let s = NSAttributedString(string: "2d", attributes: [.font: rounded, .foregroundColor: NSColor.white, .shadow: shadow, .kern: -10])
        let size = s.size()
        s.draw(at: NSPoint(x: cx - size.width / 2, y: cy - size.height / 2 + 10))
    }
    return true
}
let rep = NSBitmapImageRep(data: img.tiffRepresentation!)!
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
