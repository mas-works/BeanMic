import CommonCrypto
import CryptoKit
import Foundation

enum BeanError: Error { case packet, handshake, decoder, device }
private func le(_ n: UInt32) -> [UInt8] {
    [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: n >> $0) }
}

struct Packet {
    let type: UInt8
    let code: UInt8
    let ok: Bool
    let body: [UInt8]
    init(_ frame: [UInt8]) {
        type = frame[5]
        code = frame[6]
        ok = frame[4] & 0x0f == 1
        body = Array(frame.dropFirst(9).dropLast())
    }
    func number(_ at: Int) -> UInt32 {
        var n: UInt32 = 0
        for i in 0..<4 { n |= UInt32(body[at + i]) << (8 * i) }
        return n
    }
    func clips() throws -> [Clip] {
        guard type == 0x1B, code == 0x0E, body.count >= 10 else { throw BeanError.packet }
        let count = Int(body[0]) + Int(body[1]) * 256
        guard count <= 10, body.count == 10 + count * 12 else { throw BeanError.packet }
        return (0..<count).map { i in
            let base = 2 + i * 12
            return Clip(id: number(base), end: number(base + 4), ms: number(base + 8))
        }
    }
    static func out(_ type: UInt8, _ code: UInt8, _ payload: [UInt8] = []) -> Data {
        var b: [UInt8] = [8, 0xee, 0, 0, 0, type, code] + le(UInt32(payload.count + 10)).prefix(2) + payload
        b.append(b.reduce(0, &+))
        return Data(b)
    }
}

extension BeanCommand {
    var data: Data {
        switch self {
        case .info: return Packet.out(1, 1)
        case .list(let page): return Packet.out(0x1b, 0x0e, Array(le(UInt32(page)).prefix(2)))
        case .start: return Packet.out(0x18, 0x82, [1])
        case .pause: return Packet.out(0x18, 0x82, [2])
        case .close: return Packet.out(0x18, 0x82, [0])
        case .stream(let id): return Packet.out(0x1a, 7, le(0) + le(id) + [1])
        case .download(let id): return Packet.out(0x1a, 7, le(0) + le(id) + [0])
        case .delete(let id): return Packet.out(0x1a, 0x10, le(id))
        }
    }
}

struct Assembler {
    private var buffer: [UInt8] = []
    mutating func feed(_ bytes: Data) -> [Packet] {
        buffer += bytes
        var out = [Packet]()
        while buffer.count >= 10 {
            guard buffer.starts(with: [9, 255, 0, 0]) else {
                buffer.removeFirst()
                continue
            }
            let len = Int(buffer[7]) + Int(buffer[8]) * 256
            guard (10...8192).contains(len) else {
                buffer.removeFirst()
                continue
            }
            if buffer.count < len { break }
            let raw = Array(buffer.prefix(len))
            buffer.removeFirst(len)
            if raw.dropLast().reduce(0, &+) == raw.last { out.append(Packet(raw)) }
        }
        return out
    }
}

// 与本机旧版使用相同的临时会话及 Opus 解码，每次听写独立分配解码器。
final class SessionKeys {
    private let local = P256.KeyAgreement.PrivateKey()
    private(set) var key: Data?
    var request: Data { Packet.out(0x2E, 1, Array(local.publicKey.x963Representation)) }

    func agree(_ packet: Packet) throws {
        guard packet.body.count == 97 else { throw BeanError.handshake }
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: Data(packet.body.prefix(65)))
        let secret = try local.sharedSecretFromKeyAgreement(with: peer)
        guard secret.withUnsafeBytes({ Data($0) }) == Data(packet.body.suffix(32)) else {
            throw BeanError.handshake
        }
        let k = secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data([1, 2, 3]),
            sharedInfo: Data([1, 2, 3]), outputByteCount: 32)
        key = k.withUnsafeBytes { Data($0) }
    }
}

func ctr(_ bytes: Data, key: Data, iv: Data) throws -> Data {
    guard key.count == 32, iv.count == 16 else { throw BeanError.packet }
    var ref: CCCryptorRef?
    let status = key.withUnsafeBytes { k in
        iv.withUnsafeBytes { v in
            CCCryptorCreateWithMode(
                CCOperation(kCCDecrypt), CCMode(kCCModeCTR), CCAlgorithm(kCCAlgorithmAES),
                CCPadding(ccNoPadding), v.baseAddress, k.baseAddress, k.count, nil, 0, 0,
                CCModeOptions(kCCModeOptionCTR_BE), &ref)
        }
    }
    guard status == kCCSuccess, let cryptor = ref else { throw BeanError.packet }
    defer { CCCryptorRelease(cryptor) }
    var out = Data(count: bytes.count + 16)
    var written = 0
    let result = out.withUnsafeMutableBytes { o in
        bytes.withUnsafeBytes { b in
            CCCryptorUpdate(cryptor, b.baseAddress, b.count, o.baseAddress, o.count, &written)
        }
    }
    guard result == kCCSuccess, written == bytes.count else { throw BeanError.packet }
    return out.prefix(written)
}

@_silgen_name("opus_decoder_create") private func makeOpus(
    _ rate: Int32, _ channels: Int32, _ error: UnsafeMutablePointer<Int32>
) -> OpaquePointer?
@_silgen_name("opus_decoder_destroy") private func freeOpus(_ decoder: OpaquePointer)
@_silgen_name("opus_decode") private func decodeOpus(
    _ decoder: OpaquePointer, _ data: UnsafePointer<UInt8>?, _ len: Int32, _ pcm: UnsafeMutablePointer<Int16>?,
    _ size: Int32, _ fec: Int32
) -> Int32

final class LiveAudio {
    private let key, nonce: Data
    private let opus: OpaquePointer
    private var last: UInt32?
    private(set) var gaps = 0
    init(head: Packet, expected: UInt32, session: Data) throws {
        let b = head.body
        guard head.ok, b.count == 87, head.number(0) == expected, head.number(4) == UInt32.max,
            b[86] == 0
        else { throw BeanError.packet }
        let unwrapped = try ctr(Data(b[24..<70]), key: session, iv: Data(b[70..<86]))
        guard unwrapped.prefix(14) == Data("soundcored3200".utf8) else { throw BeanError.handshake }
        key = Data(unwrapped.suffix(32))
        nonce = Data(b[8..<20])
        var error: Int32 = 0
        guard let decoder = makeOpus(48000, 1, &error), error == 0 else { throw BeanError.decoder }
        opus = decoder
    }
    deinit { freeOpus(opus) }

    func decode(_ packet: Packet) throws -> [Int16] {
        var output: [Int16] = []
        let b = packet.body
        guard !b.isEmpty, b.count % 166 == 0 || b.count % 166 == 165 else { throw BeanError.packet }
        for i in stride(from: 0, to: b.count, by: 166) {
            let seq = packet.number(i)
            if let last {
                if seq <= last { continue }
                gaps += Int(seq - last) - 1
            }
            let iv = nonce + Data(le(seq &* 10).reversed())
            var data = try ctr(Data(b[(i + 5)..<(i + 165)]), key: key, iv: iv)
            while data.count > 1 && data.last == 0 { data.removeLast() }
            var pcm = [Int16](repeating: 0, count: 5760)
            let n = data.withUnsafeBytes { src in
                pcm.withUnsafeMutableBufferPointer { dest in
                    decodeOpus(
                        opus, src.bindMemory(to: UInt8.self).baseAddress, Int32(src.count), dest.baseAddress,
                        5760, 0)
                }
            }
            guard n > 0 else { throw BeanError.decoder }
            last = seq
            output += pcm.prefix(Int(n))
        }
        return output
    }
}
