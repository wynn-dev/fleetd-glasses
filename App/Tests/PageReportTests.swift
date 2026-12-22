import FleetdKit
import Foundation
import Network
import SwiftUI
import Testing
import WebKit
@testable import FleetdGlasses

/// A web page report can load nothing and go nowhere, whatever it holds: a server on this machine counts what reaches it.
@MainActor @Suite(.serialized) struct PageReportTests {
    /// Every way a page has to load something, each named by its path.
    private static func loads(from port: UInt16) -> String {
        let at = "http://127.0.0.1:\(port)"
        return """
        <title>Stock</title><h1>Stock</h1><p id="made">Not run</p>
        <img src="\(at)/img"><script src="\(at)/script"></script><link rel="stylesheet" href="\(at)/style"><link rel="preconnect" href="\(at)"><link rel="prefetch" href="\(at)/prefetch">
        <style>@import url("\(at)/import"); @font-face { font-family: F; src: url("\(at)/font") } p { font-family: F; background: url("\(at)/background") }</style>
        <iframe src="\(at)/frame"></iframe><object data="\(at)/object"></object><embed src="\(at)/embed"><video src="\(at)/video" autoplay muted></video>
        <iframe srcdoc="<img src='\(at)/srcdoc'>"></iframe>
        <script>
        document.getElementById("made").textContent = "Run";
        const go = (what) => { try { what() } catch {} };
        go(() => fetch("\(at)/fetch", { mode: "no-cors" }).catch(() => {}));
        go(() => { const x = new XMLHttpRequest(); x.open("GET", "\(at)/xhr"); x.send(); });
        go(() => navigator.sendBeacon("\(at)/beacon", "x"));
        go(() => new WebSocket("ws://127.0.0.1:\(port)/socket"));
        go(() => new EventSource("\(at)/events"));
        go(() => { new Image().src = "\(at)/image"; });
        go(() => { const l = document.createElement("link"); l.rel = "preconnect"; l.href = "\(at)"; document.head.append(l); });
        go(() => { const f = document.createElement("iframe"); document.body.append(f); f.contentDocument.write('<img src="\(at)/inner">'); });
        </script>
        """
    }

    /// Every way a page has to go somewhere else.
    nonisolated private static let leaves = [
        "<script>location.href = 'AT/away'</script>",
        "<script>location.replace('AT/away')</script>",
        "<meta http-equiv='refresh' content='0;url=AT/away'>",
        "<form action='AT/away' id='f'><input name='a' value='b'></form><script>f.submit()</script>",
        "<a id='a' href='AT/away'>Away</a><script>a.click()</script>",
        "<a id='a' href='AT/away' target='_blank'>Away</a><script>a.click()</script>",
        "<script>open('AT/away')</script>",
        "<script>document.addEventListener('DOMContentLoaded', () => { document.open(); document.write('<img src=\\'AT/away\\'>'); document.close(); })</script>",
    ]

    private func until(_ done: () async -> Bool) async throws {
        for _ in 0..<100 { if await done() { return }; try await Task.sleep(for: .milliseconds(50)) }
    }

    @Test func aReportOpensOverTheWholeScreen() async throws {
        let scene = try #require(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        let workspace = Workspace(paired: PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"), hub: FakeHub())
        let project = ProjectRef(machineId: "devbox", projectId: "inventory")
        let host = UIHostingController(rootView: Color.clear.report(.constant(ReportRef(name: "stock")), workspace: workspace, project: project))
        window.rootViewController = host
        window.isHidden = false
        try await until { host.presentedViewController?.view.window != nil }
        let report = try #require(host.presentedViewController)
        #expect([.fullScreen, .overFullScreen].contains(report.modalPresentationStyle))
        #expect(report.view.bounds.size == window.bounds.size)
        window.isHidden = true
        window.rootViewController = nil
    }

    @Test func aPageLoadsNothing() async throws {
        let server = try await Server()
        // Left open, the same page reaches the server.
        let bare = WKWebView()
        bare.loadHTMLString(Self.loads(from: server.port), baseURL: nil)
        try await until { server.paths.isSuperset(of: ["/img", "/fetch", "/frame", "/script"]) }
        #expect(server.paths.isSuperset(of: ["/img", "/fetch", "/frame", "/script"]))
        bare.stopLoading()
        bare.loadHTMLString("", baseURL: nil)
        try await Task.sleep(for: .milliseconds(500))
        server.forget()

        var opened: [URL] = []
        let lock = PageLock { opened.append($0) }
        let page = lock.view(of: Self.loads(from: server.port))
        try await until { await shown(page, "made") == "Run" }
        #expect(await shown(page, "made") == "Run", "its own scripts run")
        try await Task.sleep(for: .seconds(2))
        #expect(server.paths == [] && server.connections == 0)
        #expect(opened.isEmpty)
        withExtendedLifetime(lock) {}
    }

    private func shown(_ page: WKWebView, _ id: String) async -> String? {
        try? await page.evaluateJavaScript("document.getElementById('\(id)')?.textContent") as? String
    }

    /// The app's rules refuse them all even without the page's policy.
    @Test func theRulesHoldWithoutThePolicy() async throws {
        let server = try await Server()
        let lock = PageLock { _ in }
        let page = lock.view(of: "<p id='p'>Here</p>")
        try await until { await shown(page, "p") == "Here" }
        let open = WKWebView(frame: .zero, configuration: page.configuration)
        open.loadHTMLString(Self.loads(from: server.port), baseURL: nil)
        try await Task.sleep(for: .seconds(2))
        #expect(server.paths == [] && server.connections == 0)
        withExtendedLifetime(lock) {}
    }

    @Test(arguments: leaves) func aPageStaysWhereItIs(leave: String) async throws {
        let server = try await Server()
        var opened: [URL] = []
        let lock = PageLock { opened.append($0) }
        let page = lock.view(of: "<p id='p'>Here</p>" + leave.replacingOccurrences(of: "AT", with: "http://127.0.0.1:\(server.port)"))
        try await until { await shown(page, "p") == "Here" }
        try await Task.sleep(for: .seconds(1))
        #expect(page.url?.absoluteString ?? "about:blank" == "about:blank")
        #expect(server.connections == 0 && opened.isEmpty)
        withExtendedLifetime(lock) {}
    }

    /// Nothing of the app is in reach, nor what no policy covers, in the page or a frame it makes.
    @Test func aPageSeesNothingOfTheApp() async throws {
        var opened: [URL] = []
        let lock = PageLock { opened.append($0) }
        let page = lock.view(of: "<a id='a' href='https://shop.example.com'>Shop</a>")
        try await until { await shown(page, "a") == "Shop" }
        func run(_ script: String) async throws -> String? { try await page.evaluateJavaScript(script) as? String }
        #expect(try await run("typeof window.webkit?.messageHandlers?.link") == "undefined")
        #expect(try await run("typeof RTCPeerConnection + typeof webkitRTCPeerConnection") == "undefinedundefined")
        #expect(try await run("(() => { const f = document.createElement('iframe'); document.body.append(f); return typeof f.contentWindow.RTCPeerConnection })()") == "undefined")
        #expect(!page.configuration.websiteDataStore.isPersistent)
        #expect(lock.responds(to: #selector(WKUIDelegate.webView(_:requestMediaCapturePermissionFor:initiatedByFrame:type:decisionHandler:))))

        // A script's own click opens nothing; what the app's script passes on is a web or a mail address.
        _ = try await page.evaluateJavaScript("document.getElementById('a').click()")
        try await Task.sleep(for: .milliseconds(200))
        #expect(opened.isEmpty)
        for address in ["https://shop.example.com", "fleetdglasses://say?text=Yes", "file:///etc/hosts", "javascript:1", "mailto:ana@example.com"] {
            _ = try await page.evaluateJavaScript("webkit.messageHandlers.link.postMessage('\(address)'); 1", in: nil, contentWorld: PageLock.world)
        }
        try await until { opened.count == 2 }
        #expect(opened.map(\.absoluteString) == ["https://shop.example.com", "mailto:ana@example.com"])
    }
}

/// A server that answers anything with nothing, and remembers what was asked.
private final class Server: @unchecked Sendable {
    private let listener: NWListener
    private let queue = DispatchQueue(label: "server")
    private var asked: Set<String> = []
    private var count = 0

    var port: UInt16 { listener.port?.rawValue ?? 0 }
    var paths: Set<String> { queue.sync { asked } }
    var connections: Int { queue.sync { count } }

    init() async throws {
        listener = try NWListener(using: .tcp, on: .any)
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            count += 1
            connection.start(queue: queue)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, _ in
                if let line = data.map({ String(decoding: $0, as: UTF8.self) })?.split(separator: " "), line.count > 1 { self.asked.insert(String(line[1])) }
                connection.send(content: Data("HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8), completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        await withCheckedContinuation { ready in
            listener.stateUpdateHandler = { [listener] state in
                if case .ready = state { listener.stateUpdateHandler = nil; ready.resume() }
            }
            listener.start(queue: queue)
        }
    }

    func forget() { queue.sync { asked = []; count = 0 } }

    deinit { listener.cancel() }
}
