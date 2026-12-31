import CoreBluetooth
import Foundation
import os

struct ExportedClip {
    let clip: Clip
    let oggData: Data
    let frameCount: Int
    let highlightOffsetsMs: [UInt32]
}

enum RecorderLossReason: Equatable {
    case bluetoothDropped
    case scanTimeout
    case connectFailed
    case externalRecording
    case bluetoothUnavailable
    case protocolError
}

// 只有用户选了设备才连接。预连接只查状态、协商会话并（在已绑定时）鉴权和核对目录，不启动录音。
final class Recorder: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let service = CBUUID(string: "020CF5DA-0000-1000-8000-00805F9B34FB")
    static let writer = CBUUID(string: "00007777-0000-1000-8000-00805F9B34FB")
    static let reader = CBUUID(string: "00008888-0000-1000-8000-00805F9B34FB")

    enum AuthState: Equatable {
        case idle
        case sessionHandshake
        case authenticating
        case needsBind(UInt8)
        case waitingButton
        case authenticated
        case unbinding
    }

    private final class ExportTask {
        let clip: Clip
        let sessionKey: Data
        var audio: OfflineAudio?
        var lastReportedFrames = 0
        let progress: (String) -> Void
        let completion: (Result<ExportedClip, Error>) -> Void
        init(
            clip: Clip, sessionKey: Data,
            progress: @escaping (String) -> Void,
            completion: @escaping (Result<ExportedClip, Error>) -> Void
        ) {
            self.clip = clip
            self.sessionKey = sessionKey
            self.progress = progress
            self.completion = completion
        }
    }

    private final class DeleteTask {
        var remaining: [Clip]
        let removedIds: Set<UInt32>
        let before: [Clip]
        var verifying = false
        let completion: (Result<Int, Error>) -> Void
        init(allTargets: [Clip], before: [Clip], completion: @escaping (Result<Int, Error>) -> Void) {
            self.remaining = Array(allTargets.dropFirst())
            self.removedIds = Set(allTargets.map(\.id))
            self.before = before
            self.completion = completion
        }
    }

    private final class WifiOpenTask {
        let ssid: String
        let password: String
        let completion: (Result<WifiEndpoint, Error>) -> Void
        init(ssid: String, password: String, completion: @escaping (Result<WifiEndpoint, Error>) -> Void) {
            self.ssid = ssid
            self.password = password
            self.completion = completion
        }
    }

    private final class OrphanRecoveryTask {
        enum Stage {
            case pausing
            case closing
            case postInfo
            case postList
            case deleting
            case verifying
        }
        let orphan: OrphanedRecording
        let otherClipIds: Set<UInt32>
        let startedFromRecording: Bool
        var stage: Stage
        var ackClose = false
        var closeGraceUntil: Instant = .infinity
        init(
            orphan: OrphanedRecording,
            otherClipIds: Set<UInt32>,
            startedFromRecording: Bool,
            stage: Stage
        ) {
            self.orphan = orphan
            self.otherClipIds = otherClipIds
            self.startedFromRecording = startedFromRecording
            self.stage = stage
        }
    }

    private static let log = Logger(subsystem: "io.github.mas-works.beanmic", category: "recorder")
    private let store: BindingStore
    private var manager: CBCentralManager?
    var known: UUID?
    var autoConnectSingle = false
    var suppressDisconnectForWifi = false
    var orphanToRecover: OrphanedRecording?
    private(set) var recoveredOrphanResult: OrphanRecoveryResult?
    private(set) var lastConnectedDeviceID: UUID?
    var currentSessionKey: Data? { keys.key }
    var gaps: Int { audio?.gaps ?? 0 }
    private var selected: CBPeripheral?
    private var out: CBCharacteristic?
    private var assembler = Assembler()
    private var keys = SessionKeys()
    private var audio: LiveAudio?
    private var bindAttempt: BindAttempt?
    private var pendingAuth: (record: BindingRecord, timestamp: UInt32)?
    private var exportTask: ExportTask?
    private var deleteTask: DeleteTask?
    private var wifiOpenTask: WifiOpenTask?
    private var recoveryTask: OrphanRecoveryTask?
    private var sawRecordingOnConnect = false
    private var autoConnectAt: Instant = .infinity

    private(set) var candidates: [UUID: CBPeripheral] = [:]
    private(set) var firmware = ""
    private(set) var battery = ""
    private(set) var boxBattery = ""
    private(set) var coinCharging = false
    private(set) var ready = false
    private(set) var authState: AuthState = .idle
    private(set) var deviceClips: [Clip] = []
    private var coinLevelRaw: UInt8 = 0xFF
    private var lastBatteryPoll: Instant = 0
    private static let batteryPollInterval: TimeInterval = 180

    var needsBind: Bool {
        if case .needsBind = authState { return true }
        return false
    }
    var waitingButton: Bool { authState == .waitingButton }
    var hasSavedBinding: Bool { store.load() != nil }
    var savedDeviceID: UUID? { store.load()?.deviceId.flatMap(UUID.init(uuidString:)) }
    var isExporting: Bool { exportTask != nil || deleteTask != nil || wifiOpenTask != nil }
    var isRecoveringOrphan: Bool { recoveryTask != nil }
    private var hasCleanSnapshot = false
    var knownCleanLibrary: Library? {
        guard ready, authState == .authenticated, hasCleanSnapshot,
            deviceClips.allSatisfy({ $0.id > 0 && $0.end >= $0.id })
        else { return nil }
        return Dictionary(uniqueKeysWithValues: deviceClips.map { ($0.id, $0) })
    }
    func markSnapshotDirty() { hasCleanSnapshot = false }

    private var expired: Instant = .infinity
    private var sentKey = false
    private var checkingDirectory = false
    private var directoryPage: UInt16 = 0
    private var directoryRows: [Clip] = []
    private var stopped = false
    private var job: Dictation?

    var note: (String) -> Void = { _ in }
    var lost: (String) -> Void = { _ in }
    var onLoss: ((String, RecorderLossReason) -> Void)?
    var unbound: (String) -> Void = { _ in }
    var pcm: ([Int16]) -> Void = { _ in }

    init(store: BindingStore = BindingStore()) {
        self.store = store
        super.init()
    }

    func scan(timeout: TimeInterval = 25, initialStatus: String = "正在查找录音豆…") {
        guard manager == nil else { return }
        note(initialStatus)
        expired = uptime() + timeout
        manager = CBCentralManager(delegate: self, queue: .main)
    }

    func tick(_ now: Instant) {
        if let task = recoveryTask, task.stage == .closing, task.ackClose, now >= task.closeGraceUntil {
            task.closeGraceUntil = .infinity
            beginRecoveryPostInfo(task, now: now)
        }
        if selected == nil && now >= autoConnectAt {
            autoConnectAt = .infinity
            if autoConnectSingle, candidates.count == 1, let id = candidates.keys.first {
                connect(id)
                return
            }
        }
        if now > expired {
            expired = .infinity
            if authState == .waitingButton {
                bindAttempt = nil
                authState = .needsBind(0xFF)
                note("等待按键确认超时，请在菜单重试「绑定到本机 Mac」")
            } else if recoveryTask != nil {
                fail("自动停止断连前残留录音超时，请检查录音豆", reason: .protocolError)
            } else if let task = wifiOpenTask {
                wifiOpenTask = nil
                task.completion(.failure(BeanError.device))
            } else if let task = exportTask {
                exportTask = nil
                task.completion(.failure(BeanError.device))
            } else if let task = deleteTask {
                deleteTask = nil
                checkingDirectory = false
                task.completion(.failure(BeanError.device))
            } else if selected == nil, !candidates.isEmpty {
                manager?.stopScan()
                note("请在菜单选择录音豆")
            } else {
                fail("连接超时，请检查距离或手机蓝牙占用", reason: .scanTimeout)
            }
        }
        job?.tick(now)
        if ready && !stopped && job == nil && exportTask == nil && deleteTask == nil
            && wifiOpenTask == nil && recoveryTask == nil && !checkingDirectory && !suppressDisconnectForWifi
            && (now - lastBatteryPoll >= Self.batteryPollInterval)
        {
            lastBatteryPoll = now
            write(Packet.out(0x01, 0x03))
        }
    }

    // 空闲时按需触发一次轻量 01/03 电量查询（例如展开菜单栏时），避免干扰录音或导出任务。
    func refreshBatteryIfIdle(now: Instant = uptime(), minInterval: TimeInterval = 30) {
        guard ready && !stopped && job == nil && exportTask == nil && deleteTask == nil
            && wifiOpenTask == nil && recoveryTask == nil && !checkingDirectory && !suppressDisconnectForWifi
            && (now - lastBatteryPoll >= minInterval)
        else { return }
        lastBatteryPoll = now
        write(Packet.out(0x01, 0x03))
    }

    private func formatBatteryText() {
        guard coinLevelRaw <= 9 else {
            battery = "未知"
            return
        }
        let pct = "约 \((Int(coinLevelRaw) + 1) * 10)%"
        battery = coinCharging ? "\(pct) 充电中" : pct
    }

    private func applyBattery(coinLevel: UInt8, boxLevel: UInt8?, now: Instant) {
        coinLevelRaw = coinLevel
        if let boxLevel, boxLevel <= 9 {
            boxBattery = "约 \((Int(boxLevel) + 1) * 10)%"
        }
        lastBatteryPoll = now
        formatBatteryText()
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard !stopped else { return }
        switch central.state {
        case .poweredOn:
            guard selected == nil else { return }
            // 若系统底层仍保持着与该 D3200 的 GATT 连接，直接接管；否则先扫描广播再连，
            // 避免 macOS 对刚断开设备的 retrievePeripherals 盲连卡死直至超时。
            let alreadyConnected = central.retrieveConnectedPeripherals(withServices: [Self.service])
            if let known, let match = alreadyConnected.first(where: { $0.identifier == known }) {
                candidates[match.identifier] = match
                connect(match.identifier)
                return
            }
            if autoConnectSingle, alreadyConnected.count == 1, let only = alreadyConnected.first {
                candidates[only.identifier] = only
                connect(only.identifier)
                return
            }
            central.scanForPeripherals(
                withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        case .unknown: break
        case .unauthorized: fail("需要蓝牙权限，请到系统设置中允许后重试", reason: .bluetoothUnavailable)
        default: fail("蓝牙不可用，已停止连接", reason: .bluetoothUnavailable)
        }
    }

    func centralManager(
        _ central: CBCentralManager, didDiscover p: CBPeripheral,
        advertisementData ad: [String: Any], rssi: NSNumber
    ) {
        guard !stopped, selected == nil else { return }
        let name = (ad[CBAdvertisementDataLocalNameKey] as? String ?? p.name ?? "").lowercased()
        let services = ad[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []
        guard services.contains(Self.service) || name.contains("soundcore work") || name.contains("d3200")
        else { return }
        candidates[p.identifier] = p
        if p.identifier == known {
            connect(p.identifier)
            return
        }
        if autoConnectSingle {
            if candidates.count == 1 {
                autoConnectAt = uptime() + 1.2
                note("已发现录音豆，正在自动连接…")
            } else {
                autoConnectAt = .infinity
                note("发现 \(candidates.count) 颗，请在菜单选择")
            }
            return
        }
        note("发现 \(candidates.count) 颗，请在菜单选择")
    }

    func connect(_ id: UUID) {
        guard !stopped, selected == nil, let p = candidates[id] else { return }
        autoConnectAt = .infinity
        manager?.stopScan()
        candidates = [:]
        selected = p
        lastConnectedDeviceID = id
        p.delegate = self
        expired = uptime() + 15
        note("正在连接录音豆…")
        manager?.connect(p)
    }

    func centralManager(_ central: CBCentralManager, didConnect p: CBPeripheral) {
        if selected === p { p.discoverServices([Self.service]) }
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect p: CBPeripheral, error: Error?) {
        if selected === p { fail("连接失败，请确认手机已释放蓝牙", reason: .connectFailed) }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral p: CBPeripheral, error: Error?) {
        guard selected === p else { return }
        if suppressDisconnectForWifi {
            ready = false
            selected = nil
            out = nil
            return
        }
        fail("蓝牙断开", reason: .bluetoothDropped)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverServices error: Error?) {
        guard selected === p else { return }
        guard error == nil, let s = p.services?.first(where: { $0.uuid == Self.service }) else {
            fail("未找到 D3200 服务")
            return
        }
        p.discoverCharacteristics([Self.writer, Self.reader], for: s)
    }

    func peripheral(_ p: CBPeripheral, didDiscoverCharacteristicsFor s: CBService, error: Error?) {
        guard selected === p else { return }
        guard error == nil, let w = s.characteristics?.first(where: { $0.uuid == Self.writer }),
            let r = s.characteristics?.first(where: { $0.uuid == Self.reader }),
            w.properties.contains(.write), r.properties.contains(.notify)
        else {
            fail("设备不支持所需的读写通道")
            return
        }
        out = w
        p.setNotifyValue(true, for: r)
    }

    func peripheral(_ p: CBPeripheral, didUpdateNotificationStateFor c: CBCharacteristic, error: Error?) {
        guard selected === p else { return }
        guard error == nil, c.isNotifying else {
            fail("无法订阅设备状态")
            return
        }
        write(BeanCommand.info.data)
    }
    func peripheral(_ p: CBPeripheral, didWriteValueFor c: CBCharacteristic, error: Error?) {
        if selected === p && error != nil { fail("蓝牙写入失败", reason: .bluetoothDropped) }
    }

    func peripheral(_ p: CBPeripheral, didUpdateValueFor c: CBCharacteristic, error: Error?) {
        guard selected === p, c.uuid == Self.reader else { return }
        guard error == nil, let value = c.value else {
            fail("读取通知失败", reason: .bluetoothDropped)
            return
        }
        for packet in assembler.feed(value) where !stopped {
            do { try receive(packet) } catch {
                if let job, job.stage == .starting || job.stage == .streaming {
                    job.stop(uptime(), reason: "实时流校验失败，请检查设备")
                } else if let task = exportTask {
                    exportTask = nil
                    expired = .infinity
                    task.completion(.failure(error))
                } else if authState == .waitingButton {
                    bindAttempt = nil
                    authState = .needsBind(0xFF)
                    expired = .infinity
                    note("绑定握手校验失败，请重试")
                } else {
                    fail("设备回复无法校验")
                }
            }
        }
    }

    #if OFFLINE_TEST
        // 仅测试二进制包含此端口，不创建蓝牙管理器、不触碰硬件。
        var mockSend: ((Data) -> Void)?
        func mockNotification(_ data: Data) throws {
            precondition(manager == nil && mockSend != nil)
            for frame in assembler.feed(data) { try receive(frame) }
        }
    #endif

    private func write(_ bytes: Data) {
        #if OFFLINE_TEST
            if let mockSend {
                mockSend(bytes)
                return
            }
        #endif
        guard !stopped, let p = selected, let out, p.state == .connected,
            bytes.count <= p.maximumWriteValueLength(for: .withResponse)
        else {
            fail("蓝牙写入不可用", reason: .bluetoothDropped)
            return
        }
        p.writeValue(bytes, for: out, type: .withResponse)
    }

    // 主动发起 0B/87 绑定流程；需在 60 秒内按一下设备或充电盒按键完成确认。
    func startBind() {
        guard !stopped, keys.key != nil, job == nil, exportTask == nil, deleteTask == nil,
            authState != .waitingButton, authState != .unbinding
        else { return }
        let attempt = BindAttempt(deviceId: selected?.identifier.uuidString)
        bindAttempt = attempt
        ready = false
        authState = .waitingButton
        expired = uptime() + 65
        note("正在向录音豆发起绑定…")
        write(attempt.request)
    }

    // 主动发送 0B/87 [0x00] 解绑本机并清除本地凭据，方便切回手机飞书。
    func unbindFromMac() {
        guard !stopped, ready, job == nil, exportTask == nil, deleteTask == nil else { return }
        ready = false
        authState = .unbinding
        expired = uptime() + 6
        note("正在向录音豆发送解绑指令…")
        write(AuthBuilder.unbindPacket)
    }

    func refreshLibrary() {
        guard !stopped, ready, job == nil, exportTask == nil, deleteTask == nil, recoveryTask == nil,
            !checkingDirectory
        else {
            return
        }
        recoveredOrphanResult = nil
        beginDirectoryCheck(now: uptime(), statusMessage: "正在刷新设备录音列表…")
    }

    func openWifiSoftAp(completion: @escaping (Result<WifiEndpoint, Error>) -> Void) {
        guard !stopped, ready, job == nil, exportTask == nil, deleteTask == nil, wifiOpenTask == nil,
            keys.key != nil
        else {
            completion(.failure(BeanError.device))
            return
        }
        let creds = WifiCommands.generateCredentials()
        wifiOpenTask = WifiOpenTask(ssid: creds.ssid, password: creds.password, completion: completion)
        expired = uptime() + 20
        note("正在开启录音豆 Wi-Fi 热点…")
        write(WifiCommands.openSoftAp(ssid: creds.ssid, password: creds.password))
    }

    func closeWifiSoftAp() {
        guard !stopped, selected?.state == .connected, out != nil else { return }
        write(WifiCommands.closeSoftAp)
    }

    func exportClip(
        _ clip: Clip,
        progress: @escaping (String) -> Void,
        completion: @escaping (Result<ExportedClip, Error>) -> Void
    ) {
        guard !stopped, ready, job == nil, exportTask == nil, deleteTask == nil, let sessionKey = keys.key
        else {
            completion(.failure(BeanError.device))
            return
        }
        let task = ExportTask(
            clip: clip, sessionKey: sessionKey, progress: progress, completion: completion)
        exportTask = task
        expired = uptime() + 10
        progress("正在向录音豆请求音频头…")
        write(BeanCommand.download(clip.id).data)
    }

    func deleteClip(_ clip: Clip, completion: @escaping (Result<Void, Error>) -> Void) {
        deleteClips([clip]) { result in
            completion(result.map { _ in () })
        }
    }

    func deleteClips(_ clips: [Clip], completion: @escaping (Result<Int, Error>) -> Void) {
        let validIds = Set(deviceClips.map(\.id))
        let targets = clips.filter { validIds.contains($0.id) }
        guard !stopped, ready, job == nil, exportTask == nil, deleteTask == nil, let first = targets.first
        else {
            completion(.failure(BeanError.device))
            return
        }
        let task = DeleteTask(allTargets: targets, before: deviceClips, completion: completion)
        deleteTask = task
        expired = uptime() + 10
        note(targets.count == 1 ? "正在删除该条设备录音…" : "正在删除设备录音（1/\(targets.count)）…")
        write(BeanCommand.delete(first.id).data)
    }

    func begin(_ next: Dictation) {
        guard ready, job == nil, exportTask == nil, deleteTask == nil, !stopped else {
            next.stop(uptime())
            return
        }
        job = next
        audio = nil
        next.send = { [weak self, weak next] command in
            guard let self, let next, self.job === next else { return }
            self.write(command.data)
        }
        next.begin(uptime())
    }

    func releaseJob() {
        job = nil
        audio = nil
    }

    private func beginRecoveryPostInfo(_ task: OrphanRecoveryTask, now: Instant) {
        task.stage = .postInfo
        expired = now + 5
        Self.log.notice("orphan recovery -> postInfo fileId=\(task.orphan.fileId, privacy: .public)")
        note("正在确认残留录音已停止…")
        write(BeanCommand.info.data)
    }

    private func finishOrphanRecovery(
        result: OrphanRecoveryResult, rows: [Clip], cleanSnapshot: Bool, now: Instant
    ) {
        Self.log.notice("orphan recovery done cleanSnapshot=\(cleanSnapshot, privacy: .public) clips=\(rows.count, privacy: .public)")
        recoveryTask = nil
        sawRecordingOnConnect = false
        orphanToRecover = nil
        recoveredOrphanResult = result
        deviceClips = rows.sorted(by: { $0.id > $1.id })
        hasCleanSnapshot = cleanSnapshot
        ready = true
        expired = .infinity
        let authLabel = authState == .authenticated ? "已鉴权 · " : ""
        let recoveryLabel: String
        switch result {
        case .cleaned:
            recoveryLabel = "已自动停止并清理断连前残留录音"
        case .stoppedKept:
            recoveryLabel = "已自动停止断连前残留录音（已保留）"
        case .alreadyEnded(_, deleted: true):
            recoveryLabel = "已自动清理断连前残留录音"
        case .alreadyEnded(_, deleted: false):
            recoveryLabel = "断连前残留录音未删除，请核对目录"
        }
        note("\(recoveryLabel) · \(firmware) · \(authLabel)\(deviceClips.count) 条录音")
    }

    private func beginDirectoryCheck(now: Instant, statusMessage: String) {
        checkingDirectory = true
        directoryPage = 0
        directoryRows = []
        expired = now + 8
        note(statusMessage)
        write(BeanCommand.list(0).data)
    }

    private func receive(_ frame: Packet) throws {
        let now = uptime()
        if ![8, 0x12].contains(frame.code) {
            FieldCheck.report(
                String(
                    format: "回执 %02X/%02X 成功 %d 长度 %d", Int(frame.type), Int(frame.code), frame.ok ? 1 : 0,
                    frame.body.count))
        }
        guard frame.ok else { throw BeanError.packet }
        let b = frame.body
        switch (frame.type, frame.code) {
        case (1, 1):
            guard b.count > 50, b[50] <= 1 else { throw BeanError.packet }
            firmware = String(decoding: b[3..<8], as: UTF8.self).trimmingCharacters(in: .controlCharacters)
            coinCharging = b[2] != 0
            applyBattery(coinLevel: b[1], boxLevel: b.count > 38 ? b[38] : nil, now: now)
            if let task = recoveryTask, task.stage == .postInfo {
                guard b[50] == 0 else {
                    fail("未能自动停止断连前残留录音，请检查录音豆", reason: .protocolError)
                    return
                }
                task.stage = .postList
                beginDirectoryCheck(now: now, statusMessage: "残留录音已停止，正在核对目录…")
                return
            }
            if ready {
                job?.info(isRecording: b[50] == 1, now: now)
                return
            }
            guard !sentKey else { return }
            if b[50] == 1 {
                // D3200 使用 BLE 随机 MAC 地址（RPA），断连重连后 macOS 分配的 CBPeripheral UUID 会轮换，
                // 因此不按 UUID 拒连，改为继续走 0B/8B 密码学鉴权 + 1B/0E 目录核对来确认归属。
                guard let orphan = orphanToRecover else {
                    Self.log.notice("01/01 recording=1 with no orphan -> reject")
                    fail("设备在录音，已退出，未接管", reason: .externalRecording)
                    return
                }
                Self.log.notice("01/01 recording=1 with orphan fileId=\(orphan.fileId, privacy: .public) -> continue handshake")
                sawRecordingOnConnect = true
                note("检测到设备仍在录音，正在鉴权核对是否为断连前会话…")
            }
            sentKey = true
            authState = .sessionHandshake
            write(keys.request)

        case (1, 3):
            // 01/03 电量主动上报或轮询回执：[录音头电量档位 0..9, 充电盒电量档位 0..9]
            guard b.count >= 2 else { return }
            applyBattery(coinLevel: b[0], boxLevel: b[1], now: now)

        case (1, 4):
            // 01/04 充电状态主动上报：[录音头充电 0/1, 充电盒充电 0/1]
            guard b.count >= 1 else { return }
            coinCharging = b[0] != 0
            formatBatteryText()

        case (0x2e, 1):
            guard sentKey, authState == .sessionHandshake, !ready, !checkingDirectory else { return }
            try keys.agree(frame)
            if let record = store.load() {
                let ts = AuthBuilder.nextTimestamp(after: record.lastTimestamp)
                let authFrame = try AuthBuilder.authPacket(record: record, timestamp: ts)
                pendingAuth = (record, ts)
                authState = .authenticating
                expired = now + 5
                note("蓝牙已连 · \(firmware) · 正在鉴权…")
                write(authFrame)
            } else {
                beginDirectoryCheck(now: now, statusMessage: "蓝牙已连 · \(firmware) · 未录音，检查目录…")
            }

        case (0x0b, 0x8b):
            guard authState == .authenticating, let pending = pendingAuth, b.count == 1 else { return }
            pendingAuth = nil
            let code = b[0]
            FieldCheck.report(String(format: "鉴权响应 0x%02X", Int(code)))
            if code == 0x00 {
                var updated = pending.record
                updated.lastTimestamp = pending.timestamp
                if let id = selected?.identifier.uuidString { updated.deviceId = id }
                try? store.save(updated)
                authState = .authenticated
                beginDirectoryCheck(now: now, statusMessage: "鉴权通过 · \(firmware) · 检查目录…")
            } else if code == 0xFD {
                authState = .needsBind(code)
                expired = .infinity
                note("\(firmware) · 设备未绑定（FD），请在菜单点「绑定到本机 Mac」")
            } else {
                let hex = String(format: "%02X", Int(code))
                authState = .needsBind(code)
                expired = .infinity
                note("\(firmware) · 本机密钥未通过鉴权（\(hex)），可能已绑其他设备，可在菜单重新绑定")
            }

        case (0x0b, 0x87):
            if authState == .waitingButton {
                if b == [0xFF] {
                    bindAttempt = nil
                    authState = .needsBind(0xFF)
                    expired = .infinity
                    note("\(firmware) · 绑定请求被设备拒绝（FF），请重试")
                } else {
                    expired = now + 62
                    note("请 60 秒内按一下录音豆或充电盒按键确认绑定…")
                }
            } else if authState == .unbinding {
                if b.isEmpty {
                    try? store.clear()
                    authState = .idle
                    let cb = unbound
                    disconnect()
                    cb("已解绑本机并清除本地密钥，现可在手机飞书重新绑定")
                } else {
                    let hex = b.map { String(format: "%02X", Int($0)) }.joined()
                    authState = .authenticated
                    ready = true
                    expired = .infinity
                    note("设备拒绝解绑（\(hex)）")
                }
            }

        case (0x0b, 0x88):
            guard authState == .waitingButton, let attempt = bindAttempt else { return }
            let record = try attempt.confirm(frame)
            try store.save(record)
            bindAttempt = nil
            authState = .authenticated
            FieldCheck.report("0B/88 绑定确认成功并已写入本地密钥")
            beginDirectoryCheck(now: now, statusMessage: "绑定成功 · 正在核对目录…")

        case (0x1b, 0x0e):
            guard checkingDirectory || job != nil else { return }
            if b.count == 1 {
                let code = b[0]
                let value = String(format: "%02X", Int(code))
                FieldCheck.report("目录短响应 0x" + value)
                if checkingDirectory && deleteTask == nil && job == nil && (code == 0xFF || code == 0xFE) {
                    checkingDirectory = false
                    authState = .needsBind(code)
                    expired = .infinity
                    let reason = code == 0xFE ? "设备未绑定（FE）" : "需要本机绑定鉴权（FF）"
                    note("\(firmware) · \(reason)，请在菜单点「绑定到本机 Mac」")
                    return
                }
                let message = code == 0xFF ? "设备未返回录音目录" : "无法确认录音目录"
                fail("\(firmware) · \(message)（\(value)），已停止")
                return
            }
            let rows = try frame.clips()
            FieldCheck.report("本页录音 \(rows.count) 条，未收尾 \(rows.filter { $0.end == 0 }.count) 条")
            if checkingDirectory {
                guard rows.allSatisfy({ $0.id > 0 && ($0.end == 0 || $0.end >= $0.id) }) else {
                    fail("录音目录异常，已停止")
                    return
                }
                for row in rows where !directoryRows.contains(where: { $0.id == row.id }) {
                    directoryRows.append(row)
                }
                if rows.count == 10 && directoryPage < 49 {
                    directoryPage += 1
                    expired = now + 8
                    write(BeanCommand.list(directoryPage).data)
                    return
                }
                checkingDirectory = false
                if let task = deleteTask, task.verifying {
                    deleteTask = nil
                    expired = .infinity
                    let expectedIds = Set(task.before.map(\.id)).subtracting(task.removedIds)
                    let actualIds = Set(directoryRows.map(\.id))
                    deviceClips = directoryRows.sorted(by: { $0.id > $1.id })
                    if actualIds == expectedIds {
                        hasCleanSnapshot = true
                        note("已核对并删除 \(task.removedIds.count) 条设备录音（剩余 \(deviceClips.count) 条）")
                        task.completion(.success(task.removedIds.count))
                    } else {
                        hasCleanSnapshot = false
                        note("删除后回读目录不符，请检查设备")
                        task.completion(.failure(BeanError.device))
                    }
                    return
                }
                if let task = recoveryTask {
                    switch task.stage {
                    case .postList:
                        guard directoryRows.allSatisfy({ $0.end >= $0.id }) else {
                            fail("残留录音尚未收尾，请检查录音豆", reason: .protocolError)
                            return
                        }
                        let actualIds = Set(directoryRows.map(\.id))
                        let nonOrphanIds = actualIds.subtracting([task.orphan.fileId])
                        if task.orphan.allowCleanup, actualIds.contains(task.orphan.fileId),
                            nonOrphanIds == task.otherClipIds
                        {
                            task.stage = .deleting
                            expired = now + 10
                            note("已停止断连前残留录音，正在自动清理…")
                            write(BeanCommand.delete(task.orphan.fileId).data)
                            return
                        }
                        if !actualIds.contains(task.orphan.fileId), actualIds == task.otherClipIds {
                            finishOrphanRecovery(
                                result: .cleaned(task.orphan.fileId), rows: directoryRows,
                                cleanSnapshot: true, now: now)
                            return
                        }
                        finishOrphanRecovery(
                            result: .stoppedKept(task.orphan.fileId), rows: directoryRows,
                            cleanSnapshot: true, now: now)
                        return
                    case .verifying:
                        let actualIds = Set(directoryRows.map(\.id))
                        if actualIds == task.otherClipIds {
                            let res: OrphanRecoveryResult =
                                task.startedFromRecording
                                ? .cleaned(task.orphan.fileId)
                                : .alreadyEnded(task.orphan.fileId, deleted: true)
                            finishOrphanRecovery(
                                result: res, rows: directoryRows, cleanSnapshot: true, now: now)
                        } else {
                            let res: OrphanRecoveryResult =
                                task.startedFromRecording
                                ? .stoppedKept(task.orphan.fileId)
                                : .alreadyEnded(task.orphan.fileId, deleted: false)
                            finishOrphanRecovery(
                                result: res, rows: directoryRows, cleanSnapshot: false, now: now)
                        }
                        return
                    default:
                        return
                    }
                }
                let openRows = directoryRows.filter { $0.end == 0 }
                if sawRecordingOnConnect {
                    guard let orphan = orphanToRecover else {
                        Self.log.notice("sawRecordingOnConnect without orphan -> reject")
                        fail("设备正在录其他录音，已退出，未接管", reason: .externalRecording)
                        return
                    }
                    // 05.00 固件在录音尚未 close 前，1B/0E 目录存在两种形态：
                    // (a) 列出该正在录制的文件（openRows == [orphan.fileId]）；
                    // (b) 尚未把未关档录音刷入目录索引（openRows 为空，且目录中没有任何 id >= orphan.fileId 的已收尾/更新录音）。
                    // 若出现其他未收尾 id，或目录中已出现 id >= orphan.fileId（说明原孤儿已结束且用户可能新开了会议），
                    // 一律按外部会议录音拒绝接管；停录后仍会在 postList 严格核对 actualIds.contains(orphan.fileId) 才允许删除。
                    let matchedOpenRow = (openRows.count == 1 && openRows[0].id == orphan.fileId)
                    let matchedUnindexedRecording =
                        openRows.isEmpty && !directoryRows.contains(where: { $0.id >= orphan.fileId })
                    guard matchedOpenRow || matchedUnindexedRecording else {
                        let openIds = openRows.map { String($0.id) }.joined(separator: ",")
                        let maxId = directoryRows.map(\.id).max() ?? 0
                        Self.log.notice("orphan mismatch on connect: expected=\(orphan.fileId, privacy: .public) open=[\(openIds, privacy: .public)] maxId=\(maxId, privacy: .public) total=\(self.directoryRows.count, privacy: .public)")
                        fail("设备正在录其他录音，已退出，未接管", reason: .externalRecording)
                        return
                    }
                    Self.log.notice("orphan matched on connect fileId=\(orphan.fileId, privacy: .public) openRow=\(matchedOpenRow, privacy: .public) total=\(self.directoryRows.count, privacy: .public) -> pause")
                    let otherIds = Set(directoryRows.map(\.id)).subtracting([orphan.fileId])
                    recoveryTask = OrphanRecoveryTask(
                        orphan: orphan, otherClipIds: otherIds, startedFromRecording: true, stage: .pausing)
                    expired = now + 5
                    note("已确认是断连前残留录音，正在自动停止…")
                    write(BeanCommand.pause.data)
                    return
                }
                if !openRows.isEmpty {
                    if let orphan = orphanToRecover,
                        openRows.count == 1, openRows[0].id == orphan.fileId
                    {
                        Self.log.notice("orphan matched open row fileId=\(orphan.fileId, privacy: .public) -> pause")
                        let otherIds = Set(directoryRows.map(\.id)).subtracting([orphan.fileId])
                        ready = false
                        recoveryTask = OrphanRecoveryTask(
                            orphan: orphan, otherClipIds: otherIds, startedFromRecording: true,
                            stage: .pausing)
                        expired = now + 5
                        note("发现断连前未收尾录音，正在自动停止…")
                        write(BeanCommand.pause.data)
                        return
                    }
                    fail("有尚未结束的录音，已停止", reason: .externalRecording)
                    return
                }
                if let orphan = orphanToRecover,
                    orphan.allowCleanup, directoryRows.contains(where: { $0.id == orphan.fileId })
                {
                    Self.log.notice("orphan already ended fileId=\(orphan.fileId, privacy: .public) -> delete")
                    let otherIds = Set(directoryRows.map(\.id)).subtracting([orphan.fileId])
                    ready = false
                    recoveryTask = OrphanRecoveryTask(
                        orphan: orphan, otherClipIds: otherIds, startedFromRecording: false, stage: .deleting)
                    expired = now + 10
                    note("发现断连前残留录音，正在自动清理…")
                    write(BeanCommand.delete(orphan.fileId).data)
                    return
                }
                orphanToRecover = nil
                deviceClips = directoryRows.sorted(by: { $0.id > $1.id })
                hasCleanSnapshot = true
                ready = true
                expired = .infinity
                let authLabel = authState == .authenticated ? "已鉴权 · " : ""
                note("已连接 · \(firmware) · \(authLabel)目录可读（\(deviceClips.count) 条录音）")
            } else {
                job?.files(rows, now: now)
            }

        case (0x18, 0x82):
            guard let control = b.first else { throw BeanError.packet }
            FieldCheck.report("控制回执  \(control)")
            if let task = recoveryTask {
                Self.log.notice("orphan recovery 18/82 control=\(control, privacy: .public)")
                switch (task.stage, control) {
                case (.pausing, 2):
                    task.stage = .closing
                    expired = now + 5
                    write(BeanCommand.close.data)
                case (.pausing, 0):
                    beginRecoveryPostInfo(task, now: now)
                case (.closing, 0):
                    task.ackClose = true
                    task.closeGraceUntil = now + 0.6
                    expired = now + 5
                default:
                    break
                }
                return
            }
            job?.control(control, now: now)

        case (0x1a, 5), (0x1b, 5):
            if let task = wifiOpenTask {
                wifiOpenTask = nil
                expired = .infinity
                if let ep = WifiCommands.parseEndpoint(frame, ssid: task.ssid, password: task.password) {
                    task.completion(.success(ep))
                } else {
                    task.completion(.failure(BeanError.device))
                }
            }

        case (0x1a, 6), (0x1b, 6):
            guard b.count >= 4 else { throw BeanError.packet }
            if let job {
                job.newFile(frame.number(0), now: now)
            } else {
                fail("录音豆上已开始其他录音，未接管", reason: .externalRecording)
            }

        case (0x1a, 7), (0x1b, 7):
            if let job, job.stage == .starting, let id = job.file, let key = keys.key {
                let decoder = try LiveAudio(head: frame, expected: id, session: key)
                if job.acceptHeader(id) { audio = decoder }
            } else if let task = exportTask, task.audio == nil {
                let offline = try OfflineAudio(head: frame, expected: task.clip.id, session: task.sessionKey)
                task.audio = offline
                expired = now + 12
                task.progress("正在导出音频（约 \(max(1, offline.expectedFrames)) 帧）…")
            }

        case (0x1a, 8), (0x1a, 0x12), (0x1b, 8), (0x1b, 0x12):
            if let job, let audio, job.stage == .starting || job.stage == .streaming {
                let samples = try audio.decode(frame)
                if !samples.isEmpty, job.frame(now) { pcm(samples) }
            } else if let task = exportTask, let offline = task.audio {
                try offline.append(frame)
                expired = now + 12
                if offline.receivedFrames - task.lastReportedFrames >= 100 {
                    task.lastReportedFrames = offline.receivedFrames
                    let total = max(1, offline.expectedFrames)
                    let pct = min(99, offline.receivedFrames * 100 / total)
                    let doneSec = offline.receivedFrames / 50
                    let totalSec = max(1, total / 50)
                    task.progress("导出 \(pct)%（\(doneSec)/\(totalSec)秒）…")
                }
            }

        case (0x1a, 0x0a), (0x1b, 0x0a):
            if let task = recoveryTask, task.stage == .closing, task.ackClose {
                task.closeGraceUntil = .infinity
                beginRecoveryPostInfo(task, now: now)
            } else if let job {
                if b.count >= 9 { job.closed(frame.number(5), now: now) }
            } else if let task = exportTask, let offline = task.audio,
                b.count >= 9, frame.number(5) == task.clip.id
            {
                let ogg = try offline.finalizeOgg()
                exportTask = nil
                expired = .infinity
                let exported = ExportedClip(
                    clip: task.clip,
                    oggData: ogg,
                    frameCount: offline.receivedFrames,
                    highlightOffsetsMs: offline.highlightOffsetsMs
                )
                task.completion(.success(exported))
            }

        case (0x1a, 0x10), (0x1b, 0x10):
            if let task = recoveryTask, task.stage == .deleting {
                task.stage = .verifying
                beginDirectoryCheck(now: now, statusMessage: "正在回读目录确认残留清理…")
            } else if let job {
                job.deleted(now)
            } else if let task = deleteTask, !task.verifying {
                if let nextClip = task.remaining.first {
                    task.remaining.removeFirst()
                    let doneCount = task.removedIds.count - task.remaining.count
                    expired = now + 10
                    note("正在删除设备录音（\(doneCount)/\(task.removedIds.count)）…")
                    write(BeanCommand.delete(nextClip.id).data)
                } else {
                    task.verifying = true
                    beginDirectoryCheck(now: now, statusMessage: "正在回读目录确认删除…")
                }
            }

        default: break
        }
    }

    private func fail(_ message: String, reason: RecorderLossReason = .protocolError) {
        guard !stopped else { return }
        let risk = job?.started != nil
        FieldCheck.report(risk ? "本次已向设备请求开始" : "本次未向设备请求开始")
        let pendingExport = exportTask
        let pendingDelete = deleteTask
        let pendingWifi = wifiOpenTask
        disconnect()
        pendingExport?.completion(.failure(BeanError.device))
        pendingDelete?.completion(.failure(BeanError.device))
        pendingWifi?.completion(.failure(BeanError.device))
        let finalMessage = risk ? message + "，请检查是否仍在录音，暂勿回连飞书" : message
        if let onLoss {
            onLoss(finalMessage, reason)
        } else {
            lost(finalMessage)
        }
    }

    func disconnect() {
        stopped = true
        ready = false
        expired = .infinity
        autoConnectAt = .infinity
        suppressDisconnectForWifi = false
        bindAttempt = nil
        pendingAuth = nil
        exportTask = nil
        deleteTask = nil
        wifiOpenTask = nil
        recoveryTask = nil
        sawRecordingOnConnect = false
        checkingDirectory = false
        hasCleanSnapshot = false
        releaseJob()
        if let manager, manager.state == .poweredOn {
            manager.stopScan()
            if let p = selected {
                p.delegate = nil
                manager.cancelPeripheralConnection(p)
            }
        }
        selected = nil
        out = nil
        candidates = [:]
        manager?.delegate = nil
        manager = nil
    }
}
