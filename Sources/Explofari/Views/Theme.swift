import AppKit
import SwiftUI

/// Turns a website's colour into calm chrome colours that fit the current light/dark mode.
/// The raw site colour is never painted directly: its hue is kept, but saturation and
/// brightness are pinned to ranges that look right in each mode.
enum Theme {
    /// Neutral window colours the tint is mixed into.
    static func base(_ scheme: ColorScheme) -> NSColor {
        scheme == .dark ? NSColor(srgbRed: 0.105, green: 0.105, blue: 0.115, alpha: 1)
                        : NSColor(srgbRed: 0.945, green: 0.945, blue: 0.955, alpha: 1)
    }

    private static func hsb(_ c: NSColor) -> (h: CGFloat, s: CGFloat, b: CGFloat)? {
        guard let rgb = c.usingColorSpace(.sRGB) else { return nil }
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        rgb.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        return (h, s, b)
    }

    /// The page card behind the toolbar and the new-tab page.
    static func card(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(nsColor: NSColor(srgbRed: 0.135, green: 0.128, blue: 0.13, alpha: 1)) : .white
    }

    /// The tab's own colour (selected tab highlight): clearly the site's hue, mode-adapted.
    static func tab(_ c: NSColor?, _ scheme: ColorScheme) -> Color? {
        guard let c, let v = hsb(c), v.s > 0.12 else { return nil } // greys/whites: no tint
        return scheme == .dark
            ? Color(hue: v.h, saturation: min(v.s, 0.6) * 0.85, brightness: 0.42)
            : Color(hue: v.h, saturation: min(v.s, 0.55) * 0.55, brightness: 0.93)
    }

    /// "Match the website": the page's own colour, nudged slightly so the sidebar still reads as
    /// chrome. Dark pages give a dark sidebar, light pages a light one.
    static func matched(_ c: NSColor) -> Color {
        guard let rgb = c.usingColorSpace(.sRGB) else { return Color(nsColor: c) }
        let toward: NSColor = rgb.isDark ? .black : .white
        return Color(nsColor: rgb.blended(withFraction: rgb.isDark ? 0.12 : 0.18, of: toward) ?? rgb)
    }

    /// Sidebar / top bar background: the neutral base with a subtle wash of the tab's hue.
    static func chrome(_ c: NSColor?, _ scheme: ColorScheme, strength: Double = 1) -> Color {
        let base = base(scheme)
        guard let c, let v = hsb(c), v.s > 0.12 else { return Color(nsColor: base) }
        let tint = scheme == .dark
            ? NSColor(hue: v.h, saturation: min(v.s, 0.55), brightness: 0.32, alpha: 1)
            : NSColor(hue: v.h, saturation: min(v.s, 0.45), brightness: 0.96, alpha: 1)
        let amount = (scheme == .dark ? 0.22 : 0.30) * strength
        return Color(nsColor: base.blended(withFraction: amount, of: tint) ?? base)
    }
}

/// One vertical grid for the window's top row. Everything along the top — traffic lights,
/// sidebar buttons, the toolbar inside the page card, the chat header — is centred on
/// `centerY`, so it all sits on a single line like Dia.
enum ChromeMetrics {
    /// Height of the (transparent) unified title bar; macOS centres the traffic lights in it.
    static let titleBarHeight: CGFloat = 52
    static let centerY: CGFloat = titleBarHeight / 2
    /// The page card starts this far from the top of the window…
    static let cardTop: CGFloat = 6
    /// …so its toolbar is this tall to put its centre on `centerY`.
    static let toolbarHeight: CGFloat = (centerY - cardTop) * 2
    /// Space the traffic lights need when the card reaches the window's left edge.
    static let trafficLightsWidth: CGFloat = 78
}
