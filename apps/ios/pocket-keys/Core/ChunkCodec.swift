import Foundation

enum ChunkCodec {
    static let maxMessageBytes = 262_144
    static let headerSize = 14
    // V2 | first 8 UUID bytes | uint16 index | uint16 total (big endian).
    // Full UUID verified after reassembly. Fits a 20-byte ATT payload.
    static func frames(for message: OutgoingMessage, maximumSize: Int) throws -> [Data] {
        try frames(for: message, id: message.id, maximumSize: maximumSize)
    }

    static func frames<T: Encodable>(for message: T, id: UUID, maximumSize: Int) throws -> [Data] {
        try frames(json: encode(message), id: id, maximumSize: maximumSize)
    }

    /// Wire JSON of one message, limited to `maxMessageBytes`.
    static func encode<T: Encodable>(_ message: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(message)
        guard data.count <= maxMessageBytes else { throw SendFailure.tooLarge }
        return data
    }

    static func frames(json data: Data, id: UUID, maximumSize: Int) throws -> [Data] {
        guard data.count <= maxMessageBytes else { throw SendFailure.tooLarge }
        guard maximumSize >= 20 else { throw SendFailure.transport }
        let capacity = maximumSize - headerSize
        let count = (data.count + capacity - 1) / capacity
        guard count <= Int(UInt16.max) else { throw SendFailure.tooLarge }
        var uuid = id.uuid
        let token = withUnsafeBytes(of: &uuid) { Array($0.prefix(8)) }
        return (0..<count).map { index in
            var frame = Data([0x56, 0x32] + token + [UInt8(index >> 8), UInt8(index & 255),
                                                     UInt8(count >> 8), UInt8(count & 255)])
            frame.append(data.subdata(in: (index * capacity)..<min((index + 1) * capacity, data.count)))
            return frame
        }
    }
}

enum IncomingFrameError: Error { case invalid, tooLarge, conflict }

final class IncomingFrameAssembler {
    private struct Pending { let total: Int; var chunks: [Int: Data]; var size: Int }
    private var pending: [Data: Pending] = [:]
    func clear() { pending.removeAll() }
    func add(_ frame: Data) throws -> (Data, Data)? {
        guard frame.count > ChunkCodec.headerSize, frame[0] == 0x56, frame[1] == 0x32 else { throw IncomingFrameError.invalid }
        let token = frame.subdata(in: 2..<10)
        let index = Int(frame[10]) << 8 | Int(frame[11])
        let total = Int(frame[12]) << 8 | Int(frame[13])
        guard total > 0, index < total else { throw IncomingFrameError.invalid }
        let chunk = frame.subdata(in: ChunkCodec.headerSize..<frame.count)
        var assembly = pending[token] ?? Pending(total: total, chunks: [:], size: 0)
        guard assembly.total == total else { pending[token] = nil; throw IncomingFrameError.conflict }
        if let old = assembly.chunks[index], old != chunk { pending[token] = nil; throw IncomingFrameError.conflict }
        if assembly.chunks[index] == nil {
            assembly.size += chunk.count
            guard assembly.size <= ChunkCodec.maxMessageBytes else { pending[token] = nil; throw IncomingFrameError.tooLarge }
            assembly.chunks[index] = chunk
        }
        pending[token] = assembly
        guard assembly.chunks.count == total else { return nil }
        pending[token] = nil
        return (token, (0..<total).reduce(into: Data()) { $0.append(assembly.chunks[$1]!) })
    }
}
