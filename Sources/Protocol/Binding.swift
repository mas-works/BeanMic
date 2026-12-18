import CryptoKit
import Foundation

// 05.00+ 绑定凭据与 0B/87 -> 0B/88 / 0B/8B 协议实现。
// 凭据仅在用户主动触发绑定或鉴权通过时读写本地文件，不在只读检查或冷启动时触碰磁盘。
struct BindingRecord: Codable, Equatable {
    let uid: String
    let keyHex: String
    var lastTimestamp: UInt32
    var deviceId: String?

    var keyData: Data? { BindingStore.decodeHex(keyHex) }
    var isValid: Bool {
        let uidBytes = Array(uid.utf8)
        return (1...45).contains(uidBytes.count) && keyData?.count == 32
    }
}

final class BindingStore {
    let url: URL

    init(url: URL = BindingStore.defaultURL) {
        self.url = url
    }

    static var defaultURL: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("BeanMic", isDirectory: true)
            .appendingPathComponent("binding.json")
    }

    func load() -> BindingRecord? {
        guard let data = try? Data(contentsOf: url),
            let record = try? JSONDecoder().decode(BindingRecord.self, from: data),
            record.isValid
        else { return nil }
        return record
    }

    func save(_ record: BindingRecord) throws {
        guard record.isValid else { throw BeanError.handshake }
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(record)
        try data.write(to: url, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    func clear() throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    static func encodeHex(_ data: Data) -> String {
        data.map { String(format: "%02x", $0) }.joined()
    }

    static func decodeHex(_ hex: String) -> Data? {
        let chars = Array(hex)
        guard !chars.isEmpty, chars.count % 2 == 0 else { return nil }
        var out = Data(capacity: chars.count / 2)
        for i in stride(from: 0, to: chars.count, by: 2) {
            guard let byte = UInt8(String(chars[i...(i + 1)]), radix: 16) else { return nil }
            out.append(byte)
        }
        return out
    }

    static func randomBytes(_ count: Int) -> Data {
        var bytes = Data()
        while bytes.count < count {
            let chunk = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
            bytes.append(chunk)
        }
        return bytes.prefix(count)
    }

    static func randomAccountID() -> String {
        encodeHex(randomBytes(20))  // 40 字节小写 ASCII hex，与 05.00 固件格式一致
    }
}

// 发起一次 0B/87 绑定流程，并在收到设备按键确认后的 0B/88 时派生持久 binding_key。
final class BindAttempt {
    private let local = P256.KeyAgreement.PrivateKey()
    let uid: String
    let timestamp: UInt32
    let deviceId: String?

    init(
        uid: String = BindingStore.randomAccountID(),
        timestamp: UInt32 = UInt32(clamping: Int64(Date().timeIntervalSince1970)),
        deviceId: String? = nil
    ) {
        self.uid = uid
        self.timestamp = max(1, timestamp)
        self.deviceId = deviceId
    }

    var request: Data {
        let uidBytes = Array(uid.utf8)
        let pub = Array(local.publicKey.x963Representation)
        var payload: [UInt8] = [0x01, UInt8(uidBytes.count)]
        payload += uidBytes
        payload += le32(timestamp)
        payload.append(UInt8(pub.count))  // 0x41 (65)
        payload += pub
        return Packet.out(0x0B, 0x87, payload)
    }

    func confirm(_ packet: Packet) throws -> BindingRecord {
        let b = packet.body
        guard packet.type == 0x0B, packet.code == 0x88, packet.ok,
            b.count == 100, b[0] == 0x01, b[1] == 0x41, b[67] == 0x20
        else { throw BeanError.handshake }
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: Data(b[2..<67]))
        let secret = try local.sharedSecretFromKeyAgreement(with: peer)
        guard secret.withUnsafeBytes({ Data($0) }) == Data(b[68..<100]) else {
            throw BeanError.handshake
        }
        let derived = secret.hkdfDerivedSymmetricKey(
            using: SHA256.self, salt: Data([1, 2, 3]),
            sharedInfo: Data([1, 2, 3]), outputByteCount: 32)
        let keyData = derived.withUnsafeBytes { Data($0) }
        return BindingRecord(
            uid: uid,
            keyHex: BindingStore.encodeHex(keyData),
            lastTimestamp: timestamp,
            deviceId: deviceId
        )
    }
}

enum AuthBuilder {
    // 05.00 校验 decrypt_timestamp > anth_info.timestamp（严格递增）。
    static func nextTimestamp(after last: UInt32, nowUnix: UInt32 = UInt32(clamping: Int64(Date().timeIntervalSince1970))) -> UInt32 {
        let floor = last == UInt32.max ? UInt32.max : last + 1
        return max(nowUnix, floor)
    }

    static func authPacket(
        record: BindingRecord,
        timestamp: UInt32,
        nonce: Data = BindingStore.randomBytes(16)
    ) throws -> Data {
        guard let key = record.keyData, key.count == 32, nonce.count == 16 else {
            throw BeanError.handshake
        }
        let uidBytes = Array(record.uid.utf8)
        guard (1...45).contains(uidBytes.count) else { throw BeanError.handshake }
        let plain = Data(uidBytes + le32(timestamp))
        let cipher = try ctr(plain, key: key, iv: nonce)
        var payload: [UInt8] = [UInt8(cipher.count)]
        payload += cipher
        payload.append(UInt8(nonce.count))
        payload += nonce
        return Packet.out(0x0B, 0x8B, payload)
    }

    static var unbindPacket: Data { Packet.out(0x0B, 0x87, [0x00]) }
}

private func le32(_ n: UInt32) -> [UInt8] {
    [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: n >> $0) }
}
