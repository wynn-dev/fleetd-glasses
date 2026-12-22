import Foundation

extension Pairing {
    public func pair(_ link: PairLink, deviceName: String) async -> Result<PairingCredentials, PairFailure> {
        switch link {
        case .workspace(let hub, let code):
            return await pair(hub: hub, code: code, deviceName: deviceName).map { PairingCredentials(active: $0) }
        case .cloud(let grant):
            return await handoff(grant, deviceName: deviceName)
        }
    }

    /// The release phone app's accounts service. Neither the QR code nor a redirect can choose where the grant goes.
    private static let endpoint = URL(string: "https://accounts.fleetd.dev/v1/app/handoff")!
    private static let expired = "That code expired. Show a fresh one on your computer and scan again."
    private static let unreadable = PairFailure(message: "This app couldn't read fleetd's sign-in response.", fix: "Update the app, then try again.")

    private func handoff(_ grant: String, deviceName: String) async -> Result<PairingCredentials, PairFailure> {
        var request = URLRequest(url: Self.endpoint, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONEncoder().encode(["grant": grant, "deviceName": deviceName])
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await send(request)
        } catch {
            return .failure(PairFailure(code: "offline", message: "This phone can't reach fleetd.", fix: "Check your connection, then scan the code again."))
        }
        guard response.url == Self.endpoint else { return .failure(Self.unreadable) }
        let body = try? JSONDecoder().decode(JSONValue.self, from: data)
        guard (200..<300).contains(response.statusCode) else {
            let code = body?["code"]?.string ?? ""
            if response.statusCode == 410 || code == "handoff_refused" {
                return .failure(PairFailure(code: "handoff_refused", message: Self.expired))
            }
            if !code.isEmpty, let message = body?["message"]?.string, (1...500).contains(message.utf16.count) {
                let fix = body?["fix"]?.string.flatMap { (1...500).contains($0.utf16.count) ? $0 : nil }
                return .failure(PairFailure(code: code, message: message, fix: fix))
            }
            return .failure(PairFailure(message: "fleetd's sign-in answered HTTP \(response.statusCode).", fix: "Try again in a moment."))
        }

        // shared/accounts.ts readHandoff validates the entire response before spending any team's code.
        guard let email = body?["email"]?.string, (3...320).contains(email.utf16.count),
              case .array(let rows) = body?["teams"], (1...50).contains(rows.count) else { return .failure(Self.unreadable) }
        let teams = rows.compactMap(Team.init)
        guard teams.count == rows.count else { return .failure(Self.unreadable) }
        let picked = body?["picked"]?.string
        var paired: [PairedWorkspace] = []
        var selected: Int?
        var firstFailure: PairFailure?
        for team in teams {
            switch await pairTeam(team, deviceName: deviceName) {
            case .success(let workspace):
                if team.id == picked { selected = paired.count }
                paired.append(workspace)
            case .failure(let failure):
                if firstFailure == nil { firstFailure = failure }
            }
        }
        guard !paired.isEmpty else { return .failure(firstFailure ?? Self.unreadable) }
        let active = paired.remove(at: selected ?? 0)
        return .success(PairingCredentials(active: active, otherTeams: paired, account: .init(email: email, sessionId: "")))
    }

    private func pairTeam(_ team: Team, deviceName: String) async -> Result<PairedWorkspace, PairFailure> {
        guard let origin = team.origin else {
            return .failure(PairFailure(message: "This app can't connect to that workspace address.", fix: "Update the app, then try again."))
        }
        switch await pair(hub: origin, code: team.code, deviceName: deviceName) {
        case .failure(let failure):
            if failure.code == "pair_code_expired" || failure.code == "pair_code_invalid" {
                return .failure(PairFailure(code: failure.code, message: Self.expired))
            }
            let message = failure.code.isEmpty ? "Can't reach \(team.name)." : "\(team.name) refused this phone's code."
            return .failure(PairFailure(code: failure.code, message: message, fix: "Show a fresh code on your computer and scan again."))
        case .success(let workspace):
            let name = team.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? workspace.hubName : team.name
            return .success(PairedWorkspace(hub: workspace.hub, key: workspace.key, hubName: name, cloud: true, invited: team.invited))
        }
    }
}

private struct Team {
    let id: String
    let name: String
    let url: String
    let code: String
    let invited: Bool?

    init?(_ row: JSONValue) {
        guard let id = row["id"]?.string, (1...64).contains(id.utf16.count),
              let name = row["name"]?.string, (1...63).contains(name.utf16.count),
              let url = row["url"]?.string, (1...253).contains(url.utf16.count),
              let code = row["pairingCode"]?.string, code.wholeMatch(of: /[A-Z0-9]{4}(?:-?[A-Z0-9]{4}){1,7}/) != nil else { return nil }
        self.id = id
        self.name = name
        self.url = url
        self.code = code
        invited = row["made"] == .bool(false) ? true : nil
    }

    /// shared/accounts.ts teamOrigin: HTTPS origins under the accounts host's parent domain only.
    var origin: String? {
        let address = url.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard address.wholeMatch(of: #/https://[a-z0-9.-]+\.fleetd\.dev\.?(?::[0-9]{1,5})?/?/#) != nil else { return nil }
        return address
    }
}
