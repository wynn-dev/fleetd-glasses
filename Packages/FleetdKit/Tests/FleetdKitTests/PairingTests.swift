import Foundation
import Testing
@testable import FleetdKit

@Suite struct PairCodeTests {
    @Test func normalizesCodesAsTheHubDoes() {
        #expect(PairCode.normalize("abcd 2345") == "ABCD-2345")
        #expect(PairCode.normalize(" ab-cd-23-45 ") == "ABCD-2345")
        // Crockford's look-alikes read as digits.
        #expect(PairCode.normalize("ILO0-2345") == "1100-2345")
        #expect(PairCode.normalize("ABCD2345EFGH6789") == "ABCD-2345-EFGH-6789")
    }

    @Test func refusesWhatCantBeACode() {
        #expect(PairCode.normalize("ABCD-234") == nil)
        #expect(PairCode.normalize("ABCU-2345") == nil)
        #expect(PairCode.normalize("ABCD") == nil)
        #expect(PairCode.normalize(String(repeating: "A", count: 36)) == nil)
    }

    @Test func readsTheHubsOriginFromWhatWasTyped() throws {
        #expect(try PairCode.hubOrigin("devbox:4790").get() == "http://devbox:4790")
        #expect(try PairCode.hubOrigin("  http://devbox:4790/pair ").get() == "http://devbox:4790")
        #expect(try PairCode.hubOrigin("wss://hub.example.com/app").get() == "https://hub.example.com")
        #expect(try PairCode.hubOrigin("HTTP://DevBox:80").get() == "http://devbox")
        #expect(try PairCode.hubOrigin("100.64.0.7:4790").get() == "http://100.64.0.7:4790")
        #expect(throws: PairFailure.self) { try PairCode.hubOrigin("ftp://devbox").get() }
        #expect(throws: PairFailure.self) { try PairCode.hubOrigin("  ").get() }
    }
}

@Suite struct PairLinkTests {
    @Test func readsAPairingLink() throws {
        let link = try #require(PairLink.parse("fleetd://pair?hub=http%3A%2F%2Fdevbox%3A4790&code=abcd-2345"))
        #expect(try link.get() == .workspace(hub: "http://devbox:4790", code: "ABCD-2345"))
    }

    @Test func ignoresTextThatIsntALink() {
        #expect(PairLink.parse("https://example.com/pair?code=ABCD-2345") == nil)
        #expect(PairLink.parse("fleetd://pairing") == nil)
    }

    @Test func saysWhatIsWrongWithABrokenLink() throws {
        let missing = try #require(PairLink.parse("fleetd://pair?hub=http%3A%2F%2Fdevbox%3A4790"))
        guard case .failure(let failure) = missing else { Issue.record("a link with no code paired"); return }
        #expect(failure.message == "This pairing QR code has no workspace address or no code.")
        guard case .failure(let badCode)? = PairLink.parse("fleetd://pair?hub=devbox%3A4790&code=nope") else { Issue.record("a bad code passed"); return }
        #expect(badCode.message == "This pairing QR code's code isn't a pairing code.")
    }

    @Test func takesALinkOrACodeFromAPaste() throws {
        let link = try PairLink.pasted("fleetd://pair?hub=http%3A%2F%2Fdevbox%3A4790&code=ABCD-2345").get()
        #expect(link == .link(.workspace(hub: "http://devbox:4790", code: "ABCD-2345")))
        // A code alone, in the line `fleetd pair` prints it in.
        let code = try PairLink.pasted("Pairing code: wxyz-6789 (works once, for 15 minutes)").get()
        #expect(code == .code("WXYZ-6789"))
        #expect(throws: PairFailure.self) { try PairLink.pasted("nothing here").get() }
    }
}

/// Records the pairing request and answers it as told.
private final class FakeHTTP: @unchecked Sendable {
    var request: URLRequest?
    let status: Int
    let body: String
    let answeredURL: String?

    init(status: Int, body: String, answeredURL: String? = nil) {
        self.status = status
        self.body = body
        self.answeredURL = answeredURL
    }

    var send: Pairing.Send {
        { request in
            self.request = request
            let url = self.answeredURL.flatMap(URL.init(string:)) ?? request.url!
            return (Data(self.body.utf8), HTTPURLResponse(url: url, statusCode: self.status, httpVersion: nil, headerFields: nil)!)
        }
    }
}

@Suite struct PairingTests {
    @Test func tradesTheCodeForAKey() async throws {
        let http = FakeHTTP(status: 200, body: #"{"key":"fld_example_key","hubName":"Acme"}"#)
        let link = PairLink.workspace(hub: "devbox:4790", code: "abcd 2345")
        let credentials = try await Pairing(send: http.send).pair(link, deviceName: "iPhone").get()
        #expect(credentials.account == nil)
        #expect(credentials.otherTeams.isEmpty)
        #expect(credentials.active == PairedWorkspace(hub: "http://devbox:4790", key: "fld_example_key", hubName: "Acme"))
        let request = try #require(http.request)
        #expect(request.url?.absoluteString == "http://devbox:4790/pair")
        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "authorization") == nil)
        let body = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
        #expect(body == ["code": "ABCD-2345", "deviceName": "iPhone"])
    }

    @Test func saysAnExpiredCodeInThePersonsWords() async {
        let http = FakeHTTP(status: 400, body: #"{"code":"pair_code_expired","message":"pair code expired"}"#)
        let result = await Pairing(send: http.send).pair(hub: "http://devbox:4790", code: "ABCD-2345", deviceName: "iPhone")
        guard case .failure(let failure) = result else { Issue.record("an expired code paired"); return }
        #expect(failure.code == "pair_code_expired")
        #expect(failure.message == "This pairing code has expired: a code works for 15 minutes.")
    }

    @Test func passesOnTheHubsOwnRefusal() async {
        let http = FakeHTTP(status: 403, body: #"{"code":"pair_closed","message":"Pairing is off on this workspace.","fix":"Turn it on in Settings."}"#)
        let result = await Pairing(send: http.send).pair(hub: "http://devbox:4790", code: "ABCD-2345", deviceName: "iPhone")
        #expect(result == .failure(PairFailure(code: "pair_closed", message: "Pairing is off on this workspace.", fix: "Turn it on in Settings.")))
    }

    @Test func refusesAnAnswerFromAnotherAddress() async {
        let http = FakeHTTP(status: 200, body: #"{"key":"k","hubName":"Elsewhere"}"#, answeredURL: "http://elsewhere:80/pair")
        let result = await Pairing(send: http.send).pair(hub: "http://devbox:4790", code: "ABCD-2345", deviceName: "iPhone")
        guard case .failure(let failure) = result else { Issue.record("a redirected pairing was taken"); return }
        #expect(failure.message.contains("redirected"))
    }

    @Test func refusesAnAnswerThatIsntAWorkspaces() async {
        let http = FakeHTTP(status: 200, body: "<html>hello</html>")
        let result = await Pairing(send: http.send).pair(hub: "http://devbox:4790", code: "ABCD-2345", deviceName: "iPhone")
        guard case .failure(let failure) = result else { Issue.record("a web page paired"); return }
        #expect(failure.message == "http://devbox:4790 answered, but not like a fleetd workspace.")
    }

    @Test func neverCallsWithACodeThatCantBeOne() async {
        let http = FakeHTTP(status: 200, body: "{}")
        let result = await Pairing(send: http.send).pair(hub: "http://devbox:4790", code: "1234", deviceName: "iPhone")
        guard case .failure(let failure) = result else { Issue.record("a short code paired"); return }
        #expect(failure.message == PairCode.shape)
        #expect(http.request == nil)
    }
}

@Suite struct CloudPairingTests {
    private let grant = "fp_" + String(repeating: "Ab_-", count: 10) + "234"

    @Test func readsBothPhoneLinksFromScanAndPaste() throws {
        for text in [
            " https://fleetd.sh/phone#\(grant)\n",
            "https://fleetd.sh/phone/#\(grant)",
            "fleetd://phone?grant=\(grant)",
            "FLEETD://PHONE/?x=1&grant=\(grant)&y=2#end",
        ] {
            #expect(PairLink.isPairLink(text))
            #expect(try PairLink.parse(text)?.get() == .cloud(grant: grant))
            #expect(try PairLink.pasted(text).get() == .link(.cloud(grant: grant)))
        }
    }

    @Test func rejectsDamagedGrantsEvenWhenTheyContainABareCode() {
        for text in [
            "https://fleetd.sh/phone#\(grant.dropLast())",
            "https://fleetd.sh/phone#\(grant)!",
            "https://fleetd.sh/phone#fp_ABCD-2345",
            "fleetd://phone?grant=\(grant)+",
            "fleetd://phone?x=1#&grant=\(grant)",
            "fleetd://phone?grant=fp_" + String(repeating: ".", count: 43),
            "fleetd://pair?hub=%ZZ&code=ABCD-2345",
        ] {
            #expect(PairLink.isPairLink(text))
            #expect(throws: PairFailure.self) { try PairLink.pasted(text).get() }
        }
        #expect(PairLink.parse("http://fleetd.sh/phone#\(grant)") == nil)
        #expect(PairLink.parse("https://fleetd.sh/phone?grant=\(grant)") == nil)
        #expect(PairLink.parse("fleetd://phones?grant=\(grant)") == nil)
    }

    @Test(arguments: [true, false])
    func handoffOpensThePickedTeamOrFallsBackToTheFirstPairedTeam(pickAvailable: Bool) async throws {
        let grant = self.grant
        let pairer = Pairing { request in
            let url = try #require(request.url)
            #expect(request.httpMethod == "POST")
            #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let body = try JSONDecoder().decode([String: String].self, from: try #require(request.httpBody))
            let json: String
            var status = 200
            switch url.absoluteString {
            case "https://accounts.fleetd.dev/v1/app/handoff":
                #expect(request.timeoutInterval == 20)
                #expect(body == ["grant": grant, "deviceName": "Glasses"])
                json = #"""
                {"email":"fixture","picked":"2","teams":[
                  {"id":"1","name":"A","url":"https://a.fleetd.dev","pairingCode":"ABCD-2345"},
                  {"id":"2","name":"B","url":"https://b.fleetd.dev/","pairingCode":"WXYZ6789","made":false}
                ]}
                """#
            case "https://a.fleetd.dev/pair":
                #expect(body == ["code": "ABCD-2345", "deviceName": "Glasses"])
                json = #"{"key":"first","hubName":"a"}"#
            case "https://b.fleetd.dev/pair":
                #expect(body == ["code": "WXYZ-6789", "deviceName": "Glasses"])
                status = pickAvailable ? 200 : 400
                json = pickAvailable ? #"{"key":"second","hubName":"b"}"# : #"{"code":"pair_code_invalid"}"#
            default:
                Issue.record("Unexpected request")
                throw URLError(.badURL)
            }
            return (Data(json.utf8), HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        let credentials = try await pairer.pair(.cloud(grant: grant), deviceName: "Glasses").get()
        if pickAvailable {
            #expect(credentials.active == PairedWorkspace(hub: "https://b.fleetd.dev", key: "second", hubName: "B", cloud: true, invited: true))
            #expect(credentials.otherTeams.map(\.key) == ["first"])
        } else {
            #expect(credentials.active.key == "first")
            #expect(credentials.otherTeams.isEmpty)
        }
        #expect(credentials.account?.email == "fixture")
        #expect(credentials.account?.sessionId == "")
        let saved = String(decoding: try JSONEncoder().encode(credentials), as: UTF8.self)
        #expect(!saved.contains(grant))
        #expect(!saved.contains("pairingCode"))
    }

    @Test func aUsedOrExpiredGrantAsksForAFreshCode() async {
        let http = FakeHTTP(status: 410, body: #"{"code":"handoff_refused","message":"used"}"#)
        let result = await Pairing(send: http.send).pair(.cloud(grant: grant), deviceName: "Glasses")
        #expect(result == .failure(PairFailure(code: "handoff_refused", message: "That code expired. Show a fresh one on your computer and scan again.")))
    }

    @Test func refusesUntrustedTeamOriginsAndMalformedAnswersBeforeSendingACode() async {
        for address in ["http://a.fleetd.dev", "https://fleetd.sh", "https://a.fleetd.dev/path", "https://a.fleetd.dev@fleetd.sh"] {
            let body = #"{"email":"fixture","teams":[{"id":"1","name":"A","url":"\#(address)","pairingCode":"ABCD-2345"}]}"#
            let http = FakeHTTP(status: 200, body: body)
            let result = await Pairing(send: http.send).pair(.cloud(grant: grant), deviceName: "Glasses")
            guard case .failure = result else { Issue.record("Unsafe origin accepted"); return }
            #expect(http.request?.url?.path == "/v1/app/handoff")
        }
        let http = FakeHTTP(status: 200, body: #"{"email":"fixture","teams":[{"id":"1","name":"A","url":"https://a.fleetd.dev","pairingCode":"ABCD-2345"},{}]}"#)
        let result = await Pairing(send: http.send).pair(.cloud(grant: grant), deviceName: "Glasses")
        guard case .failure = result else { Issue.record("Malformed answer accepted"); return }
        #expect(http.request?.url?.path == "/v1/app/handoff")
    }
}
