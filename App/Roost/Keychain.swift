import Foundation
import LocalAuthentication
import Security

enum Keychain {
    enum Protection: Equatable {
        case none
        case userPresence
    }

    private static let service = "com.maderastudios.roost.mac-password"

    private static func match(_ account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }

    static func protection(of account: String) -> Protection? {
        let context = LAContext()
        context.interactionNotAllowed = true
        var query = match(account)
        query[kSecReturnData as String] = true
        query[kSecUseAuthenticationContext as String] = context
        var result: AnyObject?
        switch SecItemCopyMatching(query as CFDictionary, &result) {
        case errSecSuccess: return Protection.none
        case errSecInteractionNotAllowed, errSecAuthFailed: return .userPresence
        default: return nil
        }
    }

    static func password(for account: String, context: LAContext?) throws -> String? {
        var query = match(account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        if let context { query[kSecUseAuthenticationContext as String] = context }
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw PasswordVault.Failure.keychain(status) }
        return (result as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func setPassword(_ password: String, for account: String, protection: Protection) throws {
        var item = match(account)
        item[kSecValueData as String] = Data(password.utf8)
        switch protection {
        case .none:
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        case .userPresence:
            var failure: Unmanaged<CFError>?
            guard
                let access = SecAccessControlCreateWithFlags(
                    nil, kSecAttrAccessibleWhenUnlockedThisDeviceOnly, .userPresence, &failure)
            else { throw failure?.takeRetainedValue() ?? PasswordVault.Failure.keychain(errSecParam) }
            item[kSecAttrAccessControl as String] = access
        }
        removePassword(for: account)
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status != errSecSuccess else { return }
        if protection == .userPresence { try setPassword(password, for: account, protection: .none) }
        throw PasswordVault.Failure.keychain(status)
    }

    static func removePassword(for account: String) {
        SecItemDelete(match(account) as CFDictionary)
    }
}
