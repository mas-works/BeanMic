import CoreWLAN
import CryptoKit
import Darwin
import Foundation
import Network

// D3200 Wi-Fi SoftAP + WebSocket 快传（1A/05 热点协商 + 443 WSS + UDP 32003 保活）。
// 全程使用系统原生 Network.framework，仅连接设备局域网热点，不依赖第三方库。
struct WifiEndpoint: Equatable {
    let ssid: String
    let password: String
    let ip: String
    let port: UInt16
}

enum WifiCommands {
    static func generateCredentials(nowMs: Int64 = Int64(Date().timeIntervalSince1970 * 1000)) -> (
        ssid: String, password: String
    ) {
        let stamp = String(nowMs)
        return ("WiFi-\(stamp)", stamp)
    }

    static func openSoftAp(ssid: String, password: String) -> Data {
        let s = Array(ssid.utf8)
        let p = Array(password.utf8)
        var payload: [UInt8] = [UInt8(s.count)]
        payload += s
        payload.append(UInt8(p.count))
        payload += p
        return Packet.out(0x1A, 0x05, payload)
    }

    static var closeSoftAp: Data { Packet.out(0x1A, 0x02) }

    static func parseEndpoint(_ packet: Packet, ssid: String, password: String) -> WifiEndpoint? {
        guard packet.type == 0x1A, packet.code == 0x05, packet.ok, packet.body.count >= 6 else {
            return nil
        }
        let b = packet.body
        let ip = "\(b[3]).\(b[2]).\(b[1]).\(b[0])"
        let port = UInt16(b[4]) | (UInt16(b[5]) << 8)
        guard port > 0 else { return nil }
        return WifiEndpoint(ssid: ssid, password: password, ip: ip, port: port)
    }

    // 飞书 SDK 固定 18 字节十六进制文本请求头（无末尾校验和，末字节 0x1B）。
    static func fileHeaderRequestHex(fileId: UInt32, transferredSize: UInt32 = 0) -> String {
        var bytes: [UInt8] = [0x08, 0xEE, 0x00, 0x00, 0x00, 0x1A, 0x07, 0x12, 0x00]
        bytes += [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: transferredSize >> $0) }
        bytes += [0, 8, 16, 24].map { UInt8(truncatingIfNeeded: fileId >> $0) }
        bytes.append(0x1B)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    static func transferCompleteHex() -> String {
        var bytes: [UInt8] = [0x08, 0xEE, 0x00, 0x00, 0x00, 0x1A, 0x0A, 0x0B, 0x00, 0x01]
        bytes.append(bytes.reduce(0, &+))
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

enum WifiNetwork {
    static func localIPv4Addresses() -> [String] {
        var result: [String] = []
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }
        var cur: UnsafeMutablePointer<ifaddrs>? = first
        while let ptr = cur {
            let flags = Int32(ptr.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = ptr.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0,
                    NI_NUMERICHOST) == 0
                {
                    result.append(String(cString: host))
                }
            }
            cur = ptr.pointee.ifa_next
        }
        return result
    }

    static func sharesSubnet(deviceIP: String, localIPs: [String]) -> Bool {
        let target = deviceIP.split(separator: ".")
        guard target.count == 4 else { return false }
        for ip in localIPs {
            let parts = ip.split(separator: ".")
            guard parts.count == 4 else { continue }
            if parts[0] == target[0] && parts[1] == target[1] && parts[2] == target[2]
                && parts[3] != target[3]
            {
                return true
            }
        }
        return false
    }

    static func isOnSoftApSubnet(deviceIP: String) -> Bool {
        sharesSubnet(deviceIP: deviceIP, localIPs: localIPv4Addresses())
    }

    // 校验已离开设备热点网段且至少存在一个非链路本地（非 169.254.x.x）的正常 IPv4 地址，
    // 确保 Wi-Fi 切回普通网络拿到有效 IP 后再调用外部上传命令。
    static func hasNormalNetwork(excludingSoftApIP deviceIP: String, localIPs: [String]? = nil) -> Bool {
        let ips = localIPs ?? localIPv4Addresses()
        guard !sharesSubnet(deviceIP: deviceIP, localIPs: ips) else { return false }
        return ips.contains { ip in
            !ip.hasPrefix("169.254.") && !ip.hasPrefix("127.")
        }
    }

    // 仅在快传取消或失败且 Wi-Fi 仍停留在录音豆热点网段时，主动触发 802.11 断开：
    // 1) 让 Mac 立即切回原 Wi-Fi；2) 让设备收到 disassoc 后约 5 秒关闭热点并恢复蓝牙广播。
    static func leaveSoftApIfNeeded(deviceIP: String) {
        guard isOnSoftApSubnet(deviceIP: deviceIP) else { return }
        DispatchQueue.global(qos: .userInitiated).async {
            CWWiFiClient.shared().interface()?.disassociate()
        }
    }

    enum AutoJoinOutcome: Equatable {
        case joined
        case notFound
        case failed(String)
    }

    static func parseWifiDevice(from hardwarePortsOutput: String) -> String? {
        var sawWifi = false
        for rawLine in hardwarePortsOutput.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("Hardware Port:") {
                let port = line.dropFirst("Hardware Port:".count).trimmingCharacters(in: .whitespaces)
                sawWifi = (port == "Wi-Fi" || port == "AirPort")
            } else if sawWifi, line.hasPrefix("Device:") {
                let dev = line.dropFirst("Device:".count).trimmingCharacters(in: .whitespaces)
                if !dev.isEmpty { return dev }
                sawWifi = false
            }
        }
        return nil
    }

    static func wifiDeviceName() -> String {
        do {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
            proc.arguments = ["-listallhardwareports"]
            let outPipe = Pipe()
            proc.standardOutput = outPipe
            proc.standardError = Pipe()
            try proc.run()
            let data = outPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()
            if let text = String(data: data, encoding: .utf8),
                let dev = parseWifiDevice(from: text)
            {
                return dev
            }
        } catch {}
        return "en0"
    }

    // macOS networksetup -setairportnetwork 在未找到热点或加入失败时仍常返回退出码 0，
    // 必须结合标准输出/错误文本判断是否真正加入成功。
    static func parseAutoJoinResult(exitCode: Int32, output: String) -> AutoJoinOutcome {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if exitCode == 0 && trimmed.isEmpty { return .joined }
        if trimmed.lowercased().contains("could not find") { return .notFound }
        return .failed(trimmed.isEmpty ? "退出码 \(exitCode)" : String(trimmed.prefix(120)))
    }

    // 使用系统原生 networksetup 尝试切到录音豆热点（系统签名程序可在无定位弹窗下识别 SSID）。
    static func tryAutoJoin(
        ssid: String, password: String, device: String? = nil,
        completion: @escaping (AutoJoinOutcome) -> Void
    ) {
        DispatchQueue.global(qos: .userInitiated).async {
            let dev = device ?? wifiDeviceName()
            let outcome: AutoJoinOutcome
            do {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: "/usr/sbin/networksetup")
                proc.arguments = ["-setairportnetwork", dev, ssid, password]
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
                let outText = String(data: outData, encoding: .utf8) ?? ""
                let errText = String(data: errData, encoding: .utf8) ?? ""
                let combined = [outText, errText]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                outcome = parseAutoJoinResult(exitCode: proc.terminationStatus, output: combined)
            } catch {
                outcome = .failed(error.localizedDescription)
            }
            DispatchQueue.main.async { completion(outcome) }
        }
    }
}

// RFC 6455 帧编解码（与设备嵌入式 HTTP/WS 大小写敏感解析完全兼容）。
enum WSCodec {
    enum Message: Equatable {
        case text(String)
        case binary(Data)
        case ping(Data)
        case close
    }

    static func buildUpgradeRequest(host: String, port: UInt16, key: String) -> Data {
        let hostHeader = "\(host):\(port)"
        let req =
            "GET / HTTP/1.1\r\n"
            + "Host: \(hostHeader)\r\n"
            + "Upgrade: websocket\r\n"
            + "Connection: Upgrade\r\n"
            + "Sec-WebSocket-Key: \(key)\r\n"
            + "Sec-WebSocket-Version: 13\r\n"
            + "Accept-Encoding: gzip\r\n"
            + "User-Agent: okhttp/3.12.13.18\r\n"
            + "\r\n"
        return Data(req.utf8)
    }

    static func expectedAccept(for key: String) -> String {
        let magic = key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"
        let digest = Insecure.SHA1.hash(data: Data(magic.utf8))
        return Data(digest).base64EncodedString()
    }

    static func verifyUpgradeResponse(_ headerData: Data, key: String) -> Bool {
        guard let text = String(data: headerData, encoding: .utf8) else { return false }
        let lines = text.components(separatedBy: "\r\n")
        guard let statusLine = lines.first, statusLine.contains(" 101 ") else { return false }
        let expected = expectedAccept(for: key)
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "sec-websocket-accept" {
                return parts[1].trimmingCharacters(in: .whitespaces) == expected
            }
        }
        return false
    }

    static func encodeClientFrame(opcode: UInt8, payload: Data, mask: [UInt8]? = nil) -> Data {
        let maskBytes = mask ?? Array(BindingStore.randomBytes(4))
        var out = Data()
        out.append(0x80 | (opcode & 0x0F))
        let len = payload.count
        if len < 126 {
            out.append(0x80 | UInt8(len))
        } else if len <= 65535 {
            out.append(0x80 | 126)
            out.append(UInt8((len >> 8) & 0xFF))
            out.append(UInt8(len & 0xFF))
        } else {
            out.append(0x80 | 127)
            for shift in stride(from: 56, through: 0, by: -8) {
                out.append(UInt8((UInt64(len) >> shift) & 0xFF))
            }
        }
        out.append(contentsOf: maskBytes)
        var masked = Data(capacity: len)
        for (i, b) in payload.enumerated() {
            masked.append(b ^ maskBytes[i & 3])
        }
        out.append(masked)
        return out
    }

    static func decodeFrames(from buffer: inout Data) -> [Message] {
        var messages: [Message] = []
        while buffer.count >= 2 {
            let b0 = buffer[buffer.startIndex]
            let b1 = buffer[buffer.startIndex + 1]
            let opcode = b0 & 0x0F
            let masked = (b1 & 0x80) != 0
            var len = UInt64(b1 & 0x7F)
            var idx = 2
            if len == 126 {
                guard buffer.count >= idx + 2 else { break }
                len = (UInt64(buffer[buffer.startIndex + idx]) << 8) | UInt64(buffer[buffer.startIndex + idx + 1])
                idx += 2
            } else if len == 127 {
                guard buffer.count >= idx + 8 else { break }
                len = 0
                for k in 0..<8 { len = (len << 8) | UInt64(buffer[buffer.startIndex + idx + k]) }
                idx += 8
            }
            let maskLen = masked ? 4 : 0
            guard len <= 16_777_216, UInt64(buffer.count) >= UInt64(idx + maskLen) + len else { break }
            var maskKey: [UInt8] = []
            if masked {
                let s = buffer.startIndex + idx
                maskKey = Array(buffer[s..<(s + 4)])
                idx += 4
            }
            let pStart = buffer.startIndex + idx
            let pEnd = pStart + Int(len)
            var payload = Data(buffer[pStart..<pEnd])
            if masked {
                for i in 0..<payload.count { payload[i] ^= maskKey[i & 3] }
            }
            buffer.removeFirst(idx + Int(len))
            switch opcode {
            case 0x01:
                if let s = String(data: payload, encoding: .utf8) { messages.append(.text(s)) }
            case 0x02:
                messages.append(.binary(payload))
            case 0x08:
                messages.append(.close)
            case 0x09:
                messages.append(.ping(payload))
            default:
                break
            }
        }
        return messages
    }
}

enum WifiExportError: LocalizedError {
    case cancelled
    case subnetTimeout
    case handshakeFailed
    case transferFailed(String)

    var errorDescription: String? {
        switch self {
        case .cancelled: return "已取消 Wi-Fi 快传"
        case .subnetTimeout: return "35 秒内未连上录音豆热点（设备热点已自动关闭），正在重连蓝牙…"
        case .handshakeFailed: return "未能连上录音豆 Wi-Fi 服务（443），请确认已连上热点且靠近 Mac"
        case .transferFailed(let detail): return "Wi-Fi 快传失败：\(detail)"
        }
    }
}

// 完整的单文件 Wi-Fi SoftAP WSS 快传会话（支持加密解密、进度回报、UDP 保活与 FINISH 优雅关闭）。
final class WifiClipTransfer {
    private let endpoint: WifiEndpoint
    private let clip: Clip
    private let sessionKey: Data
    private let queue = DispatchQueue(label: "io.github.mas-works.beanmic.wifi")
    private var conn: NWConnection?
    private var udp: NWConnection?
    private var udpTimer: DispatchSourceTimer?
    private var timeoutWork: DispatchWorkItem?
    private var rawBuffer = Data()
    private var upgraded = false
    private var wsKey = ""
    private var assembler = Assembler()
    private var offline: OfflineAudio?
    private var lastReportedFrames = 0
    private var finished = false
    private var attempt = 0

    private let progress: (String) -> Void
    private let completion: (Result<ExportedClip, Error>) -> Void

    init(
        endpoint: WifiEndpoint,
        clip: Clip,
        sessionKey: Data,
        progress: @escaping (String) -> Void,
        completion: @escaping (Result<ExportedClip, Error>) -> Void
    ) {
        self.endpoint = endpoint
        self.clip = clip
        self.sessionKey = sessionKey
        self.progress = progress
        self.completion = completion
    }

    func start() {
        queue.async { [weak self] in self?.connectAttempt() }
    }

    func cancel() {
        queue.async { [weak self] in
            self?.finish(.failure(WifiExportError.cancelled))
        }
    }

    private func connectAttempt() {
        guard !finished else { return }
        attempt += 1
        upgraded = false
        rawBuffer.removeAll(keepingCapacity: true)
        assembler = Assembler()
        offline = nil
        lastReportedFrames = 0
        wsKey = BindingStore.randomBytes(16).base64EncodedString()

        report("正在连接录音豆 Wi-Fi 服务（\(attempt)/5）…")
        let tlsOpts = NWProtocolTLS.Options()
        // 仅用于设备局域网 SoftAP（192.168.x.x）的自签名证书。
        sec_protocol_options_set_verify_block(
            tlsOpts.securityProtocolOptions,
            { _, _, complete in complete(true) },
            queue
        )
        let params = NWParameters(tls: tlsOpts, tcp: NWProtocolTCP.Options())
        // 强制直连 Wi-Fi 网卡且绕过系统 HTTP/HTTPS/SOCKS 代理（防止 127.0.0.1 代理劫持 192.168.43.1 导致 ENETDOWN）。
        params.preferNoProxies = true
        params.requiredInterfaceType = .wifi
        let c = NWConnection(
            host: NWEndpoint.Host(endpoint.ip),
            port: NWEndpoint.Port(rawValue: endpoint.port) ?? 443,
            using: params
        )
        conn = c
        armTimeout(seconds: 12)
        c.stateUpdateHandler = { [weak self] state in
            guard let self, self.conn === c, !self.finished else { return }
            switch state {
            case .ready:
                let req = WSCodec.buildUpgradeRequest(
                    host: self.endpoint.ip, port: self.endpoint.port, key: self.wsKey)
                c.send(
                    content: req,
                    completion: .contentProcessed { [weak self] err in
                        if let err { self?.retryOrFail(err.localizedDescription) }
                    })
                self.receiveLoop(on: c)
            case .failed(let err):
                self.retryOrFail(err.localizedDescription)
            case .waiting(let err):
                // macOS 首次访问本地网络会弹出权限确认框，此时保持连接等待用户点击「允许」即可自动继续，不消耗重试次数。
                if c.currentPath?.unsatisfiedReason == .localNetworkDenied {
                    self.armTimeout(seconds: 30)
                    self.report("请在系统弹窗点「允许」访问本地网络…")
                } else {
                    self.retryOrFail(err.localizedDescription)
                }
            default:
                break
            }
        }
        c.start(queue: queue)
    }

    private func retryOrFail(_ reason: String) {
        guard !finished else { return }
        teardownConnectionOnly()
        if attempt < 5 && offline == nil {
            queue.asyncAfter(deadline: .now() + 1.2) { [weak self] in self?.connectAttempt() }
        } else {
            finish(.failure(WifiExportError.transferFailed(reason)))
        }
    }

    private func receiveLoop(on c: NWConnection) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, err in
            guard let self, self.conn === c, !self.finished else { return }
            if let data, !data.isEmpty {
                self.rawBuffer.append(data)
                self.processIncoming(on: c)
            }
            if let err {
                self.retryOrFail(err.localizedDescription)
                return
            }
            if isComplete {
                if !self.finished { self.retryOrFail("连接提前断开") }
                return
            }
            if !self.finished { self.receiveLoop(on: c) }
        }
    }

    private func processIncoming(on c: NWConnection) {
        if !upgraded {
            guard let range = rawBuffer.range(of: Data("\r\n\r\n".utf8)) else { return }
            let header = Data(rawBuffer[rawBuffer.startIndex..<range.upperBound])
            rawBuffer.removeSubrange(rawBuffer.startIndex..<range.upperBound)
            guard WSCodec.verifyUpgradeResponse(header, key: wsKey) else {
                retryOrFail("WebSocket 握手校验失败")
                return
            }
            upgraded = true
            startUdpKeepalive()
            armTimeout(seconds: 20)
            report("Wi-Fi 已连接，正在请求录音文件…")
            let reqHex = WifiCommands.fileHeaderRequestHex(fileId: clip.id, transferredSize: 0)
            sendText(reqHex, on: c)
        }

        for msg in WSCodec.decodeFrames(from: &rawBuffer) {
            if finished { return }
            switch msg {
            case .ping(let payload):
                let pong = WSCodec.encodeClientFrame(opcode: 0x0A, payload: payload)
                c.send(content: pong, completion: .idempotent)
            case .binary(let bin):
                handleProtocolBytes(bin, on: c)
            case .text(let txt):
                let trimmed = txt.trimmingCharacters(in: .whitespacesAndNewlines)
                if trimmed.count >= 20, trimmed.lowercased().hasPrefix("09"),
                    let bytes = BindingStore.decodeHex(trimmed)
                {
                    handleProtocolBytes(bytes, on: c)
                }
            case .close:
                if !finished { finish(.failure(WifiExportError.transferFailed("设备提前关闭连接"))) }
            }
        }
    }

    private func handleProtocolBytes(_ bytes: Data, on c: NWConnection) {
        for packet in assembler.feed(bytes) where !finished {
            guard packet.type == 0x1A || packet.type == 0x1B else { continue }
            do {
                switch packet.code {
                case 0x07:
                    let dec = try OfflineAudio(head: packet, expected: clip.id, session: sessionKey)
                    offline = dec
                    armTimeout(seconds: 20)
                    let totalSec = max(1, dec.expectedFrames / 50)
                    report("Wi-Fi 导出 0%（0/\(totalSec)秒）…")
                case 0x08, 0x12:
                    guard let dec = offline else { continue }
                    try dec.append(packet)
                    armTimeout(seconds: 20)
                    if dec.receivedFrames - lastReportedFrames >= 200 {
                        lastReportedFrames = dec.receivedFrames
                        let total = max(1, dec.expectedFrames)
                        let pct = min(99, dec.receivedFrames * 100 / total)
                        let doneSec = dec.receivedFrames / 50
                        let totalSec = max(1, total / 50)
                        report("Wi-Fi 导出 \(pct)%（\(doneSec)/\(totalSec)秒）…")
                    }
                case 0x0A:
                    guard let dec = offline else { continue }
                    let ogg = try dec.finalizeOgg()
                    let exported = ExportedClip(
                        clip: clip,
                        oggData: ogg,
                        frameCount: dec.receivedFrames,
                        highlightOffsetsMs: dec.highlightOffsetsMs
                    )
                    // 发送 FINISH 与 1A/0A 通知设备关闭 SoftAP 热点。
                    sendText("FINISH", on: c)
                    queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                        if let active = self?.conn {
                            self?.sendText(WifiCommands.transferCompleteHex(), on: active)
                        }
                        self?.queue.asyncAfter(deadline: .now() + 0.15) {
                            self?.finish(.success(exported))
                        }
                    }
                    return
                default:
                    break
                }
            } catch {
                finish(.failure(WifiExportError.transferFailed("音频解密或校验失败")))
                return
            }
        }
    }

    private func sendText(_ text: String, on c: NWConnection) {
        let frame = WSCodec.encodeClientFrame(opcode: 0x01, payload: Data(text.utf8))
        c.send(content: frame, completion: .idempotent)
    }

    private func startUdpKeepalive() {
        let udpParams = NWParameters.udp
        udpParams.preferNoProxies = true
        udpParams.requiredInterfaceType = .wifi
        let u = NWConnection(
            host: NWEndpoint.Host(endpoint.ip), port: 32003, using: udpParams)
        udp = u
        u.start(queue: queue)
        let payload = Data("soundcore-keep-alive-unicast".utf8)
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 2.0)
        t.setEventHandler { [weak u] in
            u?.send(content: payload, completion: .idempotent)
        }
        udpTimer = t
        t.resume()
    }

    private func armTimeout(seconds: TimeInterval) {
        timeoutWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.retryOrFail("传输超时")
        }
        timeoutWork = work
        queue.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func teardownConnectionOnly() {
        timeoutWork?.cancel()
        timeoutWork = nil
        udpTimer?.cancel()
        udpTimer = nil
        udp?.cancel()
        udp = nil
        conn?.stateUpdateHandler = nil
        conn?.cancel()
        conn = nil
    }

    private func finish(_ result: Result<ExportedClip, Error>) {
        guard !finished else { return }
        finished = true
        teardownConnectionOnly()
        DispatchQueue.main.async { self.completion(result) }
    }

    private func report(_ msg: String) {
        DispatchQueue.main.async { self.progress(msg) }
    }
}
