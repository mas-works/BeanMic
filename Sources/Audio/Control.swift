import Foundation
import os

typealias Instant = TimeInterval
func uptime() -> Instant { ProcessInfo.processInfo.systemUptime }

// Typeless 独占键盘。只接受“已空闲 → 在合格前台窗口中单独打开专用声卡”这一变化。
// 启用前已存在的输入、设置预览、失焦后延续的输入均不能发起录音。
struct TriggerGate {
    enum State: Equatable { case idle, active, finishing }
    enum Action: Equatable { case none, start, stop }
    private(set) var state = State.idle
    private var sawIdle = false
    private var lostSince: Instant?
    private var opened: Instant?

    mutating func finish() { state = .finishing }

    mutating func poll(typelessReading: Bool, allowed: Bool, now: Instant) -> Action {
        switch state {
        case .idle:
            guard typelessReading else {
                sawIdle = true
                opened = nil
                return .none
            }
            guard allowed && sawIdle else {
                sawIdle = false
                opened = nil
                return .none
            }
            if let opened {
                guard now - opened >= 0.025 else { return .none }
                state = .active
                return .start
            }
            opened = now
        case .active:
            if !allowed {
                state = .finishing
                return .stop
            }
            if typelessReading {
                lostSince = nil
            } else if let start = lostSince {
                if now - start >= 0.24 {
                    state = .finishing
                    return .stop
                }
            } else {
                lostSince = now
            }
        case .finishing: break
        }
        return .none
    }
}

struct Clip: Equatable {
    let id, end, ms: UInt32
}
typealias Library = [UInt32: Clip]

// 意外断连时记录的本机孤儿录音上下文：重连后仅在精确匹配 fileId 时才自动停录与按策略清理。
struct OrphanedRecording: Equatable {
    let deviceId: UUID?
    let fileId: UInt32
    let allowCleanup: Bool
    let wasKeepLive: Bool
    let disconnectedAt: Instant
}

enum OrphanRecoveryResult: Equatable {
    case cleaned(UInt32)
    case stoppedKept(UInt32)
    case alreadyEnded(UInt32, deleted: Bool)
}

// 意外断连 / 锁屏唤醒后的自动重连退避策略。
// 重连或唤醒后仅恢复「按需待命」（不自动发 18/82 [1] 盲目开录），避免携电脑离座开盖蹭到边缘蓝牙信号时隔空点亮桌上录音豆。
struct ReconnectPolicy {
    static let maxWindow: TimeInterval = 2 * 3600
    static let orphanMaxAge: TimeInterval = 12 * 3600
    static let scanTimeout: TimeInterval = 6.0

    static func retryDelay(elapsed: TimeInterval) -> TimeInterval? {
        guard elapsed >= 0, elapsed < maxWindow else { return nil }
        if elapsed < 300 { return 10.0 }
        if elapsed < 1800 { return 25.0 }
        return 60.0
    }
}

enum BeanCommand: Equatable {
    case info
    case list(UInt16)
    case start
    case stream(UInt32)
    case download(UInt32)
    case pause, close
    case delete(UInt32)
}

enum Finish: Equatable {
    case cancelled, kept, cleaned
    case problem(String)
}

// 单次会话。蓝牙、时钟、菜单都从外部传入，模拟测试走同一套状态转换。
final class Dictation {
    private static let log = Logger(subsystem: "io.github.mas-works.beanmic", category: "dictation")
    enum Stage: Equatable {
        case idle, preList, preInfo, starting, streaming, pausing, closing
        case postList, postInfo, removing, verifying, complete
    }
    private(set) var stage = Stage.idle
    private(set) var file: UInt32?
    private(set) var started: Instant?
    private(set) var receivedAudio = false
    private(set) var result: Finish?
    private var before = Library(), after = Library(), listing = Library()
    private var page: UInt16 = 0
    private var deadline: Instant = 0, stopTime: Instant = 0
    private var ackStart = false, ackClose = false, done = false
    private var stopRequested = false, requestedStream = false, headerOK = false
    private var trouble: String?
    private let allowCleanup: Bool
    private let fastBefore: Library?
    var send: (BeanCommand) -> Void = { _ in }
    var onFinish: (Finish) -> Void = { _ in }
    var mayStart: () -> Bool = { false }

    init(cleanup: Bool, knownBefore: Library? = nil) {
        allowCleanup = cleanup
        fastBefore = knownBefore
    }

    private func move(_ next: Stage, _ now: Instant, timeout: Double = 3) {
        stage = next
        deadline = now + timeout
    }

    private func finish(_ value: Finish) {
        guard result == nil else { return }
        stage = .complete
        result = value
        onFinish(value)
    }

    private func readList(_ next: Stage, _ now: Instant) {
        listing = [:]
        page = 0
        move(next, now, timeout: 5)
        send(.list(0))
    }

    func begin(_ now: Instant) {
        guard stage == .idle, mayStart() else {
            finish(.cancelled)
            return
        }
        if let fastBefore, fastBefore.values.allSatisfy({ $0.end != 0 }) {
            before = fastBefore
            started = now
            move(.starting, now, timeout: 4)
            send(.start)
            return
        }
        readList(.preList, now)
    }

    func files(_ rows: [Clip], now: Instant) {
        guard [.preList, .postList, .verifying].contains(stage) else { return }
        for row in rows {
            guard row.id != 0, row.end == 0 || row.end >= row.id, listing[row.id] == nil else {
                finish(.problem("录音目录重复或异常，已中止"))
                return
            }
            listing[row.id] = row
        }
        if rows.count == 10 {
            guard page < 49 else {
                finish(.problem("目录过长，未能完整核对"))
                return
            }
            page += 1
            send(.list(page))
            return
        }
        switch stage {
        case .preList:
            guard listing.values.allSatisfy({ $0.end != 0 }) else {
                finish(.problem("设备有未结束的录音，未启动听写"))
                return
            }
            before = listing
            move(.preInfo, now)
            send(.info)
        case .postList:
            after = listing
            move(.postInfo, now)
            send(.info)
        case .verifying:
            guard listing == before else {
                finish(.problem("删除后目录与开始前不符，请先核对设备"))
                return
            }
            finish(.cleaned)
        default: break
        }
    }

    func info(isRecording: Bool, now: Instant) {
        switch stage {
        case .preInfo:
            guard !isRecording else {
                finish(.problem("设备正在录音，未接管"))
                return
            }
            guard mayStart() else {
                finish(.cancelled)
                return
            }
            started = now
            move(.starting, now, timeout: 4)
            send(.start)
        case .postInfo:
            guard !isRecording else {
                finish(.problem("设备仍在录音，请检查录音豆"))
                return
            }
            if let trouble {
                finish(.problem(trouble))
                return
            }
            guard allowCleanup else {
                finish(.kept)
                return
            }
            // 只允许清理本次新建且已收尾的唯一文件。其余目录内容必须完全一致。
            // 若在发送 1A/07 前即提前取消，且设备并未落盘新文件（目录完全不变），直接视为已清理。
            if !requestedStream, stopRequested, let id = file, before[id] == nil, after == before {
                finish(.cleaned)
                return
            }
            let elapsed = max(0, stopTime - (started ?? stopTime))
            // 05.00 固件在 15~90 分钟长热待命期间，设备上报的 clip.ms 与 Mac systemUptime / (end-id) 可能存在数个百分点漂移；
            // 归属安全性仍由「亲手起停 + 唯一新 fileId + 其余目录分毫不差 + 非录音态」多重硬条件保证。
            let tolerance = max(5.0, elapsed * 0.12 + 5.0)
            let streamVerified = requestedStream ? (headerOK && receivedAudio) : stopRequested
            guard ackStart, ackClose, done, streamVerified,
                let id = file, let start = started, let clip = after[id],
                before[id] == nil, clip.end >= id,
                (!requestedStream || clip.ms > 0),
                abs(Double(clip.ms) / 1000 - (stopTime - start)) <= tolerance,
                abs(Double(clip.end - id) - Double(clip.ms) / 1000) <= tolerance,
                after.filter({ $0.key != id }) == before
            else {
                let clipDesc: String
                if let id = file, let clip = after[id] {
                    clipDesc = "id=\(id) end=\(clip.end) endMinusId=\(clip.end >= id ? Int64(clip.end - id) : -1) ms=\(clip.ms)"
                } else {
                    clipDesc = "id=\(file ?? 0) missingInAfter"
                }
                let othersEqual = file.map { id in after.filter({ $0.key != id }) == before } ?? false
                Self.log.notice(
                    "cleanup verify failed: ackStart=\(self.ackStart, privacy: .public) ackClose=\(self.ackClose, privacy: .public) done=\(self.done, privacy: .public) streamOK=\(streamVerified, privacy: .public) elapsed=\(elapsed, privacy: .public) tol=\(tolerance, privacy: .public) \(clipDesc, privacy: .public) beforeCnt=\(self.before.count, privacy: .public) afterCnt=\(self.after.count, privacy: .public) othersEqual=\(othersEqual, privacy: .public)"
                )
                finish(.problem("无法证明文件仅属于本次听写，已保留"))
                return
            }
            move(.removing, now, timeout: 10)
            send(.delete(id))
        default: break
        }
    }

    func newFile(_ id: UInt32, now: Instant) {
        guard started != nil else {
            finish(.problem("发现外部录音，不接管"))
            return
        }
        if file == id { return }
        guard stage == .starting, file == nil, id > 0, before[id] == nil else {
            finish(.problem("录音文件发生变化，已放弃控制，请检查设备"))
            return
        }
        file = id
        requestIfReady(now)
    }

    private func requestIfReady(_ now: Instant) {
        guard stage == .starting, ackStart, let id = file else { return }
        if stopRequested {
            pause(now)
        } else if !requestedStream {
            requestedStream = true
            send(.stream(id))
        }
    }

    func control(_ value: UInt8, now: Instant) {
        switch (stage, value) {
        case (.starting, 1):
            ackStart = true
            requestIfReady(now)
        case (.pausing, 2):
            guard file != nil else {
                finish(.problem("已暂停，但未确认新文件，不执行关闭或删除"))
                return
            }
            move(.closing, now, timeout: 4)
            send(.close)
        case (.closing, 0):
            ackClose = true
            checkEnd(now)
        case (_, 0), (_, 2):
            if [.starting, .streaming, .pausing, .preList, .preInfo].contains(stage) {
                finish(.problem("录音豆已被外部停止或暂停，已保留文件"))
            }
        default: break
        }
    }

    func acceptHeader(_ id: UInt32) -> Bool {
        guard stage == .starting, requestedStream, !stopRequested, file == id else { return false }
        headerOK = true
        return true
    }

    func frame(_ now: Instant) -> Bool {
        guard headerOK, !stopRequested, stage == .starting || stage == .streaming else { return false }
        receivedAudio = true
        move(.streaming, now, timeout: 2)
        return true
    }

    private func pause(_ now: Instant) {
        stopTime = now
        move(.pausing, now)
        send(.pause)
    }

    func stop(_ now: Instant, reason: String? = nil) {
        if let reason, trouble == nil { trouble = reason }
        stopRequested = true
        switch stage {
        case .idle, .preList, .preInfo: finish(.cancelled)
        case .starting:
            if file == nil { deadline = min(deadline, now + 1.3) }
            requestIfReady(now)
        case .streaming: pause(now)
        default: break
        }
    }

    func closed(_ id: UInt32, now: Instant) {
        guard stage == .closing else { return }
        // 05.00 固件仅在收到 1A/07 时写入 g_transfer_file_id (0x20038988)；
        // 若用户在发送 1A/07 前就已提前取消，设备会在 1A/0A 里携带 0，后续仍会通过前后目录差集严格核对归属。
        guard id == file || (!requestedStream && id == 0) else {
            finish(.problem("结束通知与本次录音不匹配，已保留"))
            return
        }
        done = true
        checkEnd(now)
    }

    private func checkEnd(_ now: Instant) {
        if ackClose && done { readList(.postList, now) }
    }

    func deleted(_ now: Instant) {
        if stage == .removing { readList(.verifying, now) }
    }

    func tick(_ now: Instant) {
        guard result == nil, stage != .idle else { return }
        guard now >= deadline else { return }
        if stage == .streaming || (stage == .starting && file != nil && ackStart) {
            stop(now, reason: "未收到连续声音，文件已保留")
        } else if stage == .starting && ackStart {
            // 开始命令已获确认，但新文件通知丢失。只暂停，绝不关闭或删除未知文件。
            stopRequested = true
            pause(now)
        } else if stage == .starting {
            // 没有确认控制权，不对未知录音下发指令。
            finish(.problem("未确认新文件，录音豆可能仍在录音，请立即检查"))
        } else {
            finish(.problem("设备未确认操作，请检查录音状态和残留文件"))
        }
    }
}
