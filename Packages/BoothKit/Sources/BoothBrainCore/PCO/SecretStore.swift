// Planning Center credentials. Keychain generic password; env vars PCO_APP_ID / PCO_SECRET win. Never logs values.
import Foundation
import Security

public final class SecretStore: @unchecked Sendable {
    private static let service = "com.onpar.boothbrain.pco"
    private static let appIdAccount = "appId"
    private static let secretAccount = "secret"
    private let log = Log("SecretStore")

    public init() {}

    public var appId: String? { envValue("PCO_APP_ID") ?? read(Self.appIdAccount) }
    public var secret: String? { envValue("PCO_SECRET") ?? read(Self.secretAccount) }

    @discardableResult
    public func save(appId: String, secret: String) -> Bool {
        let a = write(Self.appIdAccount, appId)
        let s = write(Self.secretAccount, secret)
        return a && s
    }

    /// True when both values are available (Keychain or env). Never exposes them.
    public var isStored: Bool { appId != nil && secret != nil }
    /// True when the env vars supply the credentials (Remove cannot clear those).
    public var fromEnvironment: Bool { envValue("PCO_APP_ID") != nil && envValue("PCO_SECRET") != nil }

    /// Deletes both Keychain items. A missing item counts as removed.
    @discardableResult
    public func remove() -> Bool {
        var ok = true
        for account in [Self.appIdAccount, Self.secretAccount] {
            let st = SecItemDelete(baseQuery(account) as CFDictionary)
            if st != errSecSuccess && st != errSecItemNotFound {
                log.warn("keychain delete failed account=\(account) status=\(st)")
                ok = false
            }
        }
        return ok
    }

    private func envValue(_ key: String) -> String? {
        guard let v = ProcessInfo.processInfo.environment[key]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !v.isEmpty else { return nil }
        return v
    }

    private func baseQuery(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: account]
    }

    private func read(_ account: String) -> String? {
        var q = baseQuery(account)
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st == errSecItemNotFound { return nil }
        guard st == errSecSuccess else {
            log.warn("keychain read failed account=\(account) status=\(st)")
            return nil
        }
        guard let data = out as? Data, let s = String(data: data, encoding: .utf8), !s.isEmpty else {
            log.warn("keychain read returned unusable data account=\(account)")
            return nil
        }
        return s
    }

    private func write(_ account: String, _ value: String) -> Bool {
        let data = Data(value.utf8)
        let update = SecItemUpdate(baseQuery(account) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return true }
        if update != errSecItemNotFound {
            log.warn("keychain update failed account=\(account) status=\(update)")
            return false
        }
        var add = baseQuery(account)
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let st = SecItemAdd(add as CFDictionary, nil)
        if st != errSecSuccess { log.warn("keychain add failed account=\(account) status=\(st)") }
        return st == errSecSuccess
    }
}
