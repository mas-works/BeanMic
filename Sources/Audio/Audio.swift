import AppKit
import AudioToolbox
import CoreAudio

enum AudioInventory {
    static let uid = "RecordingBeanAudio2ch_UID"
    static let title = "Recording Bean Audio 2ch"
    static let driverBundlePath = "/Library/Audio/Plug-Ins/HAL/RecordingBeanAudio2ch.driver"
    static let appID = "now.typeless.desktop"
    static let doubaoImeID = "com.bytedance.inputmethod.doubaoime"
    private static let system = AudioObjectID(kAudioObjectSystemObject)

    private static func address(_ selector: UInt32, _ scope: UInt32 = kAudioObjectPropertyScopeGlobal)
        -> AudioObjectPropertyAddress
    {
        .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    static func ids(
        _ object: UInt32, _ selector: UInt32,
        _ scope: UInt32 = kAudioObjectPropertyScopeGlobal
    ) -> [UInt32] {
        var a = address(selector, scope)
        var count: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(object, &a, 0, nil, &count) == noErr,
            count > 0, count % 4 == 0, count < 1_000_000
        else { return [] }
        var list = [UInt32](repeating: 0, count: Int(count) / 4)
        let result = list.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(object, &a, 0, nil, &count, $0.baseAddress!)
        }
        return result == noErr ? Array(list.prefix(Int(count) / 4)) : []
    }
    static func string(_ object: UInt32, _ selector: UInt32) -> String {
        var a = address(selector)
        var s: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<CFString>.size)
        guard AudioObjectGetPropertyData(object, &a, 0, nil, &size, &s) == noErr else { return "" }
        return s?.takeRetainedValue() as String? ?? ""
    }
    static func label(_ selector: UInt32) -> String {
        guard let id = ids(system, selector).first else { return "未知" }
        return string(id, kAudioObjectPropertyName)
    }
    static var target: UInt32? {
        ids(system, kAudioHardwarePropertyDevices).first {
            string($0, kAudioDevicePropertyDeviceUID) == uid && string($0, kAudioObjectPropertyName) == title
        }
    }
    static var boxID: UInt32? {
        ids(system, kAudioHardwarePropertyBoxList).first {
            string($0, kAudioBoxPropertyBoxUID) == uid
        }
    }
    static var driverInstalled: Bool { target != nil || boxID != nil }
    static var driverBundleExistsOnDisk: Bool {
        FileManager.default.fileExists(atPath: driverBundlePath)
    }

    enum DriverStatus: Equatable {
        case missing
        case installedNotLoaded
        case hidden
        case conflict
        case ready
    }

    static func classifyDriverStatus(
        targetExists: Bool,
        targetSafe: Bool,
        boxExists: Bool,
        bundleOnDisk: Bool
    ) -> DriverStatus {
        if targetExists {
            return targetSafe ? .ready : .conflict
        }
        if boxExists {
            return .hidden
        }
        return bundleOnDisk ? .installedNotLoaded : .missing
    }

    static var driverStatus: DriverStatus {
        let currentTarget = target
        return classifyDriverStatus(
            targetExists: currentTarget != nil,
            targetSafe: currentTarget.map(safe) ?? false,
            boxExists: boxID != nil,
            bundleOnDisk: driverBundleExistsOnDisk
        )
    }

    static var isVirtualMicVisible: Bool {
        if target != nil { return true }
        guard let box = boxID else { return false }
        return ids(box, kAudioBoxPropertyAcquired).first == 1
    }

    // 仅开关专用虚拟声卡 RecordingBeanAudio Box 的热插拔可见性（kAudioBoxPropertyAcquired），
    // 绝不触碰系统默认输入/输出设备。
    @discardableResult
    static func setVirtualMicVisible(_ visible: Bool) -> Bool {
        guard let box = boxID, box != system, string(box, kAudioBoxPropertyBoxUID) == uid else {
            return visible ? (target != nil) : (target == nil)
        }
        let currentlyAcquired = ids(box, kAudioBoxPropertyAcquired).first == 1
        if currentlyAcquired == visible { return true }
        var a = address(kAudioBoxPropertyAcquired)
        var value: UInt32 = visible ? 1 : 0
        return AudioObjectSetPropertyData(box, &a, 0, nil, 4, &value) == noErr
    }

    static func ensureVirtualMicReady(timeout: TimeInterval = 4.0) -> UInt32? {
        if let id = target, ids(id, kAudioDevicePropertyDeviceIsAlive).first == 1 { return id }
        guard setVirtualMicVisible(true) else { return target }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let id = target, ids(id, kAudioDevicePropertyDeviceIsAlive).first == 1 { return id }
            // 不能用 Thread.sleep 死堵主线程，需让 RunLoop 派发 CoreAudio HAL 客户端的设备上线通知。
            RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.025))
        }
        return target
    }
    static func safe(_ id: UInt32) -> Bool {
        guard string(id, kAudioDevicePropertyDeviceUID) == uid,
            ids(id, kAudioDevicePropertyDeviceIsAlive).first == 1
        else { return false }
        for selector in [
            kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice,
            kAudioHardwarePropertyDefaultSystemOutputDevice,
        ] {
            guard let active = ids(system, selector).first, active != id else { return false }
        }
        return true
    }

    enum Audience: Equatable { case none, active, conflict }
    static func audience(_ id: UInt32, scope: TriggerScope = .anyApp) -> Audience {
        let myPID = ProcessInfo.processInfo.processIdentifier
        var found = false
        for p in ids(system, kAudioHardwarePropertyProcessObjectList) {
            guard ids(p, kAudioProcessPropertyIsRunningInput).first == 1,
                ids(p, kAudioProcessPropertyDevices, kAudioObjectPropertyScopeInput).contains(id)
            else { continue }
            let bundle = string(p, kAudioProcessPropertyBundleID)
            let pid = ids(p, kAudioProcessPropertyPID).first
            if let pid, pid_t(bitPattern: pid) == myPID { continue }
            let executable = pid.flatMap {
                NSRunningApplication(processIdentifier: pid_t(bitPattern: $0))?.executableURL?.path
            }
            guard isAllowedClient(bundle: bundle, path: executable, scope: scope) else { return .conflict }
            found = true
        }
        return found ? .active : .none
    }

    static func isTypeless(bundle: String, path: String?) -> Bool {
        bundle == appID || bundle == appID + ".helper" || bundle.hasPrefix(appID + ".helper.")
            || (bundle.isEmpty
                && path?.hasPrefix("/Applications/Typeless.app/Contents/Frameworks/Typeless Helper") == true)
    }

    static func isDoubaoIme(bundle: String, path: String?) -> Bool {
        bundle == doubaoImeID || bundle.hasPrefix(doubaoImeID + ".")
            || path?.contains("/Input Methods/DoubaoIme.app/") == true
    }

    static func isAllowedClient(bundle: String, path: String?, scope: TriggerScope) -> Bool {
        // 永远拦截系统设置与锁屏的音频预览，防止误触发录音。
        if bundle == "com.apple.systempreferences" || bundle == "com.apple.loginwindow"
            || bundle == "com.apple.SystemSettings"
        {
            return false
        }
        switch scope {
        case .typelessOnly:
            return isTypeless(bundle: bundle, path: path)
        case .typelessAndDoubao:
            return isTypeless(bundle: bundle, path: path) || isDoubaoIme(bundle: bundle, path: path)
        case .anyApp:
            return true
        }
    }
}

enum VirtualMicPolicy {
    static func shouldBeVisible(
        autoHide: Bool,
        hasBinding: Bool = true,
        manualReveal: Bool = false,
        armed: Bool,
        probing: Bool,
        exporting: Bool,
        closing: Bool,
        quitting: Bool
    ) -> Bool {
        if !autoHide { return true }
        if !hasBinding { return true }
        if quitting || closing || exporting { return false }
        return armed || probing || manualReveal
    }
}

// 缓冲只驻留内存。输出回调不等待生产者，断流或退出后不重放上次听写。
final class SampleQueue {
    private let lock = NSLock()
    private var ring = [Float](repeating: 0, count: 24_000)
    private var head = 0, count = 0
    private var ready = false, consumed = false
    private var threshold = 1920  // 默认 40 毫秒（2 帧），兼顾低延迟与抗抖动

    var hasRendered: Bool {
        lock.lock()
        defer { lock.unlock() }
        return consumed
    }

    func setStartupSamples(_ samples: Int) {
        lock.lock()
        defer { lock.unlock() }
        threshold = max(480, min(samples, 9600))
    }

    func push(_ pcm: [Int16]) {
        lock.lock()
        defer { lock.unlock() }
        for value in pcm {
            if count == ring.count {
                head = (head + 1) % ring.count
                count -= 1
            }
            ring[(head + count) % ring.count] = Float(value) / 32768
            count += 1
        }
        if count >= threshold { ready = true }
    }

    func clear() {
        lock.lock()
        defer { lock.unlock() }
        head = 0
        count = 0
        ready = false
        consumed = false
        ring.withUnsafeMutableBytes { ptr in _ = ptr.initializeMemory(as: UInt8.self, repeating: 0) }
    }

    func render(_ frames: Int, _ list: UnsafeMutablePointer<AudioBufferList>) {
        let buffers = UnsafeMutableAudioBufferListPointer(list)
        for buffer in buffers {
            if let raw = buffer.mData { memset(raw, 0, Int(buffer.mDataByteSize)) }
        }
        guard lock.try() else { return }
        defer { lock.unlock() }
        guard ready else { return }
        let available = min(frames, count)
        for frame in 0..<available {
            let value = ring[head]
            for buffer in buffers {
                let channels = Int(buffer.mNumberChannels)
                guard let raw = buffer.mData, (frame + 1) * channels * 4 <= Int(buffer.mDataByteSize) else {
                    continue
                }
                let ptr = raw.assumingMemoryBound(to: Float.self)
                for ch in 0..<channels { ptr[frame * channels + ch] = value }
            }
            head = (head + 1) % ring.count
            count -= 1
            consumed = true
        }
        if available < frames { ready = false }
    }
}

// 只对指定 UID 创建输出端，不设置任何系统默认设备、音量或全局采样率。
final class BeanOutput {
    let id: UInt32
    let queue = SampleQueue()
    private var unit: AudioUnit?
    var isRunning: Bool { unit != nil }
    init(id: UInt32) { self.id = id }
    func start() throws {
        guard unit == nil, AudioInventory.safe(id) else { throw BeanError.device }
        var desc = AudioComponentDescription(
            componentType: kAudioUnitType_Output, componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple, componentFlags: 0, componentFlagsMask: 0)
        guard let component = AudioComponentFindNext(nil, &desc),
            AudioComponentInstanceNew(component, &unit) == noErr, let u = unit
        else { throw BeanError.device }
        func check(_ code: OSStatus) throws { if code != noErr { throw BeanError.device } }
        var yes: UInt32 = 1
        var no: UInt32 = 0
        var destination = id
        try check(AudioUnitSetProperty(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &no, 4))
        try check(
            AudioUnitSetProperty(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &yes, 4))
        try check(
            AudioUnitSetProperty(
                u, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &destination, 4))
        var actual: UInt32 = 0
        var size: UInt32 = 4
        try check(
            AudioUnitGetProperty(
                u, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &actual, &size))
        guard actual == id, AudioInventory.safe(id) else { throw BeanError.device }
        var fmt = AudioStreamBasicDescription(
            mSampleRate: 48000, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, mBytesPerPacket: 8,
            mFramesPerPacket: 1,
            mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0)
        try check(
            AudioUnitSetProperty(
                u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &fmt,
                UInt32(MemoryLayout.size(ofValue: fmt))))
        var callback = AURenderCallbackStruct(
            inputProc: { ref, _, _, _, frames, data in
                if let data {
                    Unmanaged<SampleQueue>.fromOpaque(ref).takeUnretainedValue().render(Int(frames), data)
                }
                return noErr
            }, inputProcRefCon: Unmanaged.passUnretained(queue).toOpaque())
        try check(
            AudioUnitSetProperty(
                u, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback,
                UInt32(MemoryLayout.size(ofValue: callback))))
        try check(AudioUnitInitialize(u))
        try check(AudioOutputUnitStart(u))
    }
    func close() {
        if let u = unit {
            AudioOutputUnitStop(u)
            AudioUnitUninitialize(u)
            AudioComponentInstanceDispose(u)
            unit = nil
        }
        queue.clear()
    }
    deinit { close() }
}
