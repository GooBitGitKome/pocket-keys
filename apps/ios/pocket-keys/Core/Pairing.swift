import Foundation

/// Wire format and persisted state of device pairing (docs/protocol-v2.md 「端末ペアリング」).
/// Cryptography lives in the shared Rust core; this file only validates and encodes JSON fields.
enum Pairing {
    static let version = 1
    static let pinDigits = 6
    /// Provisional registrations expire with the PIN, 5 minutes after `pair_start`.
    static let pinLifetime: TimeInterval = 5 * 60
    static let publicKeyBytes = 32
    static let transactionBytes = 16
    static let cpaceTagBytes = 64
    static let recoveryProofBytes = 32
    /// Noise messages never exceed 65,535 bytes.
    static let maxNoiseBytes = 65_535

    /// Exactly six ASCII digits, as accepted by the Rust core.
    static func isValidPIN(_ pin: String) -> Bool {
        pin.utf8.count == pinDigits && pin.utf8.allSatisfy { (0x30...0x39).contains($0) }
    }
}

/// Unpadded base64url (RFC 4648 §5). Decoding is strict: no padding, whitespace or non-canonical tails.
enum Base64URL {
    static func encode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func decode(_ text: String) -> Data? {
        guard text.utf8.count % 4 != 1,
              text.utf8.allSatisfy({ $0 == 0x2D || $0 == 0x5F || (0x30...0x39).contains($0)
                                      || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) })
        else { return nil }
        var standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        standard += String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4)
        guard let data = Data(base64Encoded: standard), encode(data) == text else { return nil }
        return data
    }
}

enum PairingAbortReason: String { case cancelled, expired, failed, busy }

/// PC → iPhone pairing and session messages. Plaintext before a Noise session, encrypted afterwards.
enum PairingInbound: Equatable {
    case pairStart(cpace: Data)
    case pairConfirm(tag: Data)
    case pairNoise(Data)
    case sessionStart(noise: Data)
    case pairAbort(PairingAbortReason?)
    case pairCommit(transaction: Data)
    case pairRecover(transaction: Data)
    case unpair

    static let types: Set<String> = ["pair_start", "pair_confirm", "pair_noise", "session_start",
                                     "pair_abort", "pair_commit", "pair_recover", "unpair"]

    /// Returns nil for a non-pairing type, a missing or different `pairing_version`, or malformed fields.
    init?(_ object: [String: Any]) {
        guard let type = object["type"] as? String, Self.types.contains(type),
              let version = object["pairing_version"] as? Int, version == Pairing.version
        else { return nil }
        func bytes(_ key: String, count: Int? = nil, max: Int = Pairing.maxNoiseBytes) -> Data? {
            guard let text = object[key] as? String, let data = Base64URL.decode(text),
                  !data.isEmpty, data.count <= max, count.map({ data.count == $0 }) ?? true
            else { return nil }
            return data
        }
        switch type {
        case "pair_start": guard let value = bytes("cpace") else { return nil }; self = .pairStart(cpace: value)
        case "pair_confirm":
            guard let value = bytes("tag", count: Pairing.cpaceTagBytes) else { return nil }
            self = .pairConfirm(tag: value)
        case "pair_noise": guard let value = bytes("noise") else { return nil }; self = .pairNoise(value)
        case "session_start": guard let value = bytes("noise") else { return nil }; self = .sessionStart(noise: value)
        case "pair_abort": self = .pairAbort((object["reason"] as? String).flatMap(PairingAbortReason.init))
        case "pair_commit", "pair_recover":
            guard let value = bytes("transaction", count: Pairing.transactionBytes) else { return nil }
            self = type == "pair_commit" ? .pairCommit(transaction: value) : .pairRecover(transaction: value)
        default: self = .unpair
        }
    }
}

/// iPhone → PC pairing and session messages. Each carries a fresh message `id` and `pairing_version`.
enum PairingOutbound: Equatable {
    case pairCPace(cpace: Data, tag: Data)
    case pairNoise(Data)
    case sessionAccept(noise: Data)
    case pairAbort(PairingAbortReason)
    case pairCommitted(transaction: Data)
    case pairRecovered(transaction: Data, proof: Data)
    case unpair

    func json(id: UUID = UUID()) -> Data {
        var object: [String: Any] = ["id": id.uuidString, "pairing_version": Pairing.version]
        switch self {
        case let .pairCPace(cpace, tag):
            object["type"] = "pair_cpace"; object["cpace"] = Base64URL.encode(cpace); object["tag"] = Base64URL.encode(tag)
        case let .pairNoise(noise): object["type"] = "pair_noise"; object["noise"] = Base64URL.encode(noise)
        case let .sessionAccept(noise): object["type"] = "session_accept"; object["noise"] = Base64URL.encode(noise)
        case let .pairAbort(reason): object["type"] = "pair_abort"; object["reason"] = reason.rawValue
        case let .pairCommitted(transaction):
            object["type"] = "pair_committed"; object["transaction"] = Base64URL.encode(transaction)
        case let .pairRecovered(transaction, proof):
            object["type"] = "pair_recovered"; object["transaction"] = Base64URL.encode(transaction)
            object["proof"] = Base64URL.encode(proof)
        case .unpair: object["type"] = "unpair"
        }
        // Only strings and integers: serialization cannot fail.
        return try! JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    }
}

/// The iPhone's single-PC registration, stored in the Keychain. States advance none → provisional →
/// registered, each persisted before the next message is sent. `proof` is the registration handshake's
/// recovery proof, returned in `pair_recovered` so the PC can check that this iPhone finished the same run.
enum PairingRegistration: Codable, Equatable {
    case none
    /// XXpsk0 finished; waiting for the encrypted `pair_commit`. Never trusted for KK sessions.
    case provisional(peer: Data, transaction: Data, proof: Data, expiresAt: Date)
    /// Committed. Transaction and proof are kept to answer the PC's KK-authenticated `pair_recover`.
    case registered(peer: Data, transaction: Data, proof: Data)

    var isWellFormed: Bool {
        switch self {
        case .none: return true
        case let .provisional(peer, transaction, proof, _), let .registered(peer, transaction, proof):
            return peer.count == Pairing.publicKeyBytes && transaction.count == Pairing.transactionBytes
                && proof.count == Pairing.recoveryProofBytes
        }
    }

    /// Drops a provisional registration once its PIN window has passed.
    func current(at now: Date) -> PairingRegistration {
        if case let .provisional(_, _, _, expiresAt) = self, now >= expiresAt { return .none }
        return self
    }

    /// PC key accepted for a Noise KK session: only a committed registration.
    var sessionPeer: Data? {
        if case let .registered(peer, _, _) = self { return peer }
        return nil
    }

    var isRegistered: Bool { sessionPeer != nil }
}
