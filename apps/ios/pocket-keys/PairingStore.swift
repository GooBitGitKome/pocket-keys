import Foundation
import Security

/// Keychain storage for the iPhone's static private key and its PC registration. Items are
/// device-only (excluded from backups) and readable after the first unlock. Any failure is fail-closed.
struct PairingStore {
    enum Failure: Error { case keychain(OSStatus), corrupt }

    private static let service = "com.kome.VirtualKeyboard.pairing"
    private static let identityAccount = "identity"
    private static let registrationAccount = "registration-v2"
    /// Registrations made with the XXpsk3 protocol. They are not trusted and never migrated.
    private static let legacyRegistrationAccount = "registration"

    /// Existing identity, or nil if none has been created yet.
    func loadIdentity() throws -> StaticKeyPair? {
        guard let data = try read(Self.identityAccount) else { return nil }
        do { return try StaticKeyPair(privateKey: data) } catch { throw Failure.corrupt }
    }

    func loadOrCreateIdentity() throws -> StaticKeyPair {
        if let keys = try loadIdentity() { return keys }
        let keys = try StaticKeyPair.generate()
        try write(keys.privateKey(), account: Self.identityAccount)
        return keys
    }

    func loadRegistration() throws -> PairingRegistration {
        try delete(Self.legacyRegistrationAccount)
        guard let data = try read(Self.registrationAccount) else { return .none }
        guard let registration = try? JSONDecoder().decode(PairingRegistration.self, from: data),
              registration.isWellFormed else { throw Failure.corrupt }
        return registration
    }

    func saveRegistration(_ registration: PairingRegistration) throws {
        if registration == .none { try delete(Self.registrationAccount); return }
        try write(JSONEncoder().encode(registration), account: Self.registrationAccount)
    }

    private func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: Self.service,
         kSecAttrAccount as String: account]
    }

    private func read(_ account: String) throws -> Data? {
        var request = query(account)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
        guard let data = result as? Data else { throw Failure.corrupt }
        return data
    }

    private func write(_ data: Data, account: String) throws {
        let attributes: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(query(account) as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query(account).merging(attributes) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure.keychain(status) }
    }

    private func delete(_ account: String) throws {
        let status = SecItemDelete(query(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure.keychain(status) }
    }
}
