import AudioToolbox
import CryptoKit
import Foundation

private var checks = 0
func expect(_ pass: Bool, _ note: String, line: Int = #line) {
    guard pass else {
        print("失败  \(line)  \(note)")
        exit(1)
    }
    checks += 1
}

func checkTrigger() {
    var g = TriggerGate()
    func check(_ t: Double, _ read: Bool, _ focus: Bool, _ expected: TriggerGate.Action, _ name: String) {
        expect(g.poll(typelessReading: read, allowed: focus, now: t) == expected, name)
    }
    check(0, true, true, .none, "启用前已开麦")
    check(1, true, true, .none, "持续开麦不启动")
    check(2, false, true, .none, "空闲")
    check(3, true, false, .none, "设置预览")
    check(4, true, true, .none, "预览跨窗口不启动")
    check(5, false, true, .none, "回到空闲")
    check(6, true, true, .none, "去除抖动")
    check(6.02, false, true, .none, "短时脉冲不触发")
    check(7, true, true, .none, "输入开启")
    check(7.1, true, true, .start, "输入稳定后触发")
    check(7.2, true, true, .none, "不会重复")
    check(8, false, true, .none, "短暂停顿")
    check(8.1, true, true, .none, "短时恢复")
    check(9, false, true, .none, "等待收尾")
    check(9.3, false, true, .stop, "结束")
    check(10, true, true, .none, "收尾不重入")
    g = TriggerGate()
    _ = g.poll(typelessReading: false, allowed: true, now: 11)
    _ = g.poll(typelessReading: true, allowed: true, now: 12)
    check(12.1, true, true, .start, "第二次收音")
    check(12.2, true, false, .stop, "测试框失焦即停止")
    expect(AudioInventory.isTypeless(bundle: "now.typeless.desktop.helper", path: nil), "Typeless 音频进程")
    expect(!AudioInventory.isTypeless(bundle: "com.example.meeting", path: nil), "其他应用拒绝")
    expect(
        AudioInventory.isDoubaoIme(bundle: "com.bytedance.inputmethod.doubaoime", path: nil),
        "识别豆包输入法")
    expect(
        AudioInventory.isAllowedClient(bundle: "com.bytedance.inputmethod.doubaoime", path: nil, scope: .typelessAndDoubao),
        "Typeless+豆包范围放行豆包输入法")
    expect(
        !AudioInventory.isAllowedClient(bundle: "com.bytedance.inputmethod.doubaoime", path: nil, scope: .typelessOnly),
        "仅Typeless范围拒绝豆包输入法")
    expect(
        AudioInventory.isAllowedClient(bundle: "com.tencent.xinWeChat", path: nil, scope: .anyApp),
        "通用范围放行其他自选声卡应用")
    expect(
        !AudioInventory.isAllowedClient(bundle: "com.apple.systempreferences", path: nil, scope: .anyApp),
        "通用范围仍屏蔽系统设置预览")
    print("通过    前台测试框、专用输入启停、通用语音输入法范围、预览隔离、失焦与收尾")
}

let earlier = Clip(id: 100, end: 110, ms: 10000)
let current = Clip(id: 200, end: 205, ms: 5000)
func session(_ cleanup: Bool = true) -> Dictation {
    let d = Dictation(cleanup: cleanup)
    d.mayStart = { true }
    d.begin(10)
    return d
}
func start(_ d: Dictation) {
    d.files([earlier], now: 10.1)
    d.info(isRecording: false, now: 10.2)
}
func end(_ d: Dictation, id: UInt32 = 200) {
    d.newFile(200, now: 10.8)
    d.control(1, now: 10.9)
    _ = d.acceptHeader(200)
    _ = d.frame(11)
    d.stop(15.2)
    d.control(2, now: 15.3)
    d.closed(id, now: 15.4)
    d.control(0, now: 15.5)
}
func authorize(_ d: Dictation, _ items: [Clip], busy: Bool = false) {
    d.files(items, now: 15.6)
    d.info(isRecording: busy, now: 15.7)
}

func checkSession() {
    var d = session()
    d.files([earlier], now: 10.01)
    d.info(isRecording: true, now: 10.1)
    expect(d.started == nil && d.result != nil, "不接管会议")
    d = session()
    d.files([Clip(id: 1, end: 0, ms: 12)], now: 10.1)
    expect(d.started == nil && d.result != nil, "未关闭文件")
    d = session()
    d.mayStart = { false }
    start(d)
    expect(d.result == .cancelled, "再次检查通道")
    d = session()
    start(d)
    d.stop(10.3)
    d.control(1, now: 10.35)
    d.newFile(200, now: 10.45)
    expect(d.stage == .pausing && !d.receivedAudio, "启动途中取消后仍应等确认暂停")
    d = session()
    start(d)
    d.newFile(earlier.id, now: 10.5)
    expect(d.result != nil && d.file == nil, "拒绝复用旧文件")
    d = session(false)
    start(d)
    end(d)
    authorize(d, [earlier, current])
    expect(d.result == .kept, "未授权时不删")
    d = session()
    start(d)
    end(d, id: 999)
    expect(d.stage == .complete && d.result != .cleaned, "结束通知编号不一致")
    for rows in [
        [earlier], [current], [earlier, current, Clip(id: 231, end: 232, ms: 1000)],
        [earlier, Clip(id: 200, end: 0, ms: 5000)], [earlier, Clip(id: 200, end: 340, ms: 140000)],
    ] {
        d = session()
        start(d)
        end(d)
        authorize(d, rows)
        expect(d.result != nil && d.result != .cleaned, "保留无法确认归属的录音")
    }
    d = session()
    start(d)
    end(d)
    authorize(d, [earlier, current], busy: true)
    expect(d.stage == .complete && d.result != .cleaned, "清理前设备再次开始录音")
    d = session()
    start(d)
    end(d)
    authorize(d, [earlier, current])
    expect(d.stage == .removing, "允许精确清理")
    d.deleted(15.8)
    expect(d.result == nil, "不能仅凭删除回包判定成功")
    d.files([earlier, current], now: 16)
    expect(d.result != .cleaned && d.result != nil, "回读仍有文件")
    d = session()
    start(d)
    end(d)
    authorize(d, [earlier, current])
    d.deleted(15.8)
    d.files([], now: 16)
    expect(d.result != .cleaned && d.result != nil, "其他会议文件丢失")
    d = session()
    start(d)
    end(d)
    authorize(d, [earlier, current])
    d.deleted(15.8)
    d.files([earlier], now: 16)
    expect(d.result == .cleaned, "确认只少了本次文件")
    d = session()
    start(d)
    d.control(1, now: 10.3)
    d.newFile(200, now: 10.8)
    d.tick(15)
    expect(d.stage == .pausing, "实时流超时，停止本次录音")
    d.tick(25)
    expect(d.result != nil && d.result != .cleaned, "暂停无响应时不删")
    d = session()
    d.files((1...10).map { Clip(id: UInt32($0), end: 20, ms: 1) }, now: 10.1)
    expect(d.stage == .preList, "跨页面目录")
    d.files([], now: 10.2)
    expect(d.stage == .preInfo, "完整读取目录")
    print("通过    外部录音保护、早停、超时、文件归属及删除回读")
}

func checkInterruption() {
    var commands: [BeanCommand] = []
    var d = session()
    d.send = { commands.append($0) }
    start(d)
    d.control(1, now: 10.25)
    d.stop(10.3)
    d.tick(12)
    expect(commands.last == .pause, "已确认开始，缺少文件通知时仍要暂停")
    d.control(2, now: 12.1)
    expect(d.result != nil && !commands.contains(.close), "缺失文件编号时不收尾或删除文件")
    d = session()
    start(d)
    d.stop(10.3)
    d.tick(15)
    expect(d.result != nil && d.result != .cleaned, "无开始回执时不误报完成")
    d = session()
    start(d)
    d.control(1, now: 10.4)
    d.newFile(200, now: 10.5)
    expect(!d.acceptHeader(555) && !d.frame(10.7), "错误文件头不得出声")
    expect(d.acceptHeader(200) && d.frame(10.8), "正确流才是就绪状态")
    d.stop(11)
    expect(!d.frame(11.1), "结束后拒绝迟到音频")
    d.control(2, now: 11.2)
    d.control(0, now: 11.3)
    d.tick(17)
    expect(d.result != nil && d.result != .cleaned, "缺少关档通知时不清理")
    d = session()
    start(d)
    d.control(1, now: 10.3)
    d.newFile(200, now: 10.5)
    d.control(0, now: 11)
    expect(d.result != nil && d.result != .cleaned, "物理按键提前结束不清理")
    d = session()
    start(d)
    d.control(1, now: 10.4)
    d.newFile(200, now: 10.5)
    _ = d.acceptHeader(200)
    _ = d.frame(11)
    d.stop(15.2, reason: "强制停止")
    d.control(2, now: 15.3)
    d.control(0, now: 15.4)
    d.closed(200, now: 15.5)
    authorize(d, [earlier, current])
    expect(d.result == .problem("强制停止"), "异常中止时禁止删除")
    d = session()
    d.stop(10.1)
    d.files([earlier], now: 10.2)
    expect(d.result == .cancelled && d.started == nil, "退出时忽略迟到的目录响应")
    var gate = TriggerGate()
    _ = gate.poll(typelessReading: false, allowed: true, now: 1)
    _ = gate.poll(typelessReading: true, allowed: true, now: 1.1)
    gate.finish()
    expect(
        gate.poll(typelessReading: true, allowed: true, now: 2) == .none && gate.state == .finishing,
        "清理过程中不接收新启动")
    let q = SampleQueue()
    q.push([Int16](repeating: 1, count: 24000))
    q.push([Int16](repeating: 3, count: 24000))
    expect(render(q, frames: 480).allSatisfy({ $0 == 3.0 / 32768 }), "积压时只输出新样本")
    q.clear()
    expect(render(q, frames: 1024).allSatisfy({ $0 == 0 }), "退出时清空未送达的数据")
    print("通过    首帧前取消、回执丢失、异常收尾、迟到帧与缓冲隔离")
}

func response(_ type: UInt8, _ code: UInt8, _ body: [UInt8]) -> Data {
    var b = Array(Packet.out(type, code, body).dropLast())
    b[0] = 9
    b[1] = 255
    b[4] = 1
    b.append(b.reduce(0, &+))
    return Data(b)
}
func little(_ n: UInt32) -> [UInt8] {
    withUnsafeBytes(of: n.littleEndian) { Array($0) }
}
func libraryPacket(_ rows: [Clip]) -> Data {
    var b = [UInt8(rows.count), 0]
    for r in rows { b += little(r.id) + little(r.end) + little(r.ms) }
    b += [UInt8](repeating: 0, count: 8)
    return response(0x1b, 0x0e, b)
}

func checkPackets() {
    let info = BeanCommand.info.data
    expect(Array(info) == [8, 238, 0, 0, 0, 1, 1, 10, 0, 2], "只读查询编码")
    var parser = Assembler()
    let f = libraryPacket([earlier])
    expect(parser.feed(Data([12, 22, 10]) + f.prefix(8)).isEmpty, "半包")
    let merged = parser.feed(Data(f.dropFirst(8)) + f)
    expect(merged.count == 2 && (try? merged[1].clips()) == [earlier], "粘包及列表解析")
    var bad = f
    bad[9] ^= 4
    expect(parser.feed(bad).isEmpty, "丢弃校验错误帧")
    let invalid = Packet(Array(response(0x1b, 0x0e, [1, 0])))
    expect((try? invalid.clips()) == nil, "目录不能截短")
}

func render(_ q: SampleQueue, frames: Int) -> [Float] {
    var data = [Float](repeating: 9, count: frames * 2)
    data.withUnsafeMutableBytes { mem in
        var list = AudioBufferList(
            mNumberBuffers: 1,
            mBuffers: AudioBuffer(mNumberChannels: 2, mDataByteSize: UInt32(mem.count), mData: mem.baseAddress))
        q.render(frames, &list)
    }
    return data
}

@_silgen_name("opus_encoder_create") func makeEncoder(
    _ rate: Int32, _ channels: Int32, _ application: Int32, _ error: UnsafeMutablePointer<Int32>
) -> OpaquePointer?
@_silgen_name("opus_encoder_destroy") func destroyEncoder(_ encoder: OpaquePointer)
@_silgen_name("opus_encode") func encode(
    _ encoder: OpaquePointer, _ pcm: UnsafePointer<Int16>?, _ count: Int32,
    _ data: UnsafeMutablePointer<UInt8>?, _ max: Int32
) -> Int32

// 离线回放合成的单个脉冲，使用真实会话协商、加解密、编解码和音频回调，无设备和麦克风。
func tempStore(_ tag: String) -> BindingStore {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("BeanMicTests-\(ProcessInfo.processInfo.processIdentifier)-\(tag)", isDirectory: true)
    try? FileManager.default.removeItem(at: dir)
    return BindingStore(url: dir.appendingPathComponent("binding.json"))
}

func integration(denied: Bool = false) throws {
    let bean = Recorder(store: tempStore(denied ? "denied" : "legacy"))
    let q = SampleQueue()
    var writes: [Data] = []
    bean.mockSend = { writes.append($0) }
    bean.pcm = { q.push($0) }
    var info = [UInt8](repeating: 0, count: 65)
    info.replaceSubrange(3..<8, with: "04.92".utf8)
    try bean.mockNotification(response(1, 1, info))
    let peer = P256.KeyAgreement.PrivateKey()
    let pk = try P256.KeyAgreement.PublicKey(x963Representation: Data(writes[0].dropFirst(9).dropLast()))
    let secret = try peer.sharedSecretFromKeyAgreement(with: pk)
    let remote = Array(peer.publicKey.x963Representation) + secret.withUnsafeBytes { Array($0) }
    try bean.mockNotification(response(0x2e, 1, remote))
    expect(!bean.ready && writes.count == 2 && writes.last == BeanCommand.list(0).data, "启动时先检查目录")
    if denied {
        var noteMsg = ""
        bean.note = { noteMsg = $0 }
        try bean.mockNotification(response(0x1b, 0x0e, [0xff]))
        expect(!bean.ready && bean.needsBind && noteMsg.contains("FF") && writes.count == 2, "拒绝时保持只读等待绑定")
        let attempt = Dictation(cleanup: true)
        bean.begin(attempt)
        expect(attempt.result == .cancelled && writes.count == 2, "未鉴权时不允许开始或删除")
        return
    }
    try bean.mockNotification(libraryPacket([]))
    expect(bean.ready && writes.count == 2, "正常空目录可以待命，不自动开录")
    let sk = secret.hkdfDerivedSymmetricKey(
        using: SHA256.self, salt: Data([1, 2, 3]), sharedInfo: Data([1, 2, 3]), outputByteCount: 32)
    let job = Dictation(cleanup: true)
    job.mayStart = { true }
    bean.begin(job)
    try bean.mockNotification(libraryPacket([earlier]))
    try bean.mockNotification(response(1, 1, info))
    expect(writes.last == BeanCommand.start.data, "状态检查后开始")
    let id = UInt32(Date().timeIntervalSince1970)
    try bean.mockNotification(response(0x18, 0x82, [1, 155]) + response(0x1a, 6, little(id)))
    expect(writes.last == BeanCommand.stream(id).data, "只拉当前实时流")
    let fileKey = Data(repeating: 18, count: 32)
    let iv = Data(repeating: 31, count: 16)
    let nonce = Data(repeating: 7, count: 16)
    let wrapped = try ctr(Data("soundcored3200".utf8) + fileKey, key: sk.withUnsafeBytes { Data($0) }, iv: iv)
    var head = little(id) + little(UInt32.max)
    head += nonce
    head += wrapped
    head += iv
    head.append(0)
    try bean.mockNotification(response(0x1a, 7, head))
    var err: Int32 = 0
    guard let enc = makeEncoder(48000, 1, 2048, &err) else { throw BeanError.decoder }
    defer { destroyEncoder(enc) }
    for i in 0..<6 {
        var pcm = [Int16](repeating: 0, count: 960)
        if i == 0 { pcm[100] = 20000 }
        var buf = [UInt8](repeating: 0, count: 160)
        let n = pcm.withUnsafeBufferPointer { a in
            buf.withUnsafeMutableBufferPointer { b in
                encode(enc, a.baseAddress, 960, b.baseAddress, 160)
            }
        }
        expect(n > 0, "脉冲编码")
        let seq = UInt32(i)
        let counter = Data(nonce.prefix(12)) + Data(little(seq * 10).reversed())
        let encrypted = try ctr(Data(buf), key: fileKey, iv: counter)
        let f = response(0x1a, 8, little(seq) + [0] + Array(encrypted) + [0])
        try bean.mockNotification(Data(f.prefix(17)))
        try bean.mockNotification(Data(f.dropFirst(17)))
        if i == 0 { expect(render(q, frames: 100).allSatisfy({ $0 == 0 }), "启动缓冲") }
    }
    let stereo = render(q, frames: 5760)
    expect(stereo.contains(where: { $0 != 0 }) && q.hasRendered, "真实 Opus 解密后输出非零样本")
    expect(stride(from: 0, to: stereo.count, by: 2).allSatisfy({ stereo[$0] == stereo[$0 + 1] }), "双声道一致")
    q.clear()
    expect(render(q, frames: 1024).allSatisfy({ $0 == 0 }) && !q.hasRendered, "无残留声音")
    job.stop(uptime() + 1)
    expect(writes.last == BeanCommand.pause.data, "暂停")
    try bean.mockNotification(response(0x18, 0x82, [2, 155]))
    expect(writes.last == BeanCommand.close.data, "正式收尾")
    try bean.mockNotification(response(0x18, 0x82, [0, 155]))
    try bean.mockNotification(response(0x1a, 0x0a, [0, 0, 0, 0, 0] + little(id)))
    try bean.mockNotification(libraryPacket([earlier, Clip(id: id, end: id + 1, ms: 1000)]))
    try bean.mockNotification(response(1, 1, info))
    expect(writes.last == BeanCommand.delete(id).data, "准确指定本次临时文件")
    try bean.mockNotification(response(0x1a, 0x10, [1]))
    try bean.mockNotification(libraryPacket([earlier]))
    expect(job.result == .cleaned, "模拟端到端完成")
    print("通过    模拟 D3200 报文、真实编解码与内存音频输出、模拟停录及回读")
}

func verifyOggCRC(_ ogg: Data) -> Int {
    var offset = 0
    var pages = 0
    while offset < ogg.count {
        expect(offset + 27 <= ogg.count, "Ogg 页头完整")
        expect(ogg[offset..<(offset + 4)] == Data("OggS".utf8), "OggS 魔数")
        let segCount = Int(ogg[offset + 26])
        expect(offset + 27 + segCount <= ogg.count, "Ogg 分段表完整")
        var payloadLen = 0
        for i in 0..<segCount { payloadLen += Int(ogg[offset + 27 + i]) }
        let pageLen = 27 + segCount + payloadLen
        expect(offset + pageLen <= ogg.count, "Ogg 页体完整")
        var copy = Data(ogg[offset..<(offset + pageLen)])
        let storedCRC =
            UInt32(copy[22]) | (UInt32(copy[23]) << 8) | (UInt32(copy[24]) << 16) | (UInt32(copy[25]) << 24)
        copy.replaceSubrange(22..<26, with: [0, 0, 0, 0])
        expect(OggOpusMuxer.crc32(copy) == storedCRC, "Ogg 页 CRC32 校验一致")
        pages += 1
        offset += pageLen
    }
    return pages
}

func checkFirmware0500AndExport() throws {
    let store = tempStore("fw0500")
    defer { try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent()) }

    // 1. 首次连接 05.00（无本地密钥）：1B/0E 返回 FF -> 进入 needsBind -> 0B/87 -> 按键确认 0B/88 -> 保存密钥 -> 1B/0E 就绪
    let bean1 = Recorder(store: store)
    var w1: [Data] = []
    bean1.mockSend = { w1.append($0) }
    var info5 = [UInt8](repeating: 0, count: 65)
    info5.replaceSubrange(3..<8, with: "05.00".utf8)
    try bean1.mockNotification(response(1, 1, info5))
    let devSess1 = P256.KeyAgreement.PrivateKey()
    let hostPub1 = try P256.KeyAgreement.PublicKey(x963Representation: Data(w1[0].dropFirst(9).dropLast()))
    let sessSecret1 = try devSess1.sharedSecretFromKeyAgreement(with: hostPub1)
    try bean1.mockNotification(
        response(0x2e, 1, Array(devSess1.publicKey.x963Representation) + sessSecret1.withUnsafeBytes { Array($0) }))
    try bean1.mockNotification(response(0x1b, 0x0e, [0xff]))
    expect(bean1.needsBind && !bean1.ready, "05.00 首次无密钥目录返回 FF 时进入待绑定状态")

    bean1.startBind()
    expect(bean1.waitingButton && w1.count == 3, "发起 0B/87 绑定请求")
    let bindFrame = Array(w1[2])
    expect(bindFrame[5] == 0x0b && bindFrame[6] == 0x87 && bindFrame.count == 122, "0B/87 帧长 122 字节（112B 载荷）")
    let bindBody = Array(bindFrame.dropFirst(9).dropLast())
    expect(bindBody[0] == 1 && bindBody[1] == 40 && bindBody[46] == 0x41, "0B/87 载荷字段偏移与 05.00 固件一致")
    let bindUid = String(decoding: bindBody[2..<42], as: UTF8.self)
    let bindTs =
        UInt32(bindBody[42]) | (UInt32(bindBody[43]) << 8) | (UInt32(bindBody[44]) << 16)
        | (UInt32(bindBody[45]) << 24)
    let bindHostPub = try P256.KeyAgreement.PublicKey(x963Representation: Data(bindBody[47..<112]))

    // 设备先 ACK 0B/87（空载荷），随后用户按实体键 -> 设备发 0B/88（100 字节）
    try bean1.mockNotification(response(0x0b, 0x87, []))
    expect(bean1.waitingButton, "收到 0B/87 ACK 后等待按键确认")
    let devBindKey = P256.KeyAgreement.PrivateKey()
    let bindSecret = try devBindKey.sharedSecretFromKeyAgreement(with: bindHostPub)
    let bindSecretBytes = bindSecret.withUnsafeBytes { Array($0) }
    var confirmBody: [UInt8] = [0x01, 0x41] + Array(devBindKey.publicKey.x963Representation)
    confirmBody += [0x20] + bindSecretBytes
    expect(confirmBody.count == 100, "0B/88 确认载荷为 100 字节")
    try bean1.mockNotification(response(0x0b, 0x88, confirmBody))
    expect(bean1.authState == .authenticated && w1.last == BeanCommand.list(0).data, "0B/88 成功后立即检查目录")
    let saved1 = store.load()
    expect(saved1 != nil && saved1?.uid == bindUid && saved1?.lastTimestamp == bindTs, "绑定密钥与时间戳已持久化")

    let meetingClip = Clip(id: 1_765_800_000, end: 1_765_800_012, ms: 12_000)
    try bean1.mockNotification(libraryPacket([meetingClip]))
    expect(bean1.ready && bean1.deviceClips == [meetingClip], "绑定后 05.00 目录可读并载入会议录音列表")

    // 2. 重连 05.00：自动用本地密钥发 0B/8B，验证解密明文与严格递增时间戳
    let bean2 = Recorder(store: store)
    var w2: [Data] = []
    bean2.mockSend = { w2.append($0) }
    try bean2.mockNotification(response(1, 1, info5))
    let devSess2 = P256.KeyAgreement.PrivateKey()
    let hostPub2 = try P256.KeyAgreement.PublicKey(x963Representation: Data(w2[0].dropFirst(9).dropLast()))
    let sessSecret2 = try devSess2.sharedSecretFromKeyAgreement(with: hostPub2)
    try bean2.mockNotification(
        response(0x2e, 1, Array(devSess2.publicKey.x963Representation) + sessSecret2.withUnsafeBytes { Array($0) }))
    expect(bean2.authState == .authenticating && w2.count == 2, "重连 2E/01 后自动发送 0B/8B 鉴权")
    let authFrame = Array(w2[1])
    expect(authFrame[5] == 0x0b && authFrame[6] == 0x8b && authFrame.count == 72, "0B/8B 帧长 72 字节（62B 载荷）")
    let authBody = Array(authFrame.dropFirst(9).dropLast())
    expect(authBody[0] == 0x2c && authBody[45] == 0x10, "0B/8B 载荷格式正确")
    let devDerivedKey = bindSecret.hkdfDerivedSymmetricKey(
        using: SHA256.self, salt: Data([1, 2, 3]), sharedInfo: Data([1, 2, 3]), outputByteCount: 32
    ).withUnsafeBytes { Data($0) }
    let decryptedAuth = try ctr(Data(authBody[1..<45]), key: devDerivedKey, iv: Data(authBody[46..<62]))
    let authUid = String(decoding: decryptedAuth.prefix(40), as: UTF8.self)
    let authTs =
        UInt32(decryptedAuth[40]) | (UInt32(decryptedAuth[41]) << 8) | (UInt32(decryptedAuth[42]) << 16)
        | (UInt32(decryptedAuth[43]) << 24)
    expect(authUid == bindUid && authTs > bindTs, "0B/8B 解密 UID 一致且时间戳严格递增（防重放）")
    try bean2.mockNotification(response(0x0b, 0x8b, [0x00]))
    expect(store.load()?.lastTimestamp == authTs, "0B/8B 通过后持久化新时间戳")
    try bean2.mockNotification(libraryPacket([meetingClip]))
    expect(bean2.ready && bean2.authState == .authenticated, "重连鉴权通过并进入就绪态")

    // 3. 离线会议录音导出（1A/07 flag=0 -> 1A/08 含双击打点 -> 1A/0A -> RFC 7845 Ogg Opus）
    var exportedResult: ExportedClip?
    bean2.exportClip(meetingClip, progress: { _ in }) { res in
        if case .success(let value) = res { exportedResult = value }
    }
    expect(w2.last == BeanCommand.download(meetingClip.id).data, "发送 1A/07 flag=0 离线导出请求")
    let sk2 = sessSecret2.hkdfDerivedSymmetricKey(
        using: SHA256.self, salt: Data([1, 2, 3]), sharedInfo: Data([1, 2, 3]), outputByteCount: 32
    ).withUnsafeBytes { Data($0) }
    let fileKey = Data(repeating: 42, count: 32)
    let iv = Data(repeating: 99, count: 16)
    let nonce = Data(repeating: 11, count: 16)
    let wrapped = try ctr(Data("soundcored3200".utf8) + fileKey, key: sk2, iv: iv)
    let frameCount = 4
    var offHead = little(meetingClip.id) + little(UInt32(frameCount * 166))
    offHead += nonce
    offHead += wrapped
    offHead += iv
    offHead.append(0)
    try bean2.mockNotification(response(0x1a, 7, offHead))

    var encErr: Int32 = 0
    guard let enc = makeEncoder(48000, 1, 2048, &encErr) else { throw BeanError.decoder }
    defer { destroyEncoder(enc) }
    for i in 0..<frameCount {
        var pcm = [Int16](repeating: 0, count: 960)
        pcm[i * 10] = 12000
        var buf = [UInt8](repeating: 0, count: 160)
        let n = pcm.withUnsafeBufferPointer { a in
            buf.withUnsafeMutableBufferPointer { b in
                encode(enc, a.baseAddress, 960, b.baseAddress, 160)
            }
        }
        expect(n > 0, "离线会议 Opus 帧编码")
        let seq = UInt32(i)
        let counter = Data(nonce.prefix(12)) + Data(little(seq * 10).reversed())
        let encrypted = try ctr(Data(buf), key: fileKey, iv: counter)
        let flag: UInt8 = (i == 2) ? 0x01 : 0x00  // 第 2 帧模拟硬件双击打点（40ms）
        try bean2.mockNotification(response(0x1a, 8, little(seq) + [flag] + Array(encrypted) + [0]))
    }
    try bean2.mockNotification(response(0x1a, 0x0a, [0, 0, 0, 0, 0] + little(meetingClip.id)))
    expect(exportedResult != nil && exportedResult?.frameCount == frameCount, "离线会议录音完整导出")
    expect(exportedResult?.highlightOffsetsMs == [40], "准确提取硬件双击重点偏移")
    let ogg = exportedResult!.oggData
    expect(verifyOggCRC(ogg) == 3, "Ogg Opus 封装含 OpusHead/OpusTags/音频页且 CRC32 全通过")
    expect(ogg.range(of: Data("OpusHead".utf8)) != nil && ogg.range(of: Data("OpusTags".utf8)) != nil, "含标准 Opus 头部")

    // 4. 导出后核对删除（1A/10 -> 回读 1B/0E 验证仅删指定条）
    var deleteOK = false
    bean2.deleteClip(meetingClip) { res in
        if case .success = res { deleteOK = true }
    }
    expect(w2.last == BeanCommand.delete(meetingClip.id).data, "发送指定会议录音删除命令")
    try bean2.mockNotification(response(0x1a, 0x10, [1]))
    expect(w2.last == BeanCommand.list(0).data, "删除后自动回读 1B/0E 目录")
    try bean2.mockNotification(libraryPacket([]))
    expect(deleteOK && bean2.deviceClips.isEmpty, "删除回读核对成功")

    // 5. 0B/8B 被拒（FD 未绑定）与主动解绑（0B/87 [0x00]）
    let bean3 = Recorder(store: store)
    var w3: [Data] = []
    bean3.mockSend = { w3.append($0) }
    try bean3.mockNotification(response(1, 1, info5))
    let devSess3 = P256.KeyAgreement.PrivateKey()
    let hostPub3 = try P256.KeyAgreement.PublicKey(x963Representation: Data(w3[0].dropFirst(9).dropLast()))
    let sessSecret3 = try devSess3.sharedSecretFromKeyAgreement(with: hostPub3)
    try bean3.mockNotification(
        response(0x2e, 1, Array(devSess3.publicKey.x963Representation) + sessSecret3.withUnsafeBytes { Array($0) }))
    try bean3.mockNotification(response(0x0b, 0x8b, [0xfd]))
    expect(bean3.needsBind && !bean3.ready, "0B/8B 返回 FD 时提示重新绑定，不崩溃")

    var unboundMsg = ""
    bean2.unbound = { unboundMsg = $0 }
    bean2.unbindFromMac()
    expect(w2.last == AuthBuilder.unbindPacket, "发送 0B/87 [0x00] 解绑指令")
    try bean2.mockNotification(response(0x0b, 0x87, []))
    expect(!unboundMsg.isEmpty && store.load() == nil, "解绑成功后清除本地密钥并回调")

    // 6. lark-cli JSON 输出与错误解析 + 相对路径参数校验
    let driveJSON = Data(#"{"data":{"file_token":"boxcnABC123"}}"#.utf8)
    let minJSON = Data(#"{"data":{"minute_url":"https://feishu.cn/minutes/obcnXYZ987"}}"#.utf8)
    let minFallbackJSON = Data(#"{"minute_token":"obcnFALLBACK"}"#.utf8)
    let errJSON = Data(#"{"ok":false,"error":{"type":"validation","message":"unsafe file path"}}"#.utf8)
    expect(FeishuMinutesUploader.parseDriveFileToken(from: driveJSON) == "boxcnABC123", "解析 drive +upload file_token")
    expect(
        FeishuMinutesUploader.parseMinuteURL(from: minJSON) == "https://feishu.cn/minutes/obcnXYZ987",
        "解析 minutes +upload minute_url")
    expect(
        FeishuMinutesUploader.parseMinuteURL(from: minFallbackJSON) == "https://feishu.cn/minutes/obcnFALLBACK",
        "兼容仅返回 minute_token")
    expect(
        FeishuMinutesUploader.parseErrorMessage(from: errJSON, stderr: Data()) == "unsafe file path",
        "stderr 为空时正确提取 stdout JSON 错误详情")
    let uploadArgs = FeishuMinutesUploader.uploadArguments(for: "D3200-test.ogg")
    expect(uploadArgs.contains("./D3200-test.ogg"), "drive +upload 必须传当前目录下的相对路径")

    // 7. 批量清空多条设备录音（按顺序逐条 1A/10 -> 最后统一 1B/0E 回读核对）
    let beanBatch = Recorder(store: tempStore("batchdel"))
    var wb: [Data] = []
    beanBatch.mockSend = { wb.append($0) }
    var info4 = [UInt8](repeating: 0, count: 65)
    info4.replaceSubrange(3..<8, with: "04.92".utf8)
    try beanBatch.mockNotification(response(1, 1, info4))
    let devSessB = P256.KeyAgreement.PrivateKey()
    let hostPubB = try P256.KeyAgreement.PublicKey(x963Representation: Data(wb[0].dropFirst(9).dropLast()))
    let sessSecretB = try devSessB.sharedSecretFromKeyAgreement(with: hostPubB)
    try beanBatch.mockNotification(
        response(0x2e, 1, Array(devSessB.publicKey.x963Representation) + sessSecretB.withUnsafeBytes { Array($0) }))
    let c1 = Clip(id: 1001, end: 1010, ms: 9000)
    let c2 = Clip(id: 1002, end: 1020, ms: 18000)
    try beanBatch.mockNotification(libraryPacket([c1, c2]))
    expect(beanBatch.deviceClips.count == 2, "批量删除前设备有 2 条录音")
    var batchCount: Int?
    beanBatch.deleteClips(beanBatch.deviceClips) { res in
        if case .success(let n) = res { batchCount = n }
    }
    expect(wb.last == BeanCommand.delete(1002).data, "先删最新一条")
    try beanBatch.mockNotification(response(0x1a, 0x10, []))
    expect(wb.last == BeanCommand.delete(1001).data, "再删下一条")
    try beanBatch.mockNotification(response(0x1a, 0x10, []))
    expect(wb.last == BeanCommand.list(0).data, "全部删完后统一回读 1B/0E 目录")
    try beanBatch.mockNotification(libraryPacket([]))
    expect(batchCount == 2 && beanBatch.deviceClips.isEmpty, "批量清空 2 条并回读确认归零")
    print("通过    05.00 绑定(0B/87->0B/88)、重连鉴权(0B/8B防重放)、会议 OGG 导出、单条/批量核对删除、解绑及妙记解析")
}

func checkV04Optimizations() throws {
    // 1. 偏好读写
    let prefDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("BeanMicPrefs-\(ProcessInfo.processInfo.processIdentifier)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: prefDir) }
    let pStore = PrefsStore(url: prefDir.appendingPathComponent("prefs.json"))
    var p = pStore.load()
    expect(
        p.triggerScope == .anyApp && p.autoCleanup && p.autoArmOnConnect && p.keepLiveIdleAutoOff
            && !p.showFloatingHud && !p.playReadySound,
        "0.4 默认偏好符合方案一与通用模式")
    p.triggerScope = .typelessAndDoubao
    p.playReadySound = true
    pStore.save(p)
    expect(pStore.load() == p, "偏好持久化读写一致")

    // 2. 快速开录（跳过 preList/preInfo，直接发 18/82 [1]，结束仍完整核对并删除）
    var cmds: [BeanCommand] = []
    let fast = Dictation(cleanup: true, knownBefore: [earlier.id: earlier])
    fast.mayStart = { true }
    fast.send = { cmds.append($0) }
    fast.begin(100)
    expect(cmds == [.start] && fast.stage == .starting, "快速通道跳过开录前查询直接发 18/82")
    fast.control(1, now: 100.06)
    fast.newFile(200, now: 100.2)
    expect(cmds.last == .stream(200), "收到新文件后立即请求实时流")
    expect(fast.acceptHeader(200) && fast.frame(100.3), "快速通道正常出声")
    fast.stop(105.0)
    fast.control(2, now: 105.05)
    fast.control(0, now: 105.1)
    fast.closed(200, now: 105.2)
    fast.files([earlier, Clip(id: 200, end: 205, ms: 5000)], now: 105.3)
    fast.info(isRecording: false, now: 105.35)
    expect(cmds.last == .delete(200), "快速通道结束后仍执行完整核对并删除")
    fast.deleted(105.4)
    fast.files([earlier], now: 105.45)
    expect(fast.result == .cleaned, "快速通道删除回读确认成功")

    // 3. 快速通道安全兜底：如果期间意外多了一条未知文件，绝不删除
    let fastDirty = Dictation(cleanup: true, knownBefore: [earlier.id: earlier])
    fastDirty.mayStart = { true }
    fastDirty.begin(100)
    fastDirty.control(1, now: 100.1)
    fastDirty.newFile(200, now: 100.2)
    _ = fastDirty.acceptHeader(200)
    _ = fastDirty.frame(100.3)
    fastDirty.stop(105.0)
    fastDirty.control(2, now: 105.1)
    fastDirty.control(0, now: 105.2)
    fastDirty.closed(200, now: 105.3)
    fastDirty.files([earlier, Clip(id: 200, end: 205, ms: 5000), Clip(id: 250, end: 255, ms: 5000)], now: 105.4)
    fastDirty.info(isRecording: false, now: 105.5)
    expect(fastDirty.result != .cleaned && fastDirty.result != nil, "快速通道发现未知额外文件时拒绝删除")

    // 4. 极速模式长会话（10 分钟 + 5 秒时钟漂移，以及 15 分钟 + 6% 固件时长漂移）依然能正常核对并清理
    let longKeep = Dictation(cleanup: true, knownBefore: [:])
    longKeep.mayStart = { true }
    longKeep.begin(1000)
    longKeep.control(1, now: 1000.1)
    longKeep.newFile(1000, now: 1000.2)
    _ = longKeep.acceptHeader(1000)
    _ = longKeep.frame(1000.3)
    longKeep.stop(1600)
    longKeep.control(2, now: 1600.1)
    longKeep.control(0, now: 1600.2)
    longKeep.closed(1000, now: 1600.3)
    longKeep.files([Clip(id: 1000, end: 1605, ms: 605_000)], now: 1600.4)
    longKeep.info(isRecording: false, now: 1600.5)
    expect(longKeep.stage == .removing, "极速模式 10 分钟长会话允许合理时钟漂移并安全清理")
    longKeep.deleted(1600.6)
    longKeep.files([], now: 1600.7)
    expect(longKeep.result == .cleaned, "极速模式长会话清理回读通过")

    let driftKeep = Dictation(cleanup: true, knownBefore: [earlier.id: earlier])
    driftKeep.mayStart = { true }
    driftKeep.begin(2000)
    driftKeep.control(1, now: 2000.1)
    driftKeep.newFile(2000, now: 2000.2)
    _ = driftKeep.acceptHeader(2000)
    _ = driftKeep.frame(2000.3)
    driftKeep.stop(2900)  // 15 分钟
    driftKeep.control(2, now: 2900.1)
    driftKeep.control(0, now: 2900.2)
    driftKeep.closed(2000, now: 2900.3)
    driftKeep.files([earlier, Clip(id: 2000, end: 2900, ms: 846_000)], now: 2900.4)  // 6% 漂移
    driftKeep.info(isRecording: false, now: 2900.5)
    expect(driftKeep.stage == .removing, "15 分钟长热待命 6% 时长漂移在其余铁证成立时允许安全清理")
    driftKeep.deleted(2900.6)
    driftKeep.files([earlier], now: 2900.7)
    expect(driftKeep.result == .cleaned, "15 分钟长热待命清理回读通过")

    // 5. SampleQueue 可配置启动缓冲（极速 20ms vs 按需 40ms）
    let qFast = SampleQueue()
    qFast.setStartupSamples(960)
    qFast.push([Int16](repeating: 1000, count: 960))
    expect(render(qFast, frames: 480).contains(where: { $0 != 0 }) && qFast.hasRendered, "极速模式单帧 20ms 即刻出声")

    // 6. Wi-Fi SoftAP 协议编解码、RFC 6455 WebSocket 握手与帧校验
    let softApReq = WifiCommands.openSoftAp(ssid: "WiFi-12345", password: "12345")
    expect(softApReq[5] == 0x1a && softApReq[6] == 0x05, "1A/05 Wi-Fi 配置命令头正确")
    let softApResp = Packet(Array(response(0x1a, 0x05, [0x01, 0x2b, 0xa8, 0xc0, 0xbb, 0x01])))
    let ep = WifiCommands.parseEndpoint(softApResp, ssid: "WiFi-12345", password: "12345")
    expect(ep?.ip == "192.168.43.1" && ep?.port == 443, "准确解析 05.00 1A/05 反序 IP 与 443 端口")
    expect(
        WifiCommands.fileHeaderRequestHex(fileId: 0x12345678, transferredSize: 0)
            == "08ee0000001a07120000000000785634121b",
        "WSS 1A/07 18字节十六进制文本请求头一致")
    expect(WifiCommands.transferCompleteHex().count == 22, "WSS 1A/0A 完成帧含校验和共11字节")
    expect(WifiNetwork.sharesSubnet(deviceIP: "192.168.43.1", localIPs: ["192.168.43.88"]), "同子网判定准确")
    expect(!WifiNetwork.sharesSubnet(deviceIP: "192.168.43.1", localIPs: ["192.168.3.78", "192.168.43.1"]), "不同子网与设备本身均拒绝")
    // RFC 6455 §1.3 官方测试向量
    let rfcKey = "dGhlIHNhbXBsZSBub25jZQ=="
    let rfcAccept = WSCodec.expectedAccept(for: rfcKey)
    expect(rfcAccept == "s3pPLMBiTxaQ9kYGzzhZRbK+xOo=", "RFC 6455 Sec-WebSocket-Accept 向量精确通过")
    let upgradeReq = String(decoding: WSCodec.buildUpgradeRequest(host: "192.168.43.1", port: 443, key: rfcKey), as: UTF8.self)
    expect(
        upgradeReq.contains("Upgrade: websocket\r\n") && upgradeReq.contains("User-Agent: okhttp/3.12.13.18\r\n"),
        "保留大小写敏感 HTTP Upgrade 头兼容嵌入式服务端")
    let fake101 = Data("HTTP/1.1 101 Switching Protocols\r\nUpgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Accept: \(rfcAccept)\r\n\r\n".utf8)
    expect(WSCodec.verifyUpgradeResponse(fake101, key: rfcKey), "校验 101 Upgrade 响应通过")
    var wsBuf = WSCodec.encodeClientFrame(opcode: 0x01, payload: Data("FINISH".utf8), mask: [1, 2, 3, 4])
    wsBuf.append(contentsOf: [0x82, 126, 0x01, 0x00] + [UInt8](repeating: 0xAB, count: 256))
    let decoded = WSCodec.decodeFrames(from: &wsBuf)
    expect(decoded.count == 2 && decoded[0] == .text("FINISH") && decoded[1] == .binary(Data(repeating: 0xAB, count: 256)) && wsBuf.isEmpty, "WS 掩码文本帧与 16 位长度二进制帧解析准确")

    // 7. Recorder openWifiSoftAp 模拟端到端
    let beanWifi = Recorder(store: tempStore("wifiopen"))
    var ww: [Data] = []
    beanWifi.mockSend = { ww.append($0) }
    var infoW = [UInt8](repeating: 0, count: 65)
    infoW.replaceSubrange(3..<8, with: "05.00".utf8)
    try beanWifi.mockNotification(response(1, 1, infoW))
    let devSessW = P256.KeyAgreement.PrivateKey()
    let hostPubW = try P256.KeyAgreement.PublicKey(x963Representation: Data(ww[0].dropFirst(9).dropLast()))
    let sessSecretW = try devSessW.sharedSecretFromKeyAgreement(with: hostPubW)
    try beanWifi.mockNotification(
        response(0x2e, 1, Array(devSessW.publicKey.x963Representation) + sessSecretW.withUnsafeBytes { Array($0) }))
    try beanWifi.mockNotification(libraryPacket([]))
    var openedEp: WifiEndpoint?
    beanWifi.openWifiSoftAp { res in
        if case .success(let e) = res { openedEp = e }
    }
    expect(ww.last?[5] == 0x1a && ww.last?[6] == 0x05, "Recorder 发送 1A/05 开启 SoftAP")
    try beanWifi.mockNotification(response(0x1a, 0x05, [0x01, 0x2b, 0xa8, 0xc0, 0xbb, 0x01]))
    expect(openedEp?.ip == "192.168.43.1" && openedEp?.port == 443, "Recorder 收到 1A/05 返回端点")
    beanWifi.suppressDisconnectForWifi = true
    beanWifi.disconnect()
    expect(!beanWifi.ready && !beanWifi.suppressDisconnectForWifi, "Wi-Fi 取消后断开清理不残留状态")

    // networksetup 退出码 0 仍伴随报错文本时的精确识别
    expect(
        WifiNetwork.parseAutoJoinResult(exitCode: 0, output: "") == .joined,
        "networksetup 退出码 0 且无输出判定为加入成功"
    )
    expect(
        WifiNetwork.parseAutoJoinResult(exitCode: 0, output: "Could not find network WiFi-12345.") == .notFound,
        "networksetup 退出码 0 但输出 Could not find 判定为热点未就绪"
    )
    if case .failed = WifiNetwork.parseAutoJoinResult(exitCode: 0, output: "Failed to join network WiFi-12345.") {
        expect(true, "networksetup 退出码 0 但输出 Failed to join 判定为失败")
    } else {
        expect(false, "networksetup Failed to join 应判定为失败")
    }
    if case .failed = WifiNetwork.parseAutoJoinResult(exitCode: 4, output: "") {
        expect(true, "networksetup 非零退出码判定为失败")
    } else {
        expect(false, "networksetup 非零退出码应判定为失败")
    }
    let hwPorts = """
        Hardware Port: Ethernet Adapter (en7)
        Device: en7
        Ethernet Address: aa:bb:cc:dd:ee:ff

        Hardware Port: Wi-Fi
        Device: en0
        Ethernet Address: ac:07:75:36:13:96
        """
    expect(WifiNetwork.parseWifiDevice(from: hwPorts) == "en0", "动态识别 Wi-Fi 网卡名 en0")

    // 默认导出目录必须位于纯本地 Application Support（绝不落入 iCloud Documents），且支持上传成功后自动清理。
    let defaultDir = ExportStorage.directory.path
    expect(
        defaultDir.contains("/Library/Application Support/BeanMic/Exports")
            && !defaultDir.contains("/Documents/"),
        "导出默认目录为纯本地 Application Support/BeanMic/Exports"
    )
    let tmpExportDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("BeanMicExportClean-\(UUID().uuidString)", isDirectory: true)
    let savedTempOgg = try ExportStorage.saveOgg(
        Data([0x4f, 0x67, 0x67, 0x53]),
        clip: Clip(id: 1797409400, end: 1797409420, ms: 20_000),
        in: tmpExportDir
    )
    expect(FileManager.default.fileExists(atPath: savedTempOgg.path), "导出临时 OGG 写入成功")
    expect(ExportStorage.removeLocalFile(at: savedTempOgg), "上传妙记成功后自动清理本地 OGG")
    expect(!FileManager.default.fileExists(atPath: savedTempOgg.path), "清理后本地 OGG 已不存在")
    try? FileManager.default.removeItem(at: tmpExportDir)

    // 电量 01/01、01/03 主动推送/轮询与 01/04 充电状态更新测试
    let batStore = BindingStore(url: FileManager.default.temporaryDirectory
        .appendingPathComponent("BeanMicBat-\(UUID().uuidString)/binding.json"))
    let beanBat = Recorder(store: batStore)
    var batWrites: [Data] = []
    beanBat.mockSend = { batWrites.append($0) }
    var infoBat = [UInt8](repeating: 0, count: 65)
    infoBat[1] = 7   // 71-80% -> 约 80%
    infoBat[2] = 0   // 未充电
    infoBat[38] = 8  // 充电盒 约 90%
    infoBat.replaceSubrange(3..<8, with: Array("05.00".utf8))
    try beanBat.mockNotification(response(1, 1, infoBat))
    let devSessB = P256.KeyAgreement.PrivateKey()
    let hostPubB = try P256.KeyAgreement.PublicKey(x963Representation: Data(batWrites[0].dropFirst(9).dropLast()))
    let sessSecretB = try devSessB.sharedSecretFromKeyAgreement(with: hostPubB)
    try beanBat.mockNotification(
        response(0x2e, 1, Array(devSessB.publicKey.x963Representation) + sessSecretB.withUnsafeBytes { Array($0) }))
    try beanBat.mockNotification(libraryPacket([]))
    expect(beanBat.battery == "约 80%" && beanBat.boxBattery == "约 90%", "01/01 正确解析录音头与充电盒电量")
    try beanBat.mockNotification(response(1, 3, [6, 7]))
    expect(beanBat.battery == "约 70%" && beanBat.boxBattery == "约 80%", "01/03 主动推送实时刷新电量")
    try beanBat.mockNotification(response(1, 4, [1, 0]))
    expect(beanBat.battery == "约 70% 充电中", "01/04 充电状态实时更新显示")
    let beforePoll = batWrites.count
    beanBat.tick(uptime() + 200)
    expect(batWrites.count == beforePoll + 1 && batWrites.last?[5] == 0x01 && batWrites.last?[6] == 0x03,
           "空闲满 180 秒自动发送 01/03 轮询电量")

    // 早停（发 1A/07 前即取消）：05.00 在 1A/0A 中返回 id=0 时，通过目录差集安全清理且不误报
    let early = Dictation(cleanup: true, knownBefore: [earlier.id: earlier])
    var earlyCmds: [BeanCommand] = []
    early.mayStart = { true }
    early.send = { earlyCmds.append($0) }
    early.begin(100)
    early.control(1, now: 100.1)
    early.stop(100.3)
    early.newFile(200, now: 100.9)
    expect(early.stage == .pausing && !earlyCmds.contains(.stream(200)), "早停跳过 1A/07 直接暂停")
    early.control(2, now: 101.0)
    early.control(0, now: 101.1)
    early.closed(0, now: 101.2)
    expect(early.stage == .postList, "早停场景接受 05.00 的 1A/0A(id=0) 并进入目录核对")
    early.files([earlier, Clip(id: 200, end: 201, ms: 900)], now: 101.3)
    early.info(isRecording: false, now: 101.4)
    expect(early.stage == .removing && earlyCmds.last == .delete(200), "早停落盘小文件精确核对后自动删除")
    early.deleted(101.5)
    early.files([earlier], now: 101.6)
    expect(early.result == .cleaned, "早停小文件删除回读后干净恢复")

    // 早停且设备未落盘新文件（目录完全不变）时直接视为已清理，不发删除也不报错
    let earlyEmpty = Dictation(cleanup: true, knownBefore: [earlier.id: earlier])
    var earlyEmptyCmds: [BeanCommand] = []
    earlyEmpty.mayStart = { true }
    earlyEmpty.send = { earlyEmptyCmds.append($0) }
    earlyEmpty.begin(100)
    earlyEmpty.control(1, now: 100.1)
    earlyEmpty.stop(100.2)
    earlyEmpty.newFile(201, now: 100.8)
    earlyEmpty.control(2, now: 100.9)
    earlyEmpty.control(0, now: 101.0)
    earlyEmpty.closed(0, now: 101.1)
    earlyEmpty.files([earlier], now: 101.2)
    earlyEmpty.info(isRecording: false, now: 101.3)
    expect(earlyEmpty.result == .cleaned && !earlyEmptyCmds.contains(.delete(201)), "早停未落盘直接收尾不误删")

    // 早停若收到非零无关编号，仍必须拒绝
    let earlyBad = Dictation(cleanup: true, knownBefore: [earlier.id: earlier])
    earlyBad.mayStart = { true }
    earlyBad.begin(100)
    earlyBad.control(1, now: 100.1)
    earlyBad.stop(100.2)
    earlyBad.newFile(202, now: 100.8)
    earlyBad.control(2, now: 100.9)
    earlyBad.closed(999, now: 101.0)
    expect(earlyBad.result == .problem("结束通知与本次录音不匹配，已保留"), "早停收到无关非零编号仍拒绝")

    // 旧版 prefs.json 兼容升级测试
    let legacyOn = Data("{\"keepLiveIdleAutoOff\":true,\"autoCleanup\":true}".utf8)
    let decodedOn = try JSONDecoder().decode(AppPrefs.self, from: legacyOn)
    expect(decodedOn.autoKeepLiveAfterSpeech && decodedOn.keepLiveIdleMinutes == 20,
           "旧版配置平滑升级为自动热待命+20分钟休眠")
    let legacyOff = Data("{\"keepLiveIdleAutoOff\":false}".utf8)
    let decodedOff = try JSONDecoder().decode(AppPrefs.self, from: legacyOff)
    expect(decodedOff.keepLiveIdleMinutes == 0 && !decodedOff.keepLiveIdleAutoOff,
           "旧版关闭自动休眠配置保持关闭")
    expect(decodedOn.autoHideVirtualMic && decodedOff.autoHideVirtualMic,
           "旧版配置平滑升级后默认开启未待命自动隐藏虚拟声卡")

    let customHideData = Data("{\"autoHideVirtualMic\":false}".utf8)
    let customHide = try JSONDecoder().decode(AppPrefs.self, from: customHideData)
    expect(!customHide.autoHideVirtualMic, "可单独关闭自动隐藏虚拟声卡")

    // 虚拟声卡 AudioBox 自动显隐策略与状态分类测试
    expect(
        !VirtualMicPolicy.shouldBeVisible(
            autoHide: true, armed: false, probing: false, exporting: false, closing: false, quitting: false),
        "已绑定后未连接或未待命时自动隐藏虚拟声卡")
    expect(
        VirtualMicPolicy.shouldBeVisible(
            autoHide: true, hasBinding: false, armed: false, probing: false, exporting: false, closing: false,
            quitting: false),
        "首次安装未绑定前保持虚拟声卡可见，便于在输入法中立即找到")
    expect(
        VirtualMicPolicy.shouldBeVisible(
            autoHide: true, hasBinding: false, armed: false, probing: false, exporting: false, closing: false,
            quitting: true),
        "未绑定前退出应用也不隐藏虚拟声卡")
    expect(
        VirtualMicPolicy.shouldBeVisible(
            autoHide: true, hasBinding: true, manualReveal: true, armed: false, probing: false, exporting: false,
            closing: false, quitting: false),
        "已绑定后点击临时显示虚拟声卡可立即显现")
    expect(
        !VirtualMicPolicy.shouldBeVisible(
            autoHide: true, hasBinding: true, manualReveal: true, armed: false, probing: false, exporting: false,
            closing: false, quitting: true),
        "退出应用时结束临时显示并恢复自动隐藏")
    expect(
        VirtualMicPolicy.shouldBeVisible(
            autoHide: true, armed: true, probing: false, exporting: false, closing: false, quitting: false),
        "连上录音豆并待命时自动显示虚拟声卡")
    expect(
        VirtualMicPolicy.shouldBeVisible(
            autoHide: true, armed: false, probing: true, exporting: false, closing: false, quitting: false),
        "通道检查期间临时显示虚拟声卡")
    expect(
        !VirtualMicPolicy.shouldBeVisible(
            autoHide: true, armed: true, probing: false, exporting: true, closing: false, quitting: false),
        "导出或上传会议录音期间隐藏虚拟声卡")
    expect(
        !VirtualMicPolicy.shouldBeVisible(
            autoHide: true, armed: true, probing: false, exporting: false, closing: true, quitting: false),
        "断开或收尾期间隐藏虚拟声卡")
    expect(
        !VirtualMicPolicy.shouldBeVisible(
            autoHide: true, armed: true, probing: false, exporting: false, closing: false, quitting: true),
        "退出应用时隐藏虚拟声卡")
    expect(
        VirtualMicPolicy.shouldBeVisible(
            autoHide: false, armed: false, probing: false, exporting: false, closing: false, quitting: true),
        "关闭自动隐藏开关后保持虚拟声卡常显")
    expect(
        AudioInventory.classifyDriverStatus(
            targetExists: false, targetSafe: false, boxExists: false, bundleOnDisk: false) == .missing,
        "磁盘与系统均无声卡时判定为未安装")
    expect(
        AudioInventory.classifyDriverStatus(
            targetExists: false, targetSafe: false, boxExists: false, bundleOnDisk: true) == .installedNotLoaded,
        "磁盘已有驱动但 CoreAudio 未加载时判定为已安装未加载")
    expect(
        AudioInventory.classifyDriverStatus(
            targetExists: false, targetSafe: false, boxExists: true, bundleOnDisk: true) == .hidden,
        "仅 Box 在线时判定为已就绪（自动隐藏）")
    expect(
        AudioInventory.classifyDriverStatus(
            targetExists: true, targetSafe: false, boxExists: true, bundleOnDisk: true) == .conflict,
        "声卡被设为系统默认时判定为冲突")
    expect(
        AudioInventory.classifyDriverStatus(
            targetExists: true, targetSafe: true, boxExists: true, bundleOnDisk: true) == .ready,
        "声卡在线且未占用系统默认时判定为就绪")

    // 固件版本兼容策略（已实测放行 + 未实测实验开关）
    expect(FirmwareSupport.isVerified("04.92") && FirmwareSupport.isVerified("05.00"), "已实测固件版本识别正确")
    expect(!FirmwareSupport.isVerified("05.02"), "未实测固件版本默认标记为未实测")
    expect(FirmwareSupport.isAllowed("05.00", allowUnverified: false), "已实测固件默认放行")
    expect(!FirmwareSupport.isAllowed("05.02", allowUnverified: false), "未实测固件默认需确认")
    expect(FirmwareSupport.isAllowed("05.02", allowUnverified: true), "开启实验开关后放行未实测固件")
    expect(!FirmwareSupport.isAllowed("", allowUnverified: true), "空固件版本号始终拒绝")
    expect(!decodedOn.allowUnverifiedFirmware, "旧版配置默认关闭未实测固件开关")
    let expData = Data("{\"allowUnverifiedFirmware\":true}".utf8)
    let expDecoded = try JSONDecoder().decode(AppPrefs.self, from: expData)
    expect(expDecoded.allowUnverifiedFirmware, "可持久化开启未实测固件实验开关")

    // Wi-Fi 快传后网络恢复判定：仅在离开热点网段且获得正常非链路本地 IP 后才允许调用外部上传
    expect(
        !WifiNetwork.hasNormalNetwork(excludingSoftApIP: "192.168.43.1", localIPs: ["192.168.43.2"]),
        "仍在设备热点网段时不视为恢复正常网络")
    expect(
        !WifiNetwork.hasNormalNetwork(excludingSoftApIP: "192.168.43.1", localIPs: ["169.254.12.34"]),
        "仅有链路本地地址时不视为恢复正常网络")
    expect(
        !WifiNetwork.hasNormalNetwork(excludingSoftApIP: "192.168.43.1", localIPs: []),
        "无有效 IPv4 地址时不视为恢复正常网络")
    expect(
        WifiNetwork.hasNormalNetwork(excludingSoftApIP: "192.168.43.1", localIPs: ["10.20.30.40"]),
        "离开热点且获得正常局域网 IP 后允许自动上传")
    print("通过    0.5 偏好持久化、虚拟声卡自动显隐策略、固件兼容策略、快速开录通道、长会话安全清理与 Wi-Fi SoftAP/WSS 协议")
}

func checkOrphanRecoveryAndReconnect() throws {
    // 1. ReconnectPolicy 退避窗口策略
    expect(ReconnectPolicy.retryDelay(elapsed: 0) == 10.0, "断连前 5 分钟每 10 秒重试")
    expect(ReconnectPolicy.retryDelay(elapsed: 299) == 10.0, "断连 299 秒仍每 10 秒重试")
    expect(ReconnectPolicy.retryDelay(elapsed: 600) == 25.0, "断连 5~30 分钟每 25 秒重试")
    expect(ReconnectPolicy.retryDelay(elapsed: 2400) == 60.0, "断连 30 分钟~2 小时每 60 秒重试")
    expect(ReconnectPolicy.retryDelay(elapsed: 7200) == nil, "超过 2 小时自动停止后台重连")

    func makeInfo(recording: Bool, fw: String = "05.00") -> [UInt8] {
        var b = [UInt8](repeating: 0, count: 65)
        b.replaceSubrange(3..<8, with: Array(fw.utf8))
        b[50] = recording ? 1 : 0
        return b
    }

    func finishSessionHandshake(_ bean: Recorder, writes: [Data]) throws {
        let devSess = P256.KeyAgreement.PrivateKey()
        let hostPub = try P256.KeyAgreement.PublicKey(x963Representation: Data(writes[0].dropFirst(9).dropLast()))
        let secret = try devSess.sharedSecretFromKeyAgreement(with: hostPub)
        try bean.mockNotification(
            response(0x2e, 1, Array(devSess.publicKey.x963Representation) + secret.withUnsafeBytes { Array($0) }))
    }

    let existingMeeting = Clip(id: 1_765_800_100, end: 1_765_800_200, ms: 100_000)

    // 2. 无孤儿记录且设备在录音：必须直接拒绝，绝不发送控制指令
    let beanExternalNoOrphan = Recorder(store: tempStore("orphan-none"))
    var wNoOrphan: [Data] = []
    var lossReason1: RecorderLossReason?
    beanExternalNoOrphan.mockSend = { wNoOrphan.append($0) }
    beanExternalNoOrphan.onLoss = { _, r in lossReason1 = r }
    try beanExternalNoOrphan.mockNotification(response(1, 1, makeInfo(recording: true)))
    expect(
        lossReason1 == .externalRecording && wNoOrphan.isEmpty && !beanExternalNoOrphan.ready,
        "无孤儿凭证时遇到设备录音直接拒绝接管")

    // 3. 有孤儿记录（且模拟 BLE RPA 随机地址轮换导致 CBPeripheral UUID 变化），
    //    重连时设备仍在录同一 fileId（含 05.00 不发 1A/0A 靠宽限计时推进）：自动停录、核对并删除
    let beanClean = Recorder(store: tempStore("orphan-clean"))
    var wClean: [Data] = []
    beanClean.mockSend = { wClean.append($0) }
    beanClean.orphanToRecover = OrphanedRecording(
        deviceId: UUID(), fileId: 2000, allowCleanup: true, wasKeepLive: true, disconnectedAt: uptime())
    try beanClean.mockNotification(response(1, 1, makeInfo(recording: true)))
    expect(wClean.count == 1 && wClean[0][5] == 0x2e && wClean[0][6] == 0x01, "有孤儿凭证时允许先握手核对归属")
    try finishSessionHandshake(beanClean, writes: wClean)
    expect(wClean.last == BeanCommand.list(0).data, "握手后查询目录核对未收尾 fileId")
    try beanClean.mockNotification(libraryPacket([existingMeeting, Clip(id: 2000, end: 0, ms: 30_000)]))
    expect(wClean.last == BeanCommand.pause.data && beanClean.isRecoveringOrphan, "匹配唯一未收尾孤儿 fileId 后发送暂停")
    try beanClean.mockNotification(response(0x18, 0x82, [2, 155]))
    expect(wClean.last == BeanCommand.close.data, "收到暂停回执后发送关闭收尾")
    try beanClean.mockNotification(response(0x18, 0x82, [0, 155]))
    // 不发 1A/0A，推进时钟超过 0.6s 宽限期自动进入 01/01 复核
    beanClean.tick(uptime() + 1.0)
    expect(wClean.last == BeanCommand.info.data, "无 1A/0A 时宽限期后自动发 01/01 确认停录")
    try beanClean.mockNotification(response(1, 1, makeInfo(recording: false)))
    expect(wClean.last == BeanCommand.list(0).data, "确认停录后读取目录确认收尾")
    try beanClean.mockNotification(libraryPacket([existingMeeting, Clip(id: 2000, end: 2030, ms: 30_000)]))
    expect(wClean.last == BeanCommand.delete(2000).data, "核对其他会议录音未变后删除孤儿文件")
    try beanClean.mockNotification(response(0x1a, 0x10, [1]))
    expect(wClean.last == BeanCommand.list(0).data, "删除后回读目录确认")
    try beanClean.mockNotification(libraryPacket([existingMeeting]))
    expect(
        beanClean.ready && !beanClean.isRecoveringOrphan
            && beanClean.recoveredOrphanResult == .cleaned(2000)
            && beanClean.deviceClips == [existingMeeting],
        "孤儿录音已安全停止、清理并保留原有会议录音")

    // 4. 有孤儿记录但 allowCleanup=false + 收到 1A/0A 立刻推进：只停录不删除
    let beanKeep = Recorder(store: tempStore("orphan-keep"))
    var wKeep: [Data] = []
    beanKeep.mockSend = { wKeep.append($0) }
    beanKeep.orphanToRecover = OrphanedRecording(
        deviceId: nil, fileId: 2001, allowCleanup: false, wasKeepLive: true, disconnectedAt: uptime())
    try beanKeep.mockNotification(response(1, 1, makeInfo(recording: true)))
    try finishSessionHandshake(beanKeep, writes: wKeep)
    try beanKeep.mockNotification(libraryPacket([existingMeeting, Clip(id: 2001, end: 0, ms: 12_000)]))
    expect(wKeep.last == BeanCommand.pause.data, "允许停止孤儿录音")
    try beanKeep.mockNotification(response(0x18, 0x82, [2, 155]))
    try beanKeep.mockNotification(response(0x18, 0x82, [0, 155]))
    try beanKeep.mockNotification(response(0x1a, 0x0a, [0, 0, 0, 0, 0] + little(2001)))
    expect(wKeep.last == BeanCommand.info.data, "收到 1A/0A 后立即推进 01/01 复核")
    try beanKeep.mockNotification(response(1, 1, makeInfo(recording: false)))
    try beanKeep.mockNotification(libraryPacket([existingMeeting, Clip(id: 2001, end: 2013, ms: 12_000)]))
    expect(
        beanKeep.ready && beanKeep.recoveredOrphanResult == .stoppedKept(2001)
            && !wKeep.contains(BeanCommand.delete(2001).data)
            && beanKeep.deviceClips.count == 2,
        "关闭自动清理时仅停录不删除，并正常进入就绪态")

    // 5. 有孤儿记录（fileId=2000），但用户离开期间手动开了新会议录音（fileId=3000）：必须拒绝停录与删除
    let beanWrongFile = Recorder(store: tempStore("orphan-mismatch"))
    var wWrong: [Data] = []
    var lossReason2: RecorderLossReason?
    beanWrongFile.mockSend = { wWrong.append($0) }
    beanWrongFile.onLoss = { _, r in lossReason2 = r }
    beanWrongFile.orphanToRecover = OrphanedRecording(
        deviceId: nil, fileId: 2000, allowCleanup: true, wasKeepLive: true, disconnectedAt: uptime())
    try beanWrongFile.mockNotification(response(1, 1, makeInfo(recording: true)))
    try finishSessionHandshake(beanWrongFile, writes: wWrong)
    try beanWrongFile.mockNotification(libraryPacket([existingMeeting, Clip(id: 3000, end: 0, ms: 40_000)]))
    expect(
        lossReason2 == .externalRecording && !beanWrongFile.ready
            && !wWrong.contains(BeanCommand.pause.data) && !wWrong.contains(BeanCommand.delete(2000).data),
        "正在录的 fileId 与孤儿凭证不一致时绝不干预会议录音")

    // 6. 孤儿录音在离开期间已被设备自行收尾（b[50]==0，目录中 end>=id）：重连后自动删除并回读确认
    let beanEnded = Recorder(store: tempStore("orphan-ended"))
    var wEnded: [Data] = []
    beanEnded.mockSend = { wEnded.append($0) }
    beanEnded.orphanToRecover = OrphanedRecording(
        deviceId: nil, fileId: 2002, allowCleanup: true, wasKeepLive: true, disconnectedAt: uptime())
    try beanEnded.mockNotification(response(1, 1, makeInfo(recording: false)))
    try finishSessionHandshake(beanEnded, writes: wEnded)
    try beanEnded.mockNotification(libraryPacket([existingMeeting, Clip(id: 2002, end: 2020, ms: 18_000)]))
    expect(wEnded.last == BeanCommand.delete(2002).data, "自行收尾的孤儿文件重连后自动删除")
    try beanEnded.mockNotification(response(0x1a, 0x10, [1]))
    try beanEnded.mockNotification(libraryPacket([existingMeeting]))
    expect(
        beanEnded.ready && beanEnded.recoveredOrphanResult == .alreadyEnded(2002, deleted: true)
            && beanEnded.deviceClips == [existingMeeting],
        "自行收尾的孤儿文件删除回读通过并恢复就绪")

    // 7. 05.00 实机形态：正在录音尚未 close 前，1B/0E 目录暂不包含该未关档文件（openRows 为空，且无 id >= orphan.fileId）
    //    应正常触发 pause -> close -> 01/01 -> postList 核对确认为 orphan.fileId 后自动删除并恢复就绪
    let beanUnindexed = Recorder(store: tempStore("orphan-unindexed"))
    var wUnindexed: [Data] = []
    beanUnindexed.mockSend = { wUnindexed.append($0) }
    let orphanUnindexedId: UInt32 = 1_765_800_500
    beanUnindexed.orphanToRecover = OrphanedRecording(
        deviceId: UUID(), fileId: orphanUnindexedId, allowCleanup: true, wasKeepLive: true,
        disconnectedAt: uptime())
    try beanUnindexed.mockNotification(response(1, 1, makeInfo(recording: true)))
    try finishSessionHandshake(beanUnindexed, writes: wUnindexed)
    // 1B/0E 只返回历史已收尾会议，不含尚未关档的 orphanUnindexedId
    try beanUnindexed.mockNotification(libraryPacket([existingMeeting]))
    expect(wUnindexed.last == BeanCommand.pause.data && beanUnindexed.isRecoveringOrphan, "未入目录索引的孤儿录音也能触发自动停止")
    try beanUnindexed.mockNotification(response(0x18, 0x82, [2, 155]))
    expect(wUnindexed.last == BeanCommand.close.data, "未入索引孤儿录音发送关档收尾")
    try beanUnindexed.mockNotification(response(0x18, 0x82, [0, 155]))
    beanUnindexed.tick(uptime() + 1.0)
    expect(wUnindexed.last == BeanCommand.info.data, "宽限后发 01/01 确认停录")
    try beanUnindexed.mockNotification(response(1, 1, makeInfo(recording: false)))
    try beanUnindexed.mockNotification(
        libraryPacket([existingMeeting, Clip(id: orphanUnindexedId, end: orphanUnindexedId + 17, ms: 17_000)]))
    expect(wUnindexed.last == BeanCommand.delete(orphanUnindexedId).data, "关档后目录出现精确匹配的孤儿文件才执行删除")
    try beanUnindexed.mockNotification(response(0x1a, 0x10, [1]))
    try beanUnindexed.mockNotification(libraryPacket([existingMeeting]))
    expect(
        beanUnindexed.ready && beanUnindexed.recoveredOrphanResult == .cleaned(orphanUnindexedId)
            && beanUnindexed.deviceClips == [existingMeeting],
        "05.00 未入索引孤儿录音安全停录清理并恢复就绪")

    // 8. 防误杀：若原孤儿文件已收尾写入目录（id == orphan.fileId, end >= id）但设备仍在录音，说明用户又新开了会议录音，必须拒绝
    let beanNewAfterOrphan = Recorder(store: tempStore("orphan-new-meeting"))
    var wNewAfter: [Data] = []
    var lossReason3: RecorderLossReason?
    beanNewAfterOrphan.mockSend = { wNewAfter.append($0) }
    beanNewAfterOrphan.onLoss = { _, r in lossReason3 = r }
    beanNewAfterOrphan.orphanToRecover = OrphanedRecording(
        deviceId: nil, fileId: orphanUnindexedId, allowCleanup: true, wasKeepLive: true,
        disconnectedAt: uptime())
    try beanNewAfterOrphan.mockNotification(response(1, 1, makeInfo(recording: true)))
    try finishSessionHandshake(beanNewAfterOrphan, writes: wNewAfter)
    try beanNewAfterOrphan.mockNotification(
        libraryPacket([existingMeeting, Clip(id: orphanUnindexedId, end: orphanUnindexedId + 10, ms: 10_000)]))
    expect(
        lossReason3 == .externalRecording && !beanNewAfterOrphan.ready
            && !wNewAfter.contains(BeanCommand.pause.data)
            && !wNewAfter.contains(BeanCommand.delete(orphanUnindexedId).data),
        "原孤儿已收尾但设备仍在录音时判定为新会议录音，绝不误停误删")

    // 9. 双保险：若未入索引孤儿停录后落盘出的实际 fileId 与孤儿凭证不符，绝不删除该未知文件
    let beanMismatchAfterClose = Recorder(store: tempStore("orphan-mismatch-close"))
    var wMisClose: [Data] = []
    beanMismatchAfterClose.mockSend = { wMisClose.append($0) }
    beanMismatchAfterClose.orphanToRecover = OrphanedRecording(
        deviceId: nil, fileId: orphanUnindexedId, allowCleanup: true, wasKeepLive: true,
        disconnectedAt: uptime())
    try beanMismatchAfterClose.mockNotification(response(1, 1, makeInfo(recording: true)))
    try finishSessionHandshake(beanMismatchAfterClose, writes: wMisClose)
    try beanMismatchAfterClose.mockNotification(libraryPacket([existingMeeting]))
    try beanMismatchAfterClose.mockNotification(response(0x18, 0x82, [2, 155]))
    try beanMismatchAfterClose.mockNotification(response(0x18, 0x82, [0, 155]))
    beanMismatchAfterClose.tick(uptime() + 1.0)
    try beanMismatchAfterClose.mockNotification(response(1, 1, makeInfo(recording: false)))
    let unknownClip = Clip(id: orphanUnindexedId + 999, end: orphanUnindexedId + 1020, ms: 21_000)
    try beanMismatchAfterClose.mockNotification(libraryPacket([existingMeeting, unknownClip]))
    expect(
        beanMismatchAfterClose.ready
            && !wMisClose.contains(BeanCommand.delete(unknownClip.id).data)
            && !wMisClose.contains(BeanCommand.delete(orphanUnindexedId).data)
            && beanMismatchAfterClose.deviceClips.contains(unknownClip),
        "停录后落盘 fileId 与孤儿凭证不一致时绝不删除未知文件")

    print("通过    断连自动重连策略、孤儿热待命精准停录清理、05.00未入索引孤儿恢复与真实会议录音防误触保护")
}

checkTrigger()
checkSession()
checkInterruption()
checkPackets()
do {
    try integration(denied: true)
    try integration()
    try checkFirmware0500AndExport()
    try checkV04Optimizations()
    try checkOrphanRecoveryAndReconnect()
} catch {
    print("模拟失败    \(error)")
    exit(1)
}
print("离线检查通过    \(checks) 项")
