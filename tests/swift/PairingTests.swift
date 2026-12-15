import XCTest
@testable import VirtualKeyboardCore

final class PairingTests: XCTestCase {
    private func object(_ json: String) -> [String: Any] {
        try! JSONSerialization.jsonObject(with: Data(json.utf8)) as! [String: Any]
    }

    func testBase64URLRoundTripsAndRejectsNonCanonicalInput() {
        for length in 0..<40 {
            let data = Data((0..<length).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 250) })
            let text = Base64URL.encode(data)
            XCTAssertFalse(text.contains("=") || text.contains("+") || text.contains("/"))
            XCTAssertEqual(Base64URL.decode(text), data)
        }
        XCTAssertEqual(Base64URL.decode("-_8"), Data([0xFB, 0xFF]))
        for bad in ["AA==", "A", "AB+/", "AB C", "AB\n", "AF"] {
            XCTAssertNil(Base64URL.decode(bad), bad)
        }
    }

    func testPINValidationAcceptsOnlySixASCIIDigits() {
        XCTAssertTrue(Pairing.isValidPIN("000123"))
        for bad in ["12345", "1234567", "12a456", "１２３４５６", " 23456", "١٢٣٤٥٦"] {
            XCTAssertFalse(Pairing.isValidPIN(bad), bad)
        }
    }

    func testInboundRequiresPairingVersionAndWellFormedFields() {
        let tag = Base64URL.encode(Data(repeating: 1, count: 64))
        let transaction = Base64URL.encode(Data(repeating: 2, count: 16))
        XCTAssertEqual(PairingInbound(object(#"{"type":"pair_start","pairing_version":1,"cpace":"AQID"}"#)),
                       .pairStart(cpace: Data([1, 2, 3])))
        XCTAssertEqual(PairingInbound(object(#"{"type":"pair_confirm","pairing_version":1,"tag":"\#(tag)"}"#)),
                       .pairConfirm(tag: Data(repeating: 1, count: 64)))
        XCTAssertEqual(PairingInbound(object(#"{"type":"pair_commit","pairing_version":1,"transaction":"\#(transaction)"}"#)),
                       .pairCommit(transaction: Data(repeating: 2, count: 16)))
        XCTAssertEqual(PairingInbound(object(#"{"type":"pair_abort","pairing_version":1,"reason":"expired"}"#)),
                       .pairAbort(.expired))
        XCTAssertEqual(PairingInbound(object(#"{"type":"unpair","pairing_version":1}"#)), .unpair)

        for json in [#"{"type":"pair_start","cpace":"AQID"}"#,
                     #"{"type":"pair_start","pairing_version":2,"cpace":"AQID"}"#,
                     #"{"type":"pair_start","pairing_version":1,"cpace":""}"#,
                     #"{"type":"pair_start","pairing_version":1,"cpace":"AQID=="}"#,
                     #"{"type":"pair_confirm","pairing_version":1,"tag":"AQID"}"#,
                     #"{"type":"pair_commit","pairing_version":1}"#,
                     #"{"type":"pair_recover","pairing_version":1,"transaction":"AQID"}"#,
                     #"{"type":"hello","version":2,"pairing_version":1}"#] {
            XCTAssertNil(PairingInbound(object(json)), json)
        }
    }

    func testOutboundCarriesIDVersionAndFields() throws {
        let id = UUID()
        let cpace = Data(repeating: 3, count: 48)
        let tag = Data(repeating: 4, count: 64)
        let decoded = object(String(decoding: PairingOutbound.pairCPace(cpace: cpace, tag: tag).json(id: id), as: UTF8.self))
        XCTAssertEqual(decoded["id"] as? String, id.uuidString)
        XCTAssertEqual(decoded["type"] as? String, "pair_cpace")
        XCTAssertEqual(decoded["pairing_version"] as? Int, 1)
        XCTAssertEqual((decoded["cpace"] as? String).flatMap(Base64URL.decode), cpace)
        XCTAssertEqual((decoded["tag"] as? String).flatMap(Base64URL.decode), tag)

        let committed = object(String(decoding: PairingOutbound.pairCommitted(transaction: Data(repeating: 5, count: 16)).json(),
                                      as: UTF8.self))
        XCTAssertEqual(committed["type"] as? String, "pair_committed")
        XCTAssertEqual((committed["transaction"] as? String).flatMap(Base64URL.decode), Data(repeating: 5, count: 16))
        XCTAssertEqual(object(String(decoding: PairingOutbound.pairAbort(.cancelled).json(), as: UTF8.self))["reason"] as? String,
                       "cancelled")

        let proof = Data((0..<32).map { UInt8(truncatingIfNeeded: $0 &* 9 &+ 250) })
        let recovered = object(String(decoding: PairingOutbound.pairRecovered(transaction: Data(repeating: 6, count: 16),
                                                                               proof: proof).json(), as: UTF8.self))
        XCTAssertEqual(recovered["type"] as? String, "pair_recovered")
        XCTAssertEqual(recovered["pairing_version"] as? Int, 1)
        XCTAssertEqual((recovered["transaction"] as? String).flatMap(Base64URL.decode), Data(repeating: 6, count: 16))
        XCTAssertEqual((recovered["proof"] as? String).flatMap(Base64URL.decode), proof)
    }

    func testPlainPairingMessageChunksReassembleWithMatchingToken() throws {
        let id = UUID()
        let json = PairingOutbound.sessionAccept(noise: Data(repeating: 9, count: 48)).json(id: id)
        let frames = try ChunkCodec.frames(json: json, id: id, maximumSize: 20)
        XCTAssertTrue(frames.allSatisfy { $0.count <= 20 })
        let assembler = IncomingFrameAssembler()
        var result: (Data, Data)?
        for frame in frames { result = try assembler.add(frame) }
        XCTAssertEqual(result?.1, json)
    }

    func testRegistrationStatesExpireAndOnlyCommittedKeysOpenSessions() throws {
        let peer = Data(repeating: 7, count: 32)
        let transaction = Data(repeating: 1, count: 16)
        let proof = Data(repeating: 3, count: 32)
        let now = Date(timeIntervalSince1970: 1_000_000)
        let provisional = PairingRegistration.provisional(peer: peer, transaction: transaction, proof: proof,
                                                          expiresAt: now.addingTimeInterval(Pairing.pinLifetime))
        XCTAssertNil(provisional.sessionPeer)
        XCTAssertEqual(provisional.current(at: now), provisional)
        XCTAssertEqual(provisional.current(at: now.addingTimeInterval(Pairing.pinLifetime)), PairingRegistration.none)

        let registered = PairingRegistration.registered(peer: peer, transaction: transaction, proof: proof)
        XCTAssertEqual(registered.sessionPeer, peer)
        XCTAssertEqual(registered.current(at: .distantFuture), registered)
        for state in [PairingRegistration.none, provisional, registered] {
            XCTAssertEqual(try JSONDecoder().decode(PairingRegistration.self, from: JSONEncoder().encode(state)), state)
        }
        XCTAssertTrue(provisional.isWellFormed && registered.isWellFormed)
        XCTAssertFalse(PairingRegistration.registered(peer: Data(count: 31), transaction: transaction, proof: proof).isWellFormed)
        XCTAssertFalse(PairingRegistration.provisional(peer: peer, transaction: Data(count: 15), proof: proof,
                                                       expiresAt: now).isWellFormed)
        XCTAssertFalse(PairingRegistration.registered(peer: peer, transaction: transaction, proof: Data(count: 31)).isWellFormed)
        XCTAssertFalse(PairingRegistration.provisional(peer: peer, transaction: transaction, proof: Data(),
                                                       expiresAt: now).isWellFormed)
    }
}
