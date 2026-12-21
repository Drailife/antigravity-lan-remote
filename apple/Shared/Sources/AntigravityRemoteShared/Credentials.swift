import Foundation
import Security
import os

public protocol SecureCredentialStore: Sendable {
    func loadProfiles() throws -> [HostProfile]
    func saveProfiles(_ profiles: [HostProfile]) throws
    func loadSelectedHostId() -> String?
    func saveSelectedHostId(_ id: String?)
}

public final class InMemoryCredentialStore: SecureCredentialStore {
    private struct State {
        var profiles: [HostProfile] = []
        var selected: String?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())
    public init() {}
    public func loadProfiles() -> [HostProfile] { state.withLock { $0.profiles } }
    public func saveProfiles(_ profiles: [HostProfile]) { state.withLock { $0.profiles = profiles } }
    public func loadSelectedHostId() -> String? { state.withLock { $0.selected } }
    public func saveSelectedHostId(_ id: String?) { state.withLock { $0.selected = id } }
}

public final class KeychainCredentialStore: SecureCredentialStore {
    public init() {}

    private var query: [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.antigravity.lanremote",
         kSecAttrAccount: "paired-hosts", kSecUseDataProtectionKeychain: true]
    }

    private func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    public func loadProfiles() throws -> [HostProfile] {
        var search = query
        search[kSecReturnData] = true
        var value: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &value)
        if status == errSecItemNotFound { return [] }
        try check(status)
        guard let data = value as? Data else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(errSecDecode)) }
        return try PropertyListDecoder().decode([HostProfile].self, from: data)
    }

    public func saveProfiles(_ profiles: [HostProfile]) throws {
        let data = try PropertyListEncoder().encode(profiles)
        let attrs: [CFString: Any] = [kSecValueData: data, kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        let status = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attrs) { _, new in new }
            let inserted = SecItemAdd(item as CFDictionary, nil)
            if inserted == errSecDuplicateItem {
                try check(SecItemUpdate(query as CFDictionary, attrs as CFDictionary))
            } else { try check(inserted) }
        } else { try check(status) }
    }

    // Only the selected bridge ID is a preference. All bearer tokens stay in Keychain.
    public func loadSelectedHostId() -> String? { UserDefaults.standard.string(forKey: "selectedBridgeId") }
    public func saveSelectedHostId(_ id: String?) { UserDefaults.standard.set(id, forKey: "selectedBridgeId") }
}
