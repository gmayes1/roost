import Foundation
import LocalAuthentication

@MainActor
enum PasswordVault {
    enum Failure: LocalizedError {
        case keychain(OSStatus)

        var errorDescription: String? {
            switch self {
            case .keychain(let status):
                SecCopyErrorMessageString(status, nil) as String? ?? "The Keychain returned error \(status)."
            }
        }
    }

    static var canAuthenticate: Bool {
        LAContext().canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
    }

    private static var wantsProtection: Bool {
        Preferences.bool(Preferences.requireFaceID) && canAuthenticate
    }

    static func contains(_ account: String) -> Bool {
        Keychain.protection(of: account) != nil
    }

    static func password(for account: String, reason: String) async throws -> String? {
        guard let protection = Keychain.protection(of: account) else { return nil }
        guard protection == .userPresence || wantsProtection else {
            return try Keychain.password(for: account, context: nil)
        }
        let context = try await authenticate(reason: reason)
        let password = try Keychain.password(for: account, context: context)
        if let password, (protection == .userPresence) != wantsProtection { try? store(password, for: account) }
        return password
    }

    static func store(_ password: String, for account: String) throws {
        try Keychain.setPassword(password, for: account, protection: wantsProtection ? .userPresence : .none)
    }

    static func move(from old: String, to new: String) async throws {
        guard old != new, let password = try await password(for: old, reason: "Move the saved Mac password") else {
            return
        }
        try store(password, for: new)
        Keychain.removePassword(for: old)
    }

    static func setRequiresFaceID(_ on: Bool, accounts: [String]) async throws {
        let context = try await authenticate(
            reason: on ? "Protect your saved Mac passwords" : "Stop protecting your saved Mac passwords")
        for account in accounts {
            guard let password = try Keychain.password(for: account, context: context) else { continue }
            try Keychain.setPassword(password, for: account, protection: on ? .userPresence : .none)
        }
        UserDefaults.standard.set(on, forKey: Preferences.requireFaceID)
    }

    static func isCancellation(_ error: any Error) -> Bool {
        guard let error = error as? LAError else { return false }
        return [.userCancel, .systemCancel, .appCancel].contains(error.code)
    }

    private static func authenticate(reason: String) async throws -> LAContext {
        let context = LAContext()
        _ = try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
        return context
    }
}
