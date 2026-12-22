import SwiftUI
import WebKit

/// A report written as a web page, in the app's only web view. The page may run its own scripts and nothing more: it
/// loads nothing, goes nowhere, keeps nothing, and sees nothing of the app. A link opens outside, and only when a
/// person taps it.
struct PageReport: UIViewRepresentable {
    let html: String
    @Environment(\.openURL) private var openURL

    func makeCoordinator() -> PageLock { PageLock { openURL($0) } }

    func makeUIView(context: Context) -> WKWebView { context.coordinator.view(of: html) }

    func updateUIView(_ view: WKWebView, context: Context) {}
}

/// What shuts a page off. The page's policy and the app's rules each refuse every load, and it is never let off its own
/// address.
@MainActor final class PageLock: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    /// Its own inline scripts, styles, pictures and fonts.
    static let policy = [
        "default-src 'none'", "script-src 'unsafe-inline' 'unsafe-eval'", "style-src 'unsafe-inline'", "img-src data: blob:", "media-src data: blob:", "font-src data:",
        "connect-src 'none'", "frame-src 'none'", "worker-src 'none'", "form-action 'none'", "base-uri 'none'",
    ].joined(separator: "; ")

    /// Where the app's own script lives: the page can't see it, nor what it calls.
    static let world = WKContentWorld.world(name: "links")

    /// A person's tap on a link is told to the app. A tap a script makes isn't one.
    private static let links = """
    addEventListener("click", (event) => {
      const link = event.target instanceof Element ? event.target.closest("a[href]") : null;
      if (!link || link.getAttribute("href").startsWith("#")) return;
      event.preventDefault();
      if (event.isTrusted) webkit.messageHandlers.link.postMessage(link.getAttribute("href"));
    }, true);
    """

    private let open: (URL) -> Void
    private var began = false

    init(open: @escaping (URL) -> Void) { self.open = open }

    func view(of html: String) -> WKWebView {
        let view = WKWebView(frame: .zero, configuration: configuration())
        view.navigationDelegate = self
        view.uiDelegate = self
        view.allowsLinkPreview = false
        view.allowsBackForwardNavigationGestures = false
        Task {
            // No policy covers a connection opened ahead of a load: the rules do. Without them it stays empty.
            guard let rules = try? await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "nothing", encodedContentRuleList: Self.rules) else { return }
            view.configuration.userContentController.add(rules)
            view.loadHTMLString(Self.page(html), baseURL: nil)
        }
        return view
    }

    /// Refuses every address with a host.
    private static let rules = #"[{"trigger":{"url-filter":"^[^:]+://"},"action":{"type":"block"}}]"#

    /// The page behind its policy: one in force first can't be lifted by anything after it.
    static func page(_ html: String) -> String {
        "<!doctype html><meta http-equiv=\"Content-Security-Policy\" content=\"\(policy)\"><meta http-equiv=\"x-dns-prefetch-control\" content=\"off\"><meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">" + html
    }

    private func configuration() -> WKWebViewConfiguration {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        // Without WebRTC, which neither covers, in the page and in any frame it makes.
        configuration.defaultWebpagePreferences.isLockdownModeEnabled = true
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        configuration.userContentController.addUserScript(WKUserScript(source: Self.links, injectionTime: .atDocumentStart, forMainFrameOnly: false, in: Self.world))
        configuration.userContentController.add(self, contentWorld: Self.world, name: "link")
        return configuration
    }

    // MARK: What it asks

    /// The page itself, once, and places in it.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        let address = action.request.url?.absoluteString ?? ""
        if !began, address == "about:blank", action.targetFrame?.isMainFrame == true {
            began = true
            return .allow
        }
        return address.hasPrefix("about:blank#") && action.targetFrame?.isMainFrame == true ? .allow : .cancel
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    func webView(_ webView: WKWebView, decideDeviceOrientationAndMotionPermissionFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo) async -> WKPermissionDecision { .deny }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.name == "link", let url = (message.body as? String).flatMap(URL.init), ["http", "https", "mailto"].contains(url.scheme?.lowercased()) else { return }
        open(url)
    }
}
