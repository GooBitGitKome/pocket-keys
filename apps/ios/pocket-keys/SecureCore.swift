import Foundation
import PocketKeysSecureFFI

/// Swift ownership over the Rust secure core (apps/ios/secure-core-ffi). Each wrapper frees its handle.
struct SecureCoreError: Error, Equatable {
    let code: Int32
    var isKeyConfirmation: Bool { code == PK_ERR_KEY_CONFIRMATION }
}

private func check(_ status: Int32) throws {
    guard status == PK_OK else { throw SecureCoreError(code: status) }
}

private func withBytes<R>(_ data: Data, _ body: (UnsafePointer<UInt8>?, Int) throws -> R) rethrows -> R {
    try data.withUnsafeBytes { try body($0.bindMemory(to: UInt8.self).baseAddress, $0.count) }
}

private func take(_ buffer: PKBuffer) -> Data {
    defer { pk_buffer_free(buffer) }
    guard let pointer = buffer.ptr else { return Data() }
    return Data(bytes: pointer, count: buffer.len)
}

private func take(_ list: PKBufferList) -> [Data] {
    defer { pk_buffer_list_free(list) }
    guard let items = list.items else { return [] }
    return UnsafeBufferPointer(start: items, count: list.count).map { item in
        item.ptr.map { Data(bytes: $0, count: item.len) } ?? Data()
    }
}

private func fixed(_ count: Int, _ body: (UnsafeMutablePointer<UInt8>) -> Int32) throws -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    defer { bytes.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
    try check(bytes.withUnsafeMutableBufferPointer { body($0.baseAddress!) })
    return Data(bytes)
}

/// The iPhone's long-term X25519 identity.
final class StaticKeyPair {
    fileprivate let handle: OpaquePointer
    let publicKey: Data

    private init(handle: OpaquePointer) throws {
        self.handle = handle
        do { publicKey = try fixed(Pairing.publicKeyBytes) { pk_static_keys_public_key(handle, $0) } }
        catch { pk_static_keys_free(handle); throw error }
    }

    static func generate() throws -> StaticKeyPair {
        var handle: OpaquePointer?
        try check(pk_static_keys_generate(&handle))
        return try StaticKeyPair(handle: handle!)
    }

    convenience init(privateKey: Data) throws {
        var handle: OpaquePointer?
        try check(withBytes(privateKey) { pk_static_keys_restore($0, $1, &handle) })
        try self.init(handle: handle!)
    }

    /// Private key bytes for the Keychain only.
    func privateKey() throws -> Data {
        try fixed(Pairing.publicKeyBytes) { pk_static_keys_private_key(handle, $0) }
    }

    deinit { pk_static_keys_free(handle) }
}

/// CPace responder state for one PIN entry.
final class PhonePairing {
    private var handle: OpaquePointer?
    let message: Data
    let tag: Data
    let transaction: Data

    /// Answers `pair_start`. The PIN must be six ASCII digits.
    init(pin: String, pcMessage: Data) throws {
        var pinBytes = Array(pin.utf8)
        defer { pinBytes.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
        var handle: OpaquePointer?
        var message = PKBuffer(ptr: nil, len: 0)
        var tag = [UInt8](repeating: 0, count: Pairing.cpaceTagBytes)
        defer { tag.withUnsafeMutableBufferPointer { $0.update(repeating: 0) } }
        let status = pinBytes.withUnsafeBufferPointer { pinBuffer in
            withBytes(pcMessage) { pcPointer, pcCount in
                tag.withUnsafeMutableBufferPointer {
                    pk_phone_pake_respond(pinBuffer.baseAddress, pinBuffer.count, pcPointer, pcCount,
                                          &handle, &message, $0.baseAddress!)
                }
            }
        }
        try check(status)
        let state = handle!
        self.handle = state
        self.message = take(message)
        self.tag = Data(tag)
        do { transaction = try fixed(Pairing.transactionBytes) { pk_phone_pake_transaction(state, $0) } }
        catch { pk_phone_pake_free(state); self.handle = nil; throw error }
    }

    /// Verifies `pair_confirm`; returns the XXpsk0 registration handshake. Usable once.
    func confirm(pcTag: Data, keys: StaticKeyPair) throws -> NoiseHandshake {
        guard let state = handle else { throw SecureCoreError(code: PK_ERR_ARGUMENT) }
        handle = nil
        var out: OpaquePointer?
        try check(withBytes(pcTag) { pk_phone_pake_confirm(state, $0, $1, keys.handle, &out) })
        return NoiseHandshake(handle: out!)
    }

    deinit { pk_phone_pake_free(handle) }
}

/// Noise handshake as responder: XXpsk0 registration or KK session. Any failure closes it.
final class NoiseHandshake {
    private var handle: OpaquePointer?

    fileprivate init(handle: OpaquePointer) { self.handle = handle }

    /// KK responder that only completes with the registered PC key.
    static func sessionAccept(keys: StaticKeyPair, peerPublicKey: Data) throws -> NoiseHandshake {
        var out: OpaquePointer?
        try check(withBytes(peerPublicKey) { pk_handshake_session_accept(keys.handle, $0, $1, &out) })
        return NoiseHandshake(handle: out!)
    }

    func read(_ message: Data) throws {
        guard let handle else { throw SecureCoreError(code: PK_ERR_ARGUMENT) }
        try check(withBytes(message) { pk_handshake_read(handle, $0, $1) })
    }

    func write() throws -> Data {
        guard let handle else { throw SecureCoreError(code: PK_ERR_ARGUMENT) }
        var out = PKBuffer(ptr: nil, len: 0)
        try check(pk_handshake_write(handle, &out))
        return take(out)
    }

    var isFinished: Bool { handle.map { pk_handshake_is_finished($0) } ?? false }

    /// Registration only: the 32-byte recovery proof for `transaction`, which the PC computes too.
    /// Available once the handshake is finished and before `finish()`.
    func recoveryProof(transaction: Data) throws -> Data {
        guard let handle else { throw SecureCoreError(code: PK_ERR_ARGUMENT) }
        return try withBytes(transaction) { pointer, count in
            try fixed(Pairing.recoveryProofBytes) { pk_handshake_recovery_proof(handle, pointer, count, $0) }
        }
    }

    /// Returns the authenticated PC static key and the transport session. Usable once.
    func finish() throws -> (peer: Data, session: SecureSession) {
        guard let state = handle else { throw SecureCoreError(code: PK_ERR_ARGUMENT) }
        handle = nil
        var session: OpaquePointer?
        let peer = try fixed(Pairing.publicKeyBytes) { pk_handshake_finish(state, $0, &session) }
        return (peer, SecureSession(handle: session!))
    }

    deinit { pk_handshake_free(handle) }
}

/// Noise transport. Any failure closes it; the connection must then be abandoned.
final class SecureSession {
    private let handle: OpaquePointer

    fileprivate init(handle: OpaquePointer) { self.handle = handle }

    func seal(_ message: Data) throws -> [Data] {
        var out = PKBufferList(items: nil, count: 0)
        try check(withBytes(message) { pk_session_seal(handle, $0, $1, &out) })
        return take(out)
    }

    /// Returns a complete message once its last record has been opened.
    func open(_ record: Data) throws -> Data? {
        var out = PKBuffer(ptr: nil, len: 0)
        try check(withBytes(record) { pk_session_open(handle, $0, $1, &out) })
        let message = take(out)
        return message.isEmpty ? nil : message
    }

    deinit { pk_session_free(handle) }
}

/// Reassembles in-order `E2` frames into Noise records.
final class SecureFrameAssembler {
    private let handle = pk_chunk_assembler_new()

    func add(_ frame: Data) throws -> Data? {
        var out = PKBuffer(ptr: nil, len: 0)
        try check(withBytes(frame) { pk_chunk_assembler_add(handle, $0, $1, &out) })
        let record = take(out)
        return record.isEmpty ? nil : record
    }

    deinit { pk_chunk_assembler_free(handle) }
}

enum SecureFraming {
    /// Splits one record into `E2` frames; `counter` advances by one per record.
    static func frames(counter: UInt16, record: Data, maximumSize: Int) throws -> [Data] {
        var out = PKBufferList(items: nil, count: 0)
        try check(withBytes(record) { pk_chunk_record(counter, $0, $1, maximumSize, &out) })
        return take(out)
    }
}
