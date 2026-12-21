import Foundation
import Security

/// Where this device keeps its paired workspace: the key is the workspace's whole trust in it.
public protocol CredentialStore: Sendable {
    func load() -> PairedWorkspace?
    func save(_ paired: PairedWorkspace) throws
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

    public func load() -> PairedWorkspace? {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return try? JSONDecoder().decode(PairedWorkspace.self, from: data)
    }

    /// Replaces the kept workspace in place: if that fails, the one kept before stays.
    public func save(_ paired: PairedWorkspace) throws {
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
    private var paired: PairedWorkspace?

    public init(_ paired: PairedWorkspace? = nil) {
        self.paired = paired
    }

    public func load() -> PairedWorkspace? { lock.withLock { paired } }
    public func save(_ paired: PairedWorkspace) throws { lock.withLock { self.paired = paired } }
    public func clear() { lock.withLock { paired = nil } }
}
