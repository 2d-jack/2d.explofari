import AppKit
import SwiftUI
import WebKit

// MARK: - Colour helpers

extension NSColor {
    var luminance: CGFloat {
        guard let c = usingColorSpace(.sRGB) else { return 0.5 }
        func lin(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * lin(c.redComponent) + 0.7152 * lin(c.greenComponent) + 0.0722 * lin(c.blueComponent)
    }
    var isDark: Bool { luminance < 0.4 }
}

/// One motion language for the whole browser: critically-damped springs (no wobble), quick
/// enough to feel direct, long enough to read.
enum Motion {
    /// Animation speed from Settings: 0 = off, 0.7 = slow, 1 = normal, 1.4 = fast.
    nonisolated(unsafe) static var speed: Double = 1

    /// Any animation, scaled to the user's speed (or none when animations are off).
    static func scaled(_ a: Animation) -> Animation { speed <= 0 ? .linear(duration: 0) : a.speed(speed) }

    static var snappy: Animation { scaled(.spring(response: 0.3, dampingFraction: 0.9)) }
    static var smooth: Animation { scaled(.spring(response: 0.42, dampingFraction: 0.92)) }
    /// How long layout animations run (WebHost holds page layout still for this long).
    /// Sidebar / chat / tab-bar changes: an ease-out with a fixed end (a spring keeps creeping
    /// for a while, which made the page re-lay out every frame at the very end).
    /// Never shorter than 0.36 s, even on Fast: a heavy page (YouTube) needs ~0.3 s to re-lay
    /// itself out, and that swap should land while things are still moving.
    static var layoutSeconds: Double { max(0.42 / max(speed, 0.01), 0.36) }
    static var layout: Animation { speed <= 0 ? .linear(duration: 0) : .timingCurve(0.22, 1, 0.36, 1, duration: layoutSeconds) }
    /// How long the page stays frozen: the layout animation plus a little slack.
    static var layoutDuration: Double { speed <= 0 ? 0.05 : layoutSeconds + 0.06 }
}

// MARK: - Web view host

/// Hosts the selected tab's WKWebView. Only the visible tab's view is in the hierarchy.
/// The GeometryReader reports the *final* size of a layout change right away (SwiftUI animates
/// the hosted view's frame, not the layout), which lets WebHost resize the page once, up front.
struct WebContainer: View {
    let webView: WKWebView?
    var body: some View {
        GeometryReader { g in WebHostView(webView: webView, target: g.size) }
    }
}

struct WebHostView: NSViewRepresentable {
    let webView: WKWebView?
    let target: CGSize

    func makeNSView(context: Context) -> WebHost { WebHost() }

    func updateNSView(_ v: WebHost, context: Context) {
        v.webView = webView
        v.setTarget(target)
    }

    /// Fully flexible: never let the page's current size hold the layout open.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: WebHost, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? 400, height: proposal.height ?? 300)
    }
}


final class WebHost: NSView {
    private static var counter = 0
    let serial: Int
    var webView: WKWebView? { didSet { if oldValue !== webView { attach() } } }

    init() {
        Self.counter += 1
        serial = Self.counter
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        NotificationCenter.default.addObserver(self, selector: #selector(thaw), name: Self.thawed, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(froze), name: Self.frozen, object: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    // MARK: Smooth layout animations
    // When the sidebar / chat / tab bar animate, the page is resized ONCE, to its final size, at
    // the start — hidden under a snapshot of itself, which then fades while the card is still
    // moving. For the rest of the animation the card just reveals or clips the already-final
    // page, so nothing changes when the animation lands (that last-moment re-layout was the
    // flicker). Resizing every frame instead would re-lay the page out ~25 times.
    private static let thawed = Notification.Name("WebHostThawed")
    private static let frozen = Notification.Name("WebHostFrozen")
    private var cover: CALayer?
    private var coverPending = false
    /// Final size of the current layout, from SwiftUI's layout (not the animated frame).
    private var target: CGSize = .zero
    @MainActor private static var frozenUntil = Date.distantPast
    @MainActor static var isFrozen: Bool { Date() < frozenUntil }

    @MainActor static func freeze(for seconds: Double = Motion.layoutDuration) {
        let wasFrozen = isFrozen
        frozenUntil = Date().addingTimeInterval(seconds)
        if !wasFrozen { NotificationCenter.default.post(name: frozen, object: nil) }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.02) {
            MainActor.assumeIsolated { if !isFrozen { NotificationCenter.default.post(name: thawed, object: nil) } }
        }
    }

    private var frozenNow: Bool { MainActor.assumeIsolated { Self.isFrozen } }

    func setTarget(_ size: CGSize) {
        guard size != target else { return }
        target = size
        // Mid-animation and the snapshot is already up: go straight to the new final size.
        if frozenNow, !coverPending { applyTarget() }
    }

    private func applyTarget() {
        guard let wv = webView, wv.superview === self else { return }
        let size = target.width > 10 && target.height > 10 ? target : bounds.size
        guard wv.frame.size != size || wv.frame.origin != .zero else { return }
        CATransaction.begin(); CATransaction.setDisableActions(true)
        wv.frame = CGRect(origin: .zero, size: size)
        CATransaction.commit()
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) {
        guard let wv = webView, wv.superview === self else { return super.resizeSubviews(withOldSize: oldSize) }
        if frozenNow {
            wv.setFrameOrigin(.zero) // its size is managed by applyTarget while animating
        } else {
            wv.frame = bounds
        }
    }

    /// Animation starting: snapshot the page, then resize it underneath to its final size.
    @objc private func froze() {
        guard let wv = webView, wv.superview === self, window != nil, !wv.isHidden, bounds.width > 10, cover == nil else {
            applyTarget(); return
        }
        // Whatever the card uncovers beside a narrower page shows the page's own backdrop.
        layer?.backgroundColor = (wv.underPageBackgroundColor ?? .textBackgroundColor).cgColor
        coverPending = true
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = false
        wv.takeSnapshot(with: config) { [weak self] image, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.coverPending = false
                if let image, self.frozenNow, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
                    self.addCover(cg, background: wv.underPageBackgroundColor)
                }
                self.applyTarget()
                self.fadeCoverWhenPainted()
            }
        }
    }

    private func addCover(_ cg: CGImage, background: NSColor?) {
        let scale = window?.backingScaleFactor ?? 2
        let layer = CALayer()
        layer.frame = bounds
        layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer.backgroundColor = (background ?? .textBackgroundColor).cgColor
        let crisp = CALayer()
        crisp.contents = cg
        crisp.contentsGravity = .topLeft
        crisp.contentsScale = scale
        crisp.frame = layer.bounds
        crisp.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
        layer.addSublayer(crisp)
        CATransaction.begin(); CATransaction.setDisableActions(true)
        self.layer?.addSublayer(layer)
        CATransaction.commit()
        cover = layer
    }

    /// Fade the snapshot once the page has really finished re-laying out at its new width —
    /// heavy sites re-arrange themselves in JavaScript a few hundred ms after a resize, so "two
    /// frames later" was too early. Then swap quickly (a long crossfade shows a ghosted double
    /// image). Capped so a busy page can't hold the snapshot up.
    private static let settleScript = """
    const t0 = performance.now();
    const frame = () => new Promise(r => requestAnimationFrame(r));
    const sig = () => {
      let s = innerWidth + ':' + document.documentElement.scrollHeight;
      for (const [x, y] of [[.2,.25],[.5,.25],[.8,.25],[.2,.6],[.5,.6],[.8,.6],[.5,.9]]) {
        const e = document.elementFromPoint(innerWidth * x, innerHeight * y);
        if (e) { const b = e.getBoundingClientRect(); s += '|' + Math.round(b.left) + ',' + Math.round(b.top) + ',' + Math.round(b.width); }
      }
      return s;
    };
    while (Math.abs(innerWidth - w) > 3 && performance.now() - t0 < 400) await frame();
    await frame(); await frame();
    let last = sig(), stable = 0;
    while (performance.now() - t0 < 750) {
      await new Promise(r => setTimeout(r, 35)); await frame();
      const s = sig();
      if (s === last) { if (++stable >= 2) break; } else { stable = 0; last = s; }
    }
    return 1;
    """

    private func fadeCoverWhenPainted() {
        guard let cover, let wv = webView else { return }
        var faded = false
        let fade = { [weak self] in
            guard !faded else { return }
            faded = true
            if self?.cover === cover { self?.cover = nil }
            // While the card is still moving, a short dissolve hides in the motion. Once it has
            // landed, swap in a single frame: any crossfade there shows two layouts at once
            // (a ghosted double image), which reads as a flicker.
            if self?.frozenNow ?? false {
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.12)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
                CATransaction.setCompletionBlock { cover.removeFromSuperlayer() }
                cover.opacity = 0
                CATransaction.commit()
            } else {
                CATransaction.begin(); CATransaction.setDisableActions(true)
                cover.removeFromSuperlayer()
                CATransaction.commit()
            }
        }
        let cssWidth = Double(wv.frame.width) / max(Double(wv.pageZoom), 0.1)
        wv.callAsyncJavaScript(Self.settleScript, arguments: ["w": cssWidth], in: nil, in: WebEngine.shared.appWorld) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { fade() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) { fade() }
    }

    /// Animation finished: the page is normally already at this size, so this is a no-op.
    @objc private func thaw() {
        guard let wv = webView, wv.superview === self else { return }
        if wv.frame != bounds {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            wv.frame = bounds
            CATransaction.commit()
        }
        // A cover still up here is waiting for the page to settle; fadeCoverWhenPainted removes it.
    }

    override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); attach() }

    private func attach() {
        subviews.filter { $0 !== webView }.forEach { $0.removeFromSuperview() }
        guard let wv = webView, window != nil, wv.superview !== self else { return }
        if let owner = wv.superview as? WebHost, owner.serial > serial, owner.window != nil { return }
        wv.removeFromSuperview()
        wv.frame = bounds
        wv.autoresizingMask = []          // sized by resizeSubviews (see freeze)
        addSubview(wv)
        DispatchQueue.main.async { wv.window?.makeFirstResponder(wv) }
    }
}

/// Gives SwiftUI views access to their NSWindow.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        DispatchQueue.main.async { if let w = v.window { onWindow(w) } }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// Registers an AppKit anchor so extension popups appear under their toolbar button.
struct PopupAnchor: NSViewRepresentable {
    let id: String
    func makeNSView(context: Context) -> NSView {
        let v = NSView()
        MainActor.assumeIsolated { ExtensionManager.shared.anchors[id] = v }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) { ExtensionManager.shared.anchors[id] = nsView }
}

// MARK: - Small pieces

struct Favicon: View {
    let tab: BrowserTab
    var size: CGFloat = 16

    var body: some View {
        Group {
            if tab.isInternal {
                Image(systemName: "note.text").resizable().scaledToFit().foregroundStyle(Brand.red)
            } else if let img = tab.favicon {
                Image(nsImage: img).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
            } else if tab.url == nil {
                Image(systemName: "sparkle.magnifyingglass").resizable().scaledToFit().foregroundStyle(.secondary)
            } else {
                ZStack {
                    RoundedRectangle(cornerRadius: size * 0.25, style: .continuous).fill(.quaternary)
                    Text(String((tab.host ?? "?").replacingOccurrences(of: "www.", with: "").prefix(1)).uppercased())
                        .font(.system(size: size * 0.6, weight: .bold, design: .rounded)).foregroundStyle(.secondary)
                }
            }
        }
        .frame(width: size, height: size)
        .opacity(tab.isHibernated && tab.url != nil ? 0.55 : 1)
    }
}

extension Image {
    /// One look for every toolbar icon: 13 pt medium in a 28×28 hit area, vertically centred.
    func toolbarGlyph(_ style: AnyShapeStyle = AnyShapeStyle(.secondary)) -> some View {
        self.font(.system(size: 13, weight: .medium))
            .symbolRenderingMode(.monochrome)
            .imageScale(.medium)
            .foregroundStyle(style)
            .frame(width: 28, height: 28)
            .contentShape(Rectangle())
    }
}

struct IconButton: View {
    let symbol: String
    var help: String = ""
    var active = false
    var size: CGFloat = 28
    let action: () -> Void
    @StateVar private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(width: size, height: size)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.primary.opacity(hover ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(help)
        .onHover { h in withAnimation(Motion.scaled(.easeOut(duration: 0.12))) { hover = h } }
    }
}

struct Toast: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.callout.weight(.medium))
            .padding(.horizontal, 16).padding(.vertical, 9)
            .glassEffect(.regular, in: Capsule())
            .transition(.move(edge: .bottom).combined(with: .opacity).combined(with: .scale(scale: 0.9)))
    }
}

/// Thin loading bar.
struct ProgressLine: View {
    let tab: BrowserTab?
    var body: some View {
        GeometryReader { g in
            if let tab, tab.isLoading {
                Capsule().fill(.tint)
                    .frame(width: max(24, g.size.width * tab.progress), height: 2.5)
                    .animation(Motion.scaled(.easeOut(duration: 0.25)), value: tab.progress)
                    .transition(.opacity)
            }
        }
        .frame(height: 2.5)
        .allowsHitTesting(false)
    }
}

/// "Save password?" banner shown after a login form is submitted.
struct SavePasswordBanner: View {
    let tab: BrowserTab
    let credential: PendingCredential

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill").font(.title3).foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Save password for \(credential.host)?").font(.callout.weight(.semibold))
                Text(credential.user.isEmpty ? "No username" : credential.user).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 12)
            Button("Never") { PasswordManager.shared.setNever(credential.host); dismiss() }
            Button("Not Now") { dismiss() }
            Button("Save") {
                PasswordManager.shared.save(credential, share: tab.store?.shareID)
                tab.hasSavedPassword = true
                tab.store?.flash("Password saved to Keychain")
                dismiss()
            }.buttonStyle(.glassProminent)
        }
        .controlSize(.small)
        .padding(.horizontal, 14).padding(.vertical, 10)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .frame(maxWidth: 560)
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private func dismiss() { withAnimation(Motion.snappy) { tab.pendingCredential = nil } }
}

/// `@State` resolves to a SwiftUI macro whose plugin ships only with full Xcode; this alias
/// uses the classic property wrapper so Halo builds with just the Command Line Tools.
typealias StateVar<Value> = SwiftUI.State<Value>

// MARK: - Lighting effect (loading / thinking)

/// A drifting mesh of light: deep navy at the top, periwinkle haze in the middle and a
/// pink/crimson glow rising from the bottom. Only shown while something is loading, and
/// capped at 30 fps so it stays cheap; when nothing loads, nothing animates.
struct LightingEffect: View {
    var intensity: Double = 1
    var speed: Double = 1

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate * speed
            let w1 = Float(sin(t * 0.9) * 0.18), w2 = Float(cos(t * 0.7) * 0.2), w3 = Float(sin(t * 1.3 + 1) * 0.15)
            MeshGradient(
                width: 3, height: 3,
                points: [
                    [0, 0], [0.5 + w1 * 0.5, 0], [1, 0],
                    [0, 0.45 + w2], [0.5 + w3, 0.5 + w1], [1, 0.45 - w2],
                    [0, 1], [0.5 - w1, 1], [1, 1],
                ],
                colors: [
                    Brand.navy, Brand.navy.mix(with: Brand.periwinkle, by: 0.3), Brand.navy,
                    Brand.periwinkle.opacity(0.85), Brand.periwinkle, Brand.plum.mix(with: Brand.periwinkle, by: 0.5),
                    Brand.crimson, Color(hex: 0xF0609A), Brand.red,
                ],
                smoothsColors: true
            )
            .opacity(intensity)
        }
    }
}

// MARK: - Wordmark

/// "2d" in solid brand red, ".explofari" in the brand gradient, set in Dirtyline when that font
/// is available. `glow` (0…1) is driven by the new-tab animation: it flares once, then rests at 0.
struct Wordmark: View {
    var size: CGFloat = 64
    var glow: Double = 0

    var body: some View {
        HStack(spacing: 0) {
            Text("2d").foregroundStyle(Brand.red)
            Text(".explofari")
                .foregroundStyle(LinearGradient(colors: [Brand.red, Brand.crimson, Brand.plum, Color(hex: 0x3A4E7A)],
                                                startPoint: .leading, endPoint: .trailing))
                .shadow(color: Brand.crimson.opacity(0.85 * glow), radius: size * 0.3 * glow)
                .shadow(color: Brand.red.opacity(0.5 * glow), radius: size * 0.1)
        }
        .font(BrandFont.wordmark(size: size))
        .tracking(BrandFont.isCustom ? 0 : -size * 0.02)
        .compositingGroup()
    }
}

/// The wordmark typeface: Dirtyline 36Daysoftype 2022 when it's installed on this Mac, otherwise
/// SF Rounded Heavy. It is deliberately not bundled — its licence covers desktop/web use only and
/// embedding it in an app needs a custom licence from Dirtyline Studio.
enum BrandFont {
    @MainActor static let customName: String? =
        NSFontManager.shared.availableFonts.first { $0.lowercased().contains("dirtyline") }
    @MainActor static var isCustom: Bool { customName != nil }
    @MainActor static func wordmark(size: CGFloat) -> Font {
        if let name = customName { return .custom(name, size: size) }
        return .system(size: size, weight: .heavy, design: .rounded)
    }
}

/// Drag handle on the sidebar's edge.
struct ResizeHandle: View {
    @Binding var width: Double
    var range: ClosedRange<Double> = 200...460
    @StateVar private var hover = false
    @StateVar private var start: Double?

    var body: some View {
        Rectangle().fill(.clear)
            .frame(width: 8)
            .contentShape(Rectangle())
            .overlay(Capsule().fill(.primary.opacity(hover || start != nil ? 0.25 : 0)).frame(width: 3, height: 44))
            .onHover { h in
                hover = h
                if h { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
            }
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { v in
                    if start == nil { start = width }
                    width = min(max((start ?? width) + v.translation.width, range.lowerBound), range.upperBound)
                }
                .onEnded { _ in start = nil })
            .animation(Motion.scaled(.easeOut(duration: 0.15)), value: hover)
    }
}

// MARK: - Favicon colours

enum FaviconPalette {
    /// Up to four distinct, saturated colours from a favicon, ordered by hue.
    static func colors(_ image: NSImage) -> [NSColor] {
        let n = 16
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: n, pixelsHigh: n, bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
        else { return [] }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: n, height: n))
        NSGraphicsContext.restoreGraphicsState()
        var buckets: [Int: (r: CGFloat, g: CGFloat, b: CGFloat, count: Int)] = [:]
        for x in 0..<n { for y in 0..<n {
            guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
            var h: CGFloat = 0, sat: CGFloat = 0, br: CGFloat = 0, a: CGFloat = 0
            c.getHue(&h, saturation: &sat, brightness: &br, alpha: &a)
            guard sat > 0.3, br > 0.25 else { continue }
            let k = Int(h * 12) % 12
            var v = buckets[k] ?? (0, 0, 0, 0)
            v.r += c.redComponent; v.g += c.greenComponent; v.b += c.blueComponent; v.count += 1
            buckets[k] = v
        } }
        return buckets.filter { $0.value.count >= 2 }
            .sorted { $0.value.count > $1.value.count }.prefix(4)
            .sorted { $0.key < $1.key }
            .map { NSColor(srgbRed: $0.value.r / CGFloat($0.value.count), green: $0.value.g / CGFloat($0.value.count),
                           blue: $0.value.b / CGFloat($0.value.count), alpha: 1) }
    }
}

/// Small text-entry dialog used for renaming where there's no inline editor.
@MainActor func promptName(_ title: String, current: String) -> String? {
    let a = NSAlert()
    a.messageText = title
    let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
    field.stringValue = current
    a.accessoryView = field
    a.addButton(withTitle: "Rename"); a.addButton(withTitle: "Cancel")
    a.window.initialFirstResponder = field
    return a.runModal() == .alertFirstButtonReturn ? field.stringValue : nil
}

// MARK: - Apple Intelligence glow

/// A slowly turning Apple Intelligence–coloured ring around a row while the on-device model
/// works on it (renaming a tab or folder). Animates only while active, at most 30 fps.
struct IntelligenceGlow: ViewModifier {
    var active: Bool
    var cornerRadius: CGFloat = 9
    static let colors: [Color] = [Color(hex: 0xFF9F0A), Color(hex: 0xFF375F), Color(hex: 0xBF5AF2),
                                  Color(hex: 0x0A84FF), Color(hex: 0x64D2FF), Color(hex: 0xFF9F0A)]

    func body(content: Content) -> some View {
        content
            .overlay {
                if active {
                    TimelineView(.animation(minimumInterval: 1.0 / 30)) { ctx in
                        let t = ctx.date.timeIntervalSinceReferenceDate
                        let gradient = AngularGradient(colors: Self.colors, center: .center,
                                                       angle: .degrees(t.truncatingRemainder(dividingBy: 2.4) / 2.4 * 360))
                        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        ZStack {
                            shape.strokeBorder(gradient, lineWidth: 5).blur(radius: 5).opacity(0.75)
                            shape.strokeBorder(gradient, lineWidth: 1.5)
                        }
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .animation(Motion.scaled(.easeInOut(duration: 0.4)), value: active)
    }
}

extension View {
    func intelligenceGlow(_ active: Bool, cornerRadius: CGFloat = 9) -> some View {
        modifier(IntelligenceGlow(active: active, cornerRadius: cornerRadius))
    }
}
