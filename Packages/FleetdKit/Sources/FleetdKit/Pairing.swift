import Foundation

/// Why pairing can't go on, in the person's words, with what to do.
public struct PairFailure: Error, Equatable, Sendable, LocalizedError {
    /// The hub's code (`pair_code_expired`, `pair_code_invalid`), or empty for one the app found.
    public let code: String
    public let message: String
    public let fix: String?

    public init(code: String = "", message: String, fix: String? = nil) {
        self.code = code
        self.message = message
        self.fix = fix
    }

    public var errorDescription: String? { message }
    public var recoverySuggestion: String? { fix }
}

/// A paired workspace: where it is, this device's key for it, and its name.
public struct PairedWorkspace: Codable, Equatable, Sendable {
    /// The hub's origin as paired (`http://devbox:4790`): the address this device reaches it at.
    public let hub: String
    public let key: String
    public let hubName: String

    public let cloud: Bool?
    public let invited: Bool?

    public init(hub: String, key: String, hubName: String, cloud: Bool? = nil, invited: Bool? = nil) {
        self.hub = hub
        self.key = key
        self.hubName = hubName
        self.cloud = cloud
        self.invited = invited
    }
}

public enum PairCode {
    /// What a code looks like, said when one isn't.
    public static let shape = "A pairing code is letters and digits in two or more groups of four, like ABCD-2345."

    private static let alphabet = Set("0123456789ABCDEFGHJKMNPQRSTVWXYZ")

    /// A code as typed → `XXXX-XXXX` (more groups for a long one), or nil when it can't be one. Any case, spaces and
    /// dashes anywhere, and the look-alikes Crockford reads as digits (I and L as 1, O as 0), as the hub accepts.
    public static func normalize(_ input: String) -> String? {
        let raw = input.filter { !$0.isWhitespace && $0 != "-" }.uppercased()
            .replacingOccurrences(of: "I", with: "1")
            .replacingOccurrences(of: "L", with: "1")
            .replacingOccurrences(of: "O", with: "0")
        guard raw.count >= 8, raw.count <= 32, raw.count % 4 == 0, raw.allSatisfy(alphabet.contains) else { return nil }
        var groups: [String] = []
        var rest = Substring(raw)
        while !rest.isEmpty {
            groups.append(String(rest.prefix(4)))
            rest = rest.dropFirst(4)
        }
        return groups.joined(separator: "-")
    }

    /// The hub's HTTP origin from what someone typed: `devbox:4790`, `http://…`, or a `ws(s)://…/app` URL. Paths go:
    /// `/pair` sits at the root.
    public static func hubOrigin(_ input: String) -> Result<String, PairFailure> {
        let fail = { (message: String) in Result<String, PairFailure>.failure(PairFailure(message: message, fix: "Use the workspace's address, like http://devbox:4790.")) }
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return fail("Enter your workspace's address.") }
        var scheme: String?
        if let range = trimmed.range(of: "://") {
            let head = trimmed[..<range.lowerBound]
            if let first = head.first, first.isLetter, head.allSatisfy({ $0.isLetter || $0.isNumber || "+.-".contains($0) }) {
                scheme = head.lowercased()
            }
        }
        let web: String
        switch scheme {
        case nil, "http", "ws": web = "http"
        case "https", "wss": web = "https"
        default: return fail("Use an http:// or https:// address.")
        }
        let rest = scheme.map { String(trimmed.dropFirst($0.count + 3)) } ?? trimmed
        guard let url = URLComponents(string: "\(web)://\(rest)"), let host = url.host, !host.isEmpty else {
            return fail("“\(trimmed)” isn't an address.")
        }
        let defaultPort = web == "http" ? 80 : 443
        let port = url.port.flatMap { $0 == defaultPort ? nil : $0 }.map { ":\($0)" } ?? ""
        let shownHost = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        return .success("\(web)://\(shownHost.lowercased())\(port)")
    }
}

/// Both QR codes are read inside Glasses. The phone app owns the fleetd URL scheme.
public enum PairLink: Equatable, Sendable {
    case workspace(hub: String, code: String)
    case cloud(grant: String)

    public enum Paste: Equatable, Sendable {
        case link(PairLink)
        case code(String)
    }

    /// As in shared/phoneLink.ts, the page carries the grant in its fragment only.
    private static func isPhoneLink(_ text: String) -> Bool {
        text.prefixMatch(of: #/(?:https://fleetd\.sh/phone/?#|fleetd://phone(?:[/?#]|$))/#.ignoresCase()) != nil
    }

    private static func phoneGrant(_ text: String) -> String? {
        if let page = text.wholeMatch(of: #/https://fleetd\.sh/phone/?#(fp_[A-Za-z0-9_-]{43})/#) {
            return String(page.1)
        }
        let app = #/fleetd://phone/?\?(?:[^#]*&)?grant=(fp_[A-Za-z0-9_-]{43})(?:[&#]|$)/#.ignoresCase()
        return text.prefixMatch(of: app).map { String($0.1) }
    }

    private static let scanAgain = "Show a new pairing code from your workspace (`fleetd pair`, or the desktop app) and scan it again, or enter the code by hand."

    /// Whether the text is a fleetd pairing link at all, valid or not.
    public static func isPairLink(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if isPhoneLink(t) { return true }
        guard t.hasPrefix("fleetd://pair") else { return false }
        let next = t.dropFirst("fleetd://pair".count).first
        return next == nil || "/?#".contains(next!)
    }

    /// A cloud grant or a workspace code. Damaged links must never fall through to a bare code.
    public static func parse(_ text: String) -> Result<PairLink, PairFailure>? {
        guard isPairLink(text) else { return nil }
        let bad = { (message: String) in Result<PairLink, PairFailure>.failure(PairFailure(message: message, fix: scanAgain)) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if isPhoneLink(trimmed) {
            guard let grant = phoneGrant(trimmed) else {
                return .failure(PairFailure(message: "This QR code is damaged. Show a new one."))
            }
            return .success(.cloud(grant: grant))
        }
        let noFragment = trimmed.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let query = noFragment.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).dropFirst().first.map(String.init) ?? ""
        var params: [String: String] = [:]
        for part in query.split(separator: "&") {
            guard let eq = part.firstIndex(of: "="), eq != part.startIndex else { continue }
            let name = String(part[..<eq]).replacingOccurrences(of: "+", with: " ")
            let value = String(part[part.index(after: eq)...]).replacingOccurrences(of: "+", with: " ")
            guard let n = name.removingPercentEncoding, let v = value.removingPercentEncoding else {
                return bad("This pairing QR code is damaged.")
            }
            params[n] = v
        }
        let hub = params["hub"]?.trimmingCharacters(in: .whitespaces) ?? ""
        let code = params["code"]?.trimmingCharacters(in: .whitespaces) ?? ""
        if hub.isEmpty || code.isEmpty { return bad("This pairing QR code has no workspace address or no code.") }
        switch PairCode.hubOrigin(hub) {
        case .failure(let failure): return .failure(failure)
        case .success(let origin):
            guard let normal = PairCode.normalize(code) else { return bad("This pairing QR code's code isn't a pairing code.") }
            return .success(.workspace(hub: origin, code: normal))
        }
    }

    /// What a paste holds for pairing: a whole link, or a code alone or in the line it was printed in. The code is the
    /// first run of letters and digits joined by dashes whose length could be a code's, taken whole.
    public static func pasted(_ text: String) -> Result<Paste, PairFailure> {
        if let link = parse(text) { return link.map(Paste.link) }
        let runs = text.matches(of: /[A-Za-z0-9]+(?:-[A-Za-z0-9]+)*/).map { String($0.output) }
        guard let run = runs.first(where: { let n = $0.replacingOccurrences(of: "-", with: "").count; return n >= 8 && n <= 32 && n % 4 == 0 }) else {
            return .failure(PairFailure(message: "No pairing link or code on the clipboard."))
        }
        guard let code = PairCode.normalize(run) else { return .failure(PairFailure(message: PairCode.shape)) }
        return .success(.code(code))
    }
}

/// Trades a pairing code for this device's key.
public struct Pairing: Sendable {
    public typealias Send = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    let send: Send

    /// `send`: the HTTP call; the default one refuses redirects, as the code must go to the typed address only.
    public init(send: @escaping Send = Pairing.urlSession) {
        self.send = send
    }

    private static let newScan = "Show a new code from your workspace (`fleetd pair`, or the desktop app) and scan or type it."
    private static let refusedCodes = [
        "pair_code_expired": "This pairing code has expired: a code works for 15 minutes.",
        "pair_code_invalid": "This pairing code was already used, or isn't one this workspace made.",
    ]

    public func pair(hub typedHub: String, code typedCode: String, deviceName: String) async -> Result<PairedWorkspace, PairFailure> {
        let origin: String
        switch PairCode.hubOrigin(typedHub) {
        case .failure(let failure): return .failure(failure)
        case .success(let o): origin = o
        }
        guard let code = PairCode.normalize(typedCode) else {
            return .failure(PairFailure(message: PairCode.shape, fix: "Run `fleetd pair` on your workspace's machine and type the code it prints."))
        }
        guard let url = URL(string: "\(origin)/pair") else { return .failure(PairFailure(message: "“\(origin)” isn't an address.")) }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.httpBody = try? JSONEncoder().encode(["code": code, "deviceName": deviceName])
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await send(request)
        } catch let error as URLError where error.code == .timedOut {
            return .failure(PairFailure(message: "\(origin) didn't answer within 15 s.", fix: Self.reach))
        } catch is RedirectRefused {
            return .failure(PairFailure(message: "\(origin) redirected the pairing to another address.", fix: "Type the workspace's own address: the one `fleetd pair` prints."))
        } catch {
            return .failure(PairFailure(message: "Can't reach \(origin).", fix: Self.reach))
        }
        if let answered = response.url?.absoluteString.lowercased(), answered != url.absoluteString.lowercased() {
            return .failure(PairFailure(message: "\(origin) redirected the pairing to another address.", fix: "Type the workspace's own address: the one `fleetd pair` prints."))
        }
        let body = (try? JSONDecoder().decode(JSONValue.self, from: data)) ?? .null
        if (200..<300).contains(response.statusCode) {
            guard let key = body["key"]?.string, !key.isEmpty, let hubName = body["hubName"]?.string else {
                return .failure(PairFailure(message: "\(origin) answered, but not like a fleetd workspace.", fix: "Check the address is your fleetd workspace's."))
            }
            return .success(PairedWorkspace(hub: origin, key: key, hubName: hubName))
        }
        if let hubCode = body["code"]?.string {
            if let words = Self.refusedCodes[hubCode] { return .failure(PairFailure(code: hubCode, message: words, fix: Self.newScan)) }
            if let message = body["message"]?.string, !message.isEmpty {
                return .failure(PairFailure(code: hubCode, message: message, fix: body["fix"]?.string))
            }
        }
        return .failure(PairFailure(message: "\(origin) answered \(response.statusCode).", fix: "Check the address is your fleetd workspace's."))
    }

    private static let reach = "Check the workspace is running and that this phone can reach it: if it's on your Tailscale network, that Tailscale is on."

    struct RedirectRefused: Error {}

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
            nil
        }
    }

    /// One POST with redirects refused: a 3xx comes back as itself and is refused above.
    public static let urlSession: Send = { request in
        let (data, response) = try await URLSession.shared.data(for: request, delegate: NoRedirects())
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if (300..<400).contains(http.statusCode) { throw RedirectRefused() }
        return (data, http)
    }
}
