import Combine
import Foundation

/// Pairing state shared between BLETransport and the UI: Keychain-backed registration and PIN prompts.
/// The transport owns the protocol; this object never sees keys or PINs beyond forwarding a submission.
@MainActor final class PairingController: ObservableObject {
    struct PINRequest: Identifiable, Equatable {
        let id = UUID()
        let expiresAt: Date
    }

    enum Status: Equatable { case none, provisional, registered, unavailable }

    @Published private(set) var status: Status = .none
    @Published private(set) var pinRequest: PINRequest?
    private(set) var registration: PairingRegistration = .none
    var onSubmitPIN: ((String) -> Void)?
    var onCancelPIN: (() -> Void)?
    var onRemoveRegistration: (() -> Void)?
    private let store = PairingStore()

    init() {
        // Identifier pins are not credentials and are never migrated into a registration.
        UserDefaults.standard.removeObject(forKey: "trustedCentralID")
        load()
    }

    /// Reloads the registration, discarding an expired provisional one. Nil when storage is unusable.
    @discardableResult func load(now: Date = Date()) -> PairingRegistration? {
        do {
            let stored = try store.loadRegistration()
            let current = stored.current(at: now)
            if current != stored { try store.saveRegistration(current) }
            publish(current)
            return current
        } catch {
            status = .unavailable
            return nil
        }
    }

    func save(_ registration: PairingRegistration) throws {
        do { try store.saveRegistration(registration) }
        catch { status = .unavailable; throw error }
        publish(registration)
    }

    func identity() throws -> StaticKeyPair { try store.loadOrCreateIdentity() }
    func existingIdentity() throws -> StaticKeyPair? { try store.loadIdentity() }

    func requestPIN(expiresAt: Date) { pinRequest = PINRequest(expiresAt: expiresAt) }
    func dismissPIN() { pinRequest = nil }

    func submit(pin: String) { onSubmitPIN?(pin) }
    func cancelPIN() { onCancelPIN?() }
    func removeRegistration() { onRemoveRegistration?() }

    private func publish(_ registration: PairingRegistration) {
        self.registration = registration
        switch registration {
        case .none: status = .none
        case .provisional: status = .provisional
        case .registered: status = .registered
        }
    }
}
