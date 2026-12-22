import Foundation
import Security

/// A cloud handoff gives this phone one device key per paired team and no web session.
/// The team that showed the QR code opens first. Disconnect forgets the whole sign-in.
public struct PairingCredentials: Codable, Equatable, Sendable {
    public struct Account: Codable, Equatable, Sendable {
        public let email: String
        public let sessionId: String
    }

    public let active: PairedWorkspace
    public let otherTeams: [PairedWorkspace]
    public let account: Account?

    init(active: PairedWorkspace, otherTeams: [PairedWorkspace] = [], account: Account? = nil) {
        self.active = active
        self.otherTeams = otherTeams
        self.account = account
    }
}

public protocol CredentialStore: Sendable {
    func load() -> PairingCredentials?
    func save(_ paired: PairingCredentials) throws
    func clear()
}

/// The Keychain: one generic password item, readable after the first unlock (so a reply can be fetched while the
/// phone is locked in a pocket), never synced or backed up to another device.
public struct KeychainCredentialStore: CredentialStore {
    private let service: String
    private let account = "workspace"

    public init(service: String = "sh.fleetd.glasses.workspace") {
        self.service = service
    }

    private var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public func load() -> PairingCredentials? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        let decoder = JSONDecoder()
        if let credentials = try? decoder.decode(PairingCredentials.self, from: data) { return credentials }
        // Earlier versions stored a self-hosted workspace directly.
        guard let legacy = try? decoder.decode(PairedWorkspace.self, from: data) else { return nil }
        return PairingCredentials(active: legacy)
    }

    /// Replaces the kept workspace in place: if that fails, the one kept before stays.
    public func save(_ paired: PairingCredentials) throws {
        let data = try JSONEncoder().encode(paired)
        let attributes: [String: Any] = [kSecValueData as String: data, kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    public func clear() {
        SecItemDelete(query as CFDictionary)
    }
}

/// In memory only: previews and tests.
public final class MemoryCredentialStore: CredentialStore, @unchecked Sendable {
    private let lock = NSLock()
    private var paired: PairingCredentials?

    public init(_ paired: PairingCredentials? = nil) {
        self.paired = paired
    }

    public func load() -> PairingCredentials? { lock.withLock { paired } }
    public func save(_ paired: PairingCredentials) throws { lock.withLock { self.paired = paired } }
    public func clear() { lock.withLock { paired = nil } }
}
