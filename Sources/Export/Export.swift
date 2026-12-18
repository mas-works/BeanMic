import Foundation

// 离线会议录音导出（1A/07 flag=0 -> AES-CTR 解密 -> RFC 7845 Ogg Opus 封装）
// 以及通过本机已登录的 lark-cli 一键上传到飞书妙记。
final class OfflineAudio {
    let fileId: UInt32
    let expectedBytes: UInt32
    private let key: Data
    private let nonce: Data
    private var frames: [UInt32: Data] = [:]
    private(set) var highlightOffsetsMs: [UInt32] = []
    private(set) var receivedBytes: Int = 0

    var expectedFrames: Int { Int(expectedBytes) / 166 }
    var receivedFrames: Int { frames.count }

    init(head: Packet, expected: UInt32, session: Data) throws {
        let b = head.body
        guard head.ok, b.count == 87, head.number(0) == expected, b[86] == 0 else {
            throw BeanError.packet
        }
        let size = head.number(4)
        guard size > 0, size != UInt32.max else { throw BeanError.packet }
        let unwrapped = try ctr(Data(b[24..<70]), key: session, iv: Data(b[70..<86]))
        guard unwrapped.prefix(14) == Data("soundcored3200".utf8) else { throw BeanError.handshake }
        fileId = expected
        expectedBytes = size
        key = Data(unwrapped.suffix(32))
        nonce = Data(b[8..<20])
    }

    func append(_ packet: Packet) throws {
        let b = packet.body
        guard !b.isEmpty, b.count % 166 == 0 || b.count % 166 == 165 else { throw BeanError.packet }
        for i in stride(from: 0, to: b.count, by: 166) {
            guard i + 165 <= b.count else { throw BeanError.packet }
            let seq = packet.number(i)
            let flag = b[i + 4]
            if frames[seq] != nil { continue }
            var ivBytes = [UInt8](nonce)
            let counter = seq &* 10
            ivBytes += [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: counter >> $0) }
            var plain = try ctr(Data(b[(i + 5)..<(i + 165)]), key: key, iv: Data(ivBytes))
            while plain.count > 1 && plain.last == 0 { plain.removeLast() }
            frames[seq] = plain
            receivedBytes += min(166, b.count - i)
            if flag == 0x01 {
                highlightOffsetsMs.append(seq &* 20)
            }
        }
    }

    func finalizeOgg() throws -> Data {
        guard !frames.isEmpty else { throw BeanError.packet }
        let sortedKeys = frames.keys.sorted()
        guard let first = sortedKeys.first, first == 0,
            let last = sortedKeys.last, Int(last) + 1 == sortedKeys.count
        else { throw BeanError.packet }
        let ordered = sortedKeys.compactMap { frames[$0] }
        return try OggOpusMuxer.mux(frames: ordered)
    }
}

enum OggOpusMuxer {
    private static let sampleRate: UInt32 = 48000
    private static let samplesPerFrame: UInt64 = 960  // 20 ms @ 48 kHz
    private static let preSkip: UInt16 = 312

    private static let crcTable: [UInt32] = (0..<256).map { i in
        var r = UInt32(i) << 24
        for _ in 0..<8 {
            r = (r & 0x8000_0000) != 0 ? ((r << 1) ^ 0x04C1_1DB7) : (r << 1)
        }
        return r
    }

    static func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0
        for byte in data {
            let idx = Int(((crc >> 24) ^ UInt32(byte)) & 0xFF)
            crc = (crc << 8) ^ crcTable[idx]
        }
        return crc
    }

    static func mux(frames: [Data], serial: UInt32 = 0x5442_3332) throws -> Data {
        guard !frames.isEmpty else { throw BeanError.packet }
        var out = Data()
        var pageSeq: UInt32 = 0

        // 第 0 页：OpusHead（BOS）
        var head = Data("OpusHead".utf8)
        head.append(1)  // version
        head.append(1)  // mono
        head.append(contentsOf: le16(preSkip))
        head.append(contentsOf: le32(sampleRate))
        head.append(contentsOf: le16(0))  // output gain
        head.append(0)  // channel mapping family 0
        out.append(page(packets: [head], serial: serial, seq: pageSeq, granule: 0, headerType: 0x02))
        pageSeq += 1

        // 第 1 页：OpusTags
        let vendor = Data("BeanMic".utf8)
        var tags = Data("OpusTags".utf8)
        tags.append(contentsOf: le32(UInt32(vendor.count)))
        tags.append(vendor)
        tags.append(contentsOf: le32(0))  // user comment count
        out.append(page(packets: [tags], serial: serial, seq: pageSeq, granule: 0, headerType: 0x00))
        pageSeq += 1

        // 音频数据页：每页 50 帧（约 1 秒），无损封装原始 Opus 帧
        var granule: UInt64 = UInt64(preSkip)
        let perPage = 50
        var idx = 0
        while idx < frames.count {
            let end = min(idx + perPage, frames.count)
            let batch = Array(frames[idx..<end])
            granule += samplesPerFrame * UInt64(batch.count)
            let isLast = end >= frames.count
            out.append(
                page(
                    packets: batch,
                    serial: serial,
                    seq: pageSeq,
                    granule: granule,
                    headerType: isLast ? 0x04 : 0x00))
            pageSeq += 1
            idx = end
        }
        return out
    }

    private static func page(
        packets: [Data], serial: UInt32, seq: UInt32, granule: UInt64, headerType: UInt8
    ) -> Data {
        var lacing: [UInt8] = []
        var payload = Data()
        for packet in packets {
            var remaining = packet.count
            while remaining >= 255 {
                lacing.append(255)
                remaining -= 255
            }
            lacing.append(UInt8(remaining))
            payload.append(packet)
        }
        var header = Data("OggS".utf8)
        header.append(0)  // stream_structure_version
        header.append(headerType)
        header.append(contentsOf: le64(granule))
        header.append(contentsOf: le32(serial))
        header.append(contentsOf: le32(seq))
        header.append(contentsOf: [0, 0, 0, 0])  // CRC 占位
        header.append(UInt8(lacing.count))
        header.append(contentsOf: lacing)
        header.append(payload)

        let checksum = crc32(header)
        let crcBytes = le32(checksum)
        header.replaceSubrange(22..<26, with: crcBytes)
        return header
    }

    private static func le16(_ n: UInt16) -> [UInt8] {
        [UInt8(n & 0xFF), UInt8((n >> 8) & 0xFF)]
    }
    private static func le32(_ n: UInt32) -> [UInt8] {
        [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: n >> $0) }
    }
    private static func le64(_ n: UInt64) -> [UInt8] {
        [0, 8, 16, 24, 32, 40, 48, 56].map { UInt8(truncatingIfNeeded: n >> $0) }
    }
}

enum ExportStorage {
    // 存放在纯本地应用目录，避免跟随 macOS「桌面与文稿」同步到个人 iCloud。
    static var directory: URL {
        let support =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
                .appendingPathComponent("Library/Application Support")
        return support
            .appendingPathComponent("BeanMic", isDirectory: true)
            .appendingPathComponent("Exports", isDirectory: true)
    }

    static func filename(for clip: Clip) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        formatter.locale = Locale(identifier: "zh_CN")
        let stamp = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(clip.id)))
        return "D3200-\(stamp)-\(clip.id).ogg"
    }

    static func clipLabel(_ clip: Clip) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        formatter.locale = Locale(identifier: "zh_CN")
        let stamp = formatter.string(from: Date(timeIntervalSince1970: TimeInterval(clip.id)))
        let seconds = max(1, Int((clip.ms + 500) / 1000))
        let mins = seconds / 60
        let secs = seconds % 60
        let dur = mins > 0 ? "\(mins)分\(secs)秒" : "\(secs)秒"
        return "\(stamp) · \(dur)"
    }

    static func saveOgg(_ data: Data, clip: Clip, in dir: URL = directory) throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = dir.appendingPathComponent(filename(for: clip))
        try data.write(to: target, options: .atomic)
        return target
    }

    @discardableResult
    static func removeLocalFile(at url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        do {
            try FileManager.default.removeItem(at: url)
            return true
        } catch {
            return false
        }
    }
}

struct MinutesUploadResult: Equatable {
    let fileToken: String
    let minuteURL: String
}

enum FeishuMinutesUploader {
    static func findLarkCLI(
        envPath: String? = ProcessInfo.processInfo.environment["PATH"],
        home: String = NSHomeDirectory()
    ) -> String? {
        let fm = FileManager.default
        var candidates: [String] = []
        if let envPath {
            for dir in envPath.split(separator: ":") {
                candidates.append(String(dir) + "/lark-cli")
            }
        }
        candidates += [
            "/opt/homebrew/bin/lark-cli",
            "/usr/local/bin/lark-cli",
            "\(home)/.local/bin/lark-cli",
        ]
        // 兼容 nvm 安装的 node/lark-cli
        let nvmDir = "\(home)/.nvm/versions/node"
        if let versions = try? fm.contentsOfDirectory(atPath: nvmDir) {
            for v in versions.sorted().reversed() {
                candidates.append("\(nvmDir)/\(v)/bin/lark-cli")
            }
        }
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return path
        }
        return nil
    }

    static func extractString(named keys: [String], from jsonObject: Any) -> String? {
        if let dict = jsonObject as? [String: Any] {
            for key in keys {
                if let value = dict[key] as? String, !value.isEmpty { return value }
            }
            for value in dict.values {
                if let found = extractString(named: keys, from: value) { return found }
            }
        } else if let array = jsonObject as? [Any] {
            for item in array {
                if let found = extractString(named: keys, from: item) { return found }
            }
        }
        return nil
    }

    static func parseDriveFileToken(from stdout: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: stdout) else { return nil }
        return extractString(named: ["file_token", "fileToken"], from: obj)
    }

    static func parseMinuteURL(from stdout: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: stdout) else { return nil }
        if let url = extractString(named: ["minute_url", "minuteUrl", "url"], from: obj) {
            return url
        }
        if let token = extractString(named: ["minute_token", "minuteToken"], from: obj) {
            return "https://feishu.cn/minutes/\(token)"
        }
        return nil
    }

    static func parseErrorMessage(from stdout: Data, stderr: Data) -> String {
        if let obj = try? JSONSerialization.jsonObject(with: stdout),
            let msg = extractString(named: ["message", "msg", "error"], from: obj)
        {
            return msg
        }
        let outText = String(data: stdout, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let errText = String(data: stderr, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !outText.isEmpty { return String(outText.prefix(240)) }
        if !errText.isEmpty { return String(errText.prefix(240)) }
        return "无详细输出"
    }

    static func uploadArguments(for fileName: String) -> [String] {
        [
            "drive", "+upload", "--as", "user",
            "--file", "./\(fileName)",
            "--name", fileName,
            "--format", "json",
        ]
    }

    static func upload(
        oggFile: URL,
        progress: @escaping (String) -> Void,
        completion: @escaping (Result<MinutesUploadResult, Error>) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                guard let cli = findLarkCLI() else {
                    throw UploadError.cliNotFound
                }
                let cliDir = URL(fileURLWithPath: cli).deletingLastPathComponent().path
                let fileDir = oggFile.deletingLastPathComponent()
                DispatchQueue.main.async { progress("正在上传音频到飞书云盘…") }
                // lark-cli 安全校验要求 --file 必须是当前工作目录下的相对路径。
                let driveOut = try runProcess(
                    executable: cli,
                    arguments: uploadArguments(for: oggFile.lastPathComponent),
                    workingDirectory: fileDir,
                    extraPathDir: cliDir
                )
                guard let fileToken = parseDriveFileToken(from: driveOut) else {
                    let detail = parseErrorMessage(from: driveOut, stderr: Data())
                    throw UploadError.badOutput("飞书云盘上传未返回 file_token：\(detail)")
                }
                DispatchQueue.main.async { progress("正在生成飞书妙记…") }
                let minOut = try runProcess(
                    executable: cli,
                    arguments: [
                        "minutes", "+upload", "--as", "user",
                        "--file-token", fileToken,
                        "--format", "json",
                    ],
                    workingDirectory: fileDir,
                    extraPathDir: cliDir
                )
                guard let minuteURL = parseMinuteURL(from: minOut) else {
                    let detail = parseErrorMessage(from: minOut, stderr: Data())
                    throw UploadError.badOutput("生成飞书妙记未返回链接：\(detail)")
                }
                let result = MinutesUploadResult(fileToken: fileToken, minuteURL: minuteURL)
                DispatchQueue.main.async { completion(.success(result)) }
            } catch {
                DispatchQueue.main.async { completion(.failure(error)) }
            }
        }
    }

    enum UploadError: LocalizedError {
        case cliNotFound
        case processFailed(Int32, String)
        case badOutput(String)

        var errorDescription: String? {
            switch self {
            case .cliNotFound: return "未找到本机 lark-cli，音频已保存在本地，可手动上传飞书妙记"
            case .processFailed(let code, let detail): return "lark-cli 执行失败（\(code)）：\(detail)"
            case .badOutput(let msg): return msg
            }
        }
    }

    private static func runProcess(
        executable: String, arguments: [String], workingDirectory: URL, extraPathDir: String
    ) throws -> Data {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.currentDirectoryURL = workingDirectory
        var env = ProcessInfo.processInfo.environment
        let oldPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = "\(extraPathDir):/opt/homebrew/bin:/usr/local/bin:\(oldPath)"
        proc.environment = env
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe
        try proc.run()
        var outData = Data()
        var errData = Data()
        let group = DispatchGroup()
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outData = outPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        proc.waitUntilExit()
        group.wait()
        guard proc.terminationStatus == 0 else {
            let detail = parseErrorMessage(from: outData, stderr: errData)
            throw UploadError.processFailed(proc.terminationStatus, detail)
        }
        return outData
    }
}
