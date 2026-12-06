import AppKit
import SwiftUI
import WebKit

/// Builds configured web views and applies privacy features to them.
@MainActor
final class WebEngine {
    static let shared = WebEngine()

    /// The browser's isolated JavaScript world (page scripts can't see or tamper with it).
    let appWorld = WKContentWorld.world(name: "Explofari")
    private let sessionSeed = UInt32.random(in: 1...UInt32.max)

    private init() {}

    func makeWebView(for tab: BrowserTab, store: BrowserStore, configuration: WKWebViewConfiguration?) -> WKWebView {
        let config = configuration ?? baseConfiguration(for: store)
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = tab
        wv.uiDelegate = tab
        wv.allowsBackForwardNavigationGestures = true
        wv.allowsMagnification = true
        wv.isInspectable = true
        return wv
    }

    func baseConfiguration(for store: BrowserStore) -> WKWebViewConfiguration {
        let c = WKWebViewConfiguration()
        c.websiteDataStore = store.dataStore
        // Present as Safari so sites treat the browser like Safari (and fingerprint like a crowd of Safari users).
        c.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        c.preferences.isElementFullscreenEnabled = true
        c.preferences.isFraudulentWebsiteWarningEnabled = true
        c.defaultWebpagePreferences.allowsContentJavaScript = true
        if #available(macOS 27.0, *) {
            c.defaultWebpagePreferences.globalPrivacyControlEnabled = Settings.shared.globalPrivacyControl || store.isPrivate
        }
        c.mediaTypesRequiringUserActionForPlayback = []
        c.allowsAirPlayForMediaPlayback = true
        let ucc = WKUserContentController()
        ucc.add(ScriptBridge.shared, contentWorld: appWorld, name: "halo")
        installScripts(ucc, isPrivate: store.isPrivate)
        ContentBlocker.shared.activeLists.forEach(ucc.add)
        c.userContentController = ucc
        if store.extensionsEnabled { c.webExtensionController = ExtensionManager.shared.controller }
        return c
    }

    private func installScripts(_ ucc: WKUserContentController, isPrivate: Bool) {
        ucc.removeAllUserScripts()
        if Settings.shared.antiFingerprinting || isPrivate {
            ucc.addUserScript(WKUserScript(source: Scripts.fingerprintShield(seed: sessionSeed),
                                           injectionTime: .atDocumentStart, forMainFrameOnly: false, in: .page))
        }
        ucc.addUserScript(WKUserScript(source: Scripts.editingTracker, injectionTime: .atDocumentStart,
                                       forMainFrameOnly: false, in: appWorld))
        if Settings.shared.youtubeSpatial {
            ucc.addUserScript(WKUserScript(source: Scripts.youtubeSpatial, injectionTime: .atDocumentStart,
                                           forMainFrameOnly: true, in: appWorld))
        }
        if !isPrivate {
            ucc.addUserScript(WKUserScript(source: Scripts.passwordHelper, injectionTime: .atDocumentEnd,
                                           forMainFrameOnly: false, in: appWorld))
        }
    }

    /// Turns content blocking on/off for a page depending on the per-site allowlist.
    func applyBlocking(to webView: WKWebView, host: String) {
        let ucc = webView.configuration.userContentController
        ucc.removeAllContentRuleLists()
        if !Settings.shared.isAllowlisted(host) {
            ContentBlocker.shared.activeLists.forEach(ucc.add)
        }
    }

    func rulesChanged() { settingsChanged() }

    /// Re-applies scripts and rules to every live web view after a setting changes.
    func settingsChanged() {
        for store in AppState.shared.stores {
            for tab in store.tabs {
                guard let wv = tab.webView else { continue }
                installScripts(wv.configuration.userContentController, isPrivate: store.isPrivate)
                applyBlocking(to: wv, host: tab.host ?? "")
            }
        }
    }

    static func errorPage(title: String, message: String, url: String) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        }
        return """
        <!doctype html><meta charset=utf-8><meta name="color-scheme" content="light dark">
        <style>body{font:15px -apple-system;display:grid;place-items:center;height:90vh;margin:0;color:#888}
        h1{font-weight:600;font-size:22px;color:CanvasText}div{max-width:480px;text-align:center}code{opacity:.6;word-break:break-all}</style>
        <div><h1>\(esc(title))</h1><p>\(esc(message))</p><code>\(esc(url))</code></div>
        """
    }
}

/// Receives messages from the browser's isolated content world.
@MainActor
final class ScriptBridge: NSObject, WKScriptMessageHandler {
    static let shared = ScriptBridge()

    func userContentController(_ ucc: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let type = body["type"] as? String,
              let webView = message.webView, let tab = AppState.shared.tab(for: webView) else { return }
        // Trust the frame's real origin, never anything the page claims.
        let host = message.frameInfo.securityOrigin.host
        switch type {
        case "editing":
            tab.isEditingText = body["value"] as? Bool ?? false
        case "atTop":
            if message.frameInfo.isMainFrame { tab.atTop = body["value"] as? Bool ?? true }
        case "credentials":
            guard tab.store?.isPrivate == false,
                  let user = body["user"] as? String, let password = body["password"] as? String, !password.isEmpty, !host.isEmpty,
                  !PasswordManager.shared.isNever(host),
                  !PasswordManager.shared.credentials(for: host, share: tab.store?.shareID).contains(where: { $0.user == user && $0.password == password })
            else { return }
            withAnimation(Motion.scaled(.spring)) { tab.pendingCredential = PendingCredential(host: host, user: user, password: password) }
        default: break
        }
    }
}
