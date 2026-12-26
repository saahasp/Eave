import Foundation
import Security

/// Generic-password items for one service.
///
/// Items go in the Data Protection keychain, device-only and unsynchronized, when the build can use it: a
/// development-signed build whose provisioning profile grants the app's default Keychain group. An ad-hoc signed
/// public build has no team and no application identifier, so that keychain returns `errSecMissingEntitlement`.
/// Such a build uses the user's login keychain instead, where each item's access list trusts the app that created
/// it (ADR 0026). The choice is made once per process and never mixes stores for one service.
public struct KeychainStore: Sendable {
    public struct Failure: Error {
        public let status: OSStatus
    }

    /// Which macOS keychain this process stores items in.
    public enum Backend: Sendable { case dataProtection, login }

    /// The Data Protection keychain needs an application identifier, which only a provisioning profile grants.
    /// Lookups there succeed without one, while adds fail, so check the process's own signed entitlements instead.
    public static let backend: Backend = {
        guard let task = SecTaskCreateFromSelf(nil) else { return .login }
        let identifier = SecTaskCopyValueForEntitlement(task, "com.apple.application-identifier" as CFString, nil)
        return identifier is String ? .dataProtection : .login
    }()

    private let service: String

    public init(service: String) { self.service = service }

    public func set(_ value: Data, account: String) throws {
        let query = query(for: account)
        let update = [kSecValueData as String: value]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecItemNotFound {
            var item = query
            item[kSecValueData as String] = value
            if Self.backend == .dataProtection {
                item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            }
            try check(SecItemAdd(item as CFDictionary, nil))
        } else {
            try check(status)
        }
    }

    public func get(account: String) throws -> Data? {
        var lookup = query(for: account)
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw Failure(status: errSecDecode) }
        return data
    }

    public func remove(account: String) throws {
        let status = SecItemDelete(query(for: account) as CFDictionary)
        if status != errSecItemNotFound { try check(status) }
    }

    private func query(for account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecUseDataProtectionKeychain as String: Self.backend == .dataProtection,
            kSecAttrSynchronizable as String: false,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    private func check(_ status: OSStatus) throws {
        guard status == errSecSuccess else { throw Failure(status: status) }
    }
}
