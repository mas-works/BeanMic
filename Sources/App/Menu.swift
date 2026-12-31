import AppKit
import CoreAudio
import ServiceManagement

// 可选实机检查只输出阶段、回执类型、累计时长与峰值，不采集文字、原音或设备标识。
enum FieldCheck {
    static let active = CommandLine.arguments.contains("--field-check")
    static func report(_ text: @autoclosure () -> String) {
        guard active else { return }
        print(String(format: "%.3f", uptime()), text())
        fflush(stdout)
    }
}

final class BeanMenu: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private static let keepLiveMaxContinuousDuration: TimeInterval = 5400  // 单次热流 90 分钟安全上限

    private var icon: NSStatusItem!
    private var link: Recorder?
    private var output: BeanOutput?
    private let prefsStore = PrefsStore()
    private var prefs = AppPrefs()

    // 测试时只允许指定进程的本地空白框。
    private let isSmoke = CommandLine.arguments.contains("--smoke")
    private let catalogOnly = FieldCheck.active && CommandLine.arguments.contains("--catalog-only")
    private let guided = CommandLine.arguments.contains("--guided-test")
    private var pad: NSRunningApplication?
    private var askedToConnect = false
    private var didInitialReady = false
    private var lastReading: AudioInventory.Audience?

    private var gate = TriggerGate()
    private var job: Dictation?
    private var cleanup = true
    private var closing = false
    private var quitting = false
    private var disArmAfterJob = false
    private var audible = false

    // 极速零延迟 / 智能热待命：保持一条后台实时流常开，仅在语音输入法开麦时把 PCM 放行给专用声卡。
    private var keepLive = false
    private var keepLiveGateOpen = false
    private var keepLiveReady = false
    private var keepLiveStartedAt: Instant = 0
    private var keepLiveLastActive: Instant = 0
    private var keepLiveStopping = false

    private var keepLiveIdleLabel: String {
        prefs.keepLiveIdleMinutes > 0 ? "空闲 \(prefs.keepLiveIdleMinutes) 分钟自动休眠" : "需手动关闭"
    }

    private struct AutoReconnectContext {
        let deviceId: UUID?
        let disconnectedAt: Instant
        let retryStartedAt: Instant
        let restoreArmed: Bool
        let reasonLabel: String
    }

    private var autoReconnect: AutoReconnectContext?
    private var autoReconnectWork: DispatchWorkItem?
    private var autoReconnectScanning = false
    private var sleepReconnectSnapshot: AutoReconnectContext?
    private var isSystemSleeping = false
    private var pendingOrphan: OrphanedRecording?
    private var recentProblemDrop: (at: Instant, wasArmed: Bool, wasKeepLive: Bool)?
    private var pendingRestoreArmedAfterInPlaceRecovery = false

    private var uploadingMinutes = false
    private var exportProgress: String?
    private var wifiExportActive = false
    private var wifiRestoreArmed = false
    private var pendingRestoreArmedAfterReconnect = false
    private var wifiSessionToken = 0
    private var wifiManualPrompted = false
    private var activeWifiEndpoint: WifiEndpoint?
    private var wifiTransfer: WifiClipTransfer?
    private var wifiPollTimer: Timer?
    private var wifiPollDeadline: Instant = 0
    private var wifiAutoJoinWork: DispatchWorkItem?
    private var wifiReconnectWork: DispatchWorkItem?
    private var status = "未连接"
    private var ticker: Timer?
    private var tickerInterval: TimeInterval = 0
    private var routeProbeUntil: Instant = 0
    private var manualRevealVirtualMic = false
    private var releasingAt: Instant?
    private var cleanupIssue: String?
    private let hint = HintPanel()
    private var samples = 0, peak = 0
    private var armed: Bool { output != nil }

    private func allowedFocus() -> Bool {
        guard let front = NSWorkspace.shared.frontmostApplication else { return false }
        if guided {
            return pad != nil && pad?.isTerminated == false && front.processIdentifier == pad?.processIdentifier
        }
        guard front.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return false }
        let bundle = front.bundleIdentifier ?? ""
        let path = front.executableURL?.path
        if bundle == "com.apple.systempreferences" || bundle == "com.apple.SystemSettings"
            || bundle == "com.apple.loginwindow"
        {
            return false
        }
        // 语音输入法本体窗口在前台时通常是其设置/试音页，避免预览误触发。
        if AudioInventory.isTypeless(bundle: bundle, path: path)
            || AudioInventory.isDoubaoIme(bundle: bundle, path: path)
        {
            return false
        }
        return true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !isSmoke, let id = Bundle.main.bundleIdentifier,
            NSRunningApplication.runningApplications(withBundleIdentifier: id).count > 1
        {
            NSApp.terminate(nil)
            return
        }
        prefs = prefsStore.load()
        cleanup = prefs.autoCleanup
        icon = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        icon.menu = menu
        refreshBarIcon()
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(
            self, selector: #selector(sleeping), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(
            self, selector: #selector(sleeping), name: NSWorkspace.sessionDidResignActiveNotification,
            object: nil)
        center.addObserver(
            self, selector: #selector(wokeUp), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(
            self, selector: #selector(wokeUp), name: NSWorkspace.sessionDidBecomeActiveNotification,
            object: nil)
        center.addObserver(
            self, selector: #selector(wokeUp), name: NSWorkspace.screensDidWakeNotification,
            object: nil)
        if isSmoke {
            menuNeedsUpdate(menu)
            print("菜单冷启动通过 · \(menu.items.count) 项 · 蓝牙与按键监听均关闭")
            precondition(link == nil && output == nil && !armed && job == nil)
            NSApp.terminate(nil)
        } else if FieldCheck.active {
            if guided {
                guard let i = CommandLine.arguments.firstIndex(of: "--guided-test"),
                    CommandLine.arguments.indices.contains(i + 1),
                    let pid = Int32(CommandLine.arguments[i + 1]),
                    let app = NSRunningApplication(processIdentifier: pid),
                    !app.isTerminated, app.executableURL?.lastPathComponent == "FieldPad"
                else {
                    notice("未找到已指定的测试框，请重开测试")
                    return
                }
                pad = app
                FieldCheck.report("仅允许在本机听写测试框中触发")
            }
            if CommandLine.arguments.contains("--scan") {
                startScan(useSavedDevice: !guided && !catalogOnly)
            }
        } else {
            syncVirtualMicVisibility()
        }
    }

    private func syncVirtualMicVisibility() {
        guard !isSmoke, !catalogOnly else { return }
        let visible = VirtualMicPolicy.shouldBeVisible(
            autoHide: prefs.autoHideVirtualMic,
            hasBinding: BindingStore().load() != nil,
            manualReveal: manualRevealVirtualMic,
            armed: armed || pendingRestoreArmedAfterInPlaceRecovery,
            probing: routeProbeUntil > 0,
            exporting: wifiExportActive || link?.isExporting == true || uploadingMinutes,
            closing: closing,
            quitting: quitting
        )
        _ = AudioInventory.setVirtualMicVisible(visible)
    }

    private func barVisual() -> (symbol: String, title: String) {
        if uploadingMinutes { return ("icloud.and.arrow.up", " 上传…") }
        if wifiExportActive || link?.isExporting == true {
            if let exportProgress, exportProgress.contains("%") {
                let short = exportProgress.split(separator: "（").first.map(String.init) ?? "导出…"
                return ("arrow.down.circle", " " + short)
            }
            return ("arrow.down.circle", wifiExportActive ? " Wi-Fi…" : " 导出…")
        }
        if keepLiveStopping || (job != nil && !keepLive && gate.state == .finishing) {
            return ("hourglass", " 清理…")
        }
        if audible { return ("waveform", " 收音中") }
        if keepLive {
            return keepLiveReady ? ("bolt.fill", "") : ("bolt", " 预热…")
        }
        if armed {
            if job != nil { return ("mic", " 准备…") }
            return ("mic", "")
        }
        if routeProbeUntil > 0 { return ("antenna.radiowaves.left.and.right", " 检测…") }
        if autoReconnect != nil { return ("dot.radiowaves.left.and.right", "") }
        return ("mic.slash", "")
    }

    private func refreshBarIcon() {
        let visual = barVisual()
        icon?.button?.image = NSImage(systemSymbolName: visual.symbol, accessibilityDescription: "BeanMic")
        icon?.button?.title = visual.title
        icon?.button?.toolTip = status
    }

    private func display(_ message: String) {
        FieldCheck.report(message)
        status = message
        refreshBarIcon()
    }

    private func playReadyCue() {
        guard prefs.playReadySound else { return }
        if let sound = NSSound(named: NSSound.Name("Tink")) {
            sound.volume = 0.35
            sound.play()
        }
    }

    private func headerSummary() -> String {
        if let cleanupIssue, !cleanupIssue.isEmpty { return cleanupIssue }
        if uploadingMinutes { return exportProgress ?? "正在上传飞书妙记…" }
        guard let link else {
            if autoReconnect != nil {
                return activePendingOrphan() != nil
                    ? "等待录音豆回到附近自动重连（将清理残留录音）…"
                    : "等待录音豆回到附近自动重连…"
            }
            if status == "未连接" {
                switch AudioInventory.driverStatus {
                case .missing:
                    return "未连接 · 虚拟声卡未安装"
                case .installedNotLoaded:
                    return "未连接 · 虚拟声卡已安装但未加载"
                case .conflict:
                    return "未连接 · 声卡设为系统默认，请先恢复原输入输出"
                case .ready:
                    return BindingStore().load() == nil
                        ? "未连接 · 虚拟声卡已就绪（输入法可见）"
                        : "未连接 · 虚拟声卡已就绪"
                case .hidden:
                    return "未连接 · 虚拟声卡已就绪（未待命自动隐藏）"
                }
            }
            return status
        }
        let batteryPart = link.battery.isEmpty ? "" : " · 电量 \(link.battery)"
        if link.waitingButton { return "录音豆\(batteryPart) · 等待按键确认" }
        if link.needsBind { return "录音豆\(batteryPart) · 需绑定本机" }
        if wifiExportActive || link.isExporting || uploadingMinutes { return exportProgress ?? "正在处理会议录音…" }
        guard link.ready else { return status }
        switch AudioInventory.driverStatus {
        case .conflict:
            return "声卡设为系统默认，请先恢复原输入输出"
        case .installedNotLoaded:
            return "专用虚拟声卡已安装但未加载（请重启 Mac）"
        case .missing:
            return "专用虚拟声卡未安装（请运行 BeanMic.pkg）"
        case .hidden, .ready:
            break
        }
        if keepLiveStopping { return "录音豆\(batteryPart) · 正在清理极速缓存…" }
        if keepLive {
            if keepLiveGateOpen { return "录音豆\(batteryPart) · 极速收音中" }
            return keepLiveReady ? "录音豆\(batteryPart) · 极速待命（零延迟）" : "录音豆\(batteryPart) · 极速预热中…"
        }
        if armed {
            if audible { return "录音豆\(batteryPart) · 实时收音中" }
            if job != nil { return gate.state == .finishing ? "录音豆\(batteryPart) · 正在清理…" : "录音豆\(batteryPart) · 正在准备…" }
            return "录音豆\(batteryPart) · 按需待命"
        }
        return "录音豆\(batteryPart) · 已连接"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        @discardableResult func row(_ text: String, _ action: Selector? = nil) -> NSMenuItem {
            let item = NSMenuItem(title: text, action: action, keyEquivalent: "")
            item.target = self
            menu.addItem(item)
            return item
        }

        let driver = AudioInventory.target
        let driverStatus = AudioInventory.driverStatus
        if let link, link.ready, !wifiExportActive, !uploadingMinutes {
            link.refreshBatteryIfIdle()
        }
        row(headerSummary())
        if driverStatus == .missing {
            row("安装虚拟声卡说明（请运行 BeanMic.pkg）…", #selector(showDriverHelp))
        } else if driverStatus == .installedNotLoaded {
            row("虚拟声卡尚未加载（查看解决方法）…", #selector(showDriverHelp))
        }
        menu.addItem(.separator())

        if routeProbeUntil > 0 {
            row("取消输入通道检查", #selector(cancelProbe))
        } else if let link {
            if !link.candidates.isEmpty {
                for (id, p) in link.candidates.sorted(by: { $0.key.uuidString < $1.key.uuidString }) {
                    row("连接 \(p.name ?? "D3200") · \(id.uuidString.suffix(4))", #selector(selectDevice(_:)))
                        .representedObject = id
                }
            } else if link.waitingButton {
                row("请 60 秒内按一下充电盒按键确认…")
            } else if link.needsBind {
                row("绑定到本机 Mac（需按充电盒按键）…", #selector(bindDevice))
            } else if wifiExportActive || link.isExporting || uploadingMinutes {
                row(exportProgress ?? "正在导出或上传会议录音…")
                if wifiExportActive { row("取消 Wi-Fi 快传", #selector(cancelWifiExport)) }
            } else if link.ready {
                let driverReady = AudioInventory.driverInstalled
                let standby = row("语音输入待命", #selector(toggleStandby))
                standby.state = armed ? .on : .off
                if !driverReady || keepLiveStopping || closing { standby.action = nil }

                let fastTitle =
                    keepLive
                    ? "⚡ 极速热待命（\(keepLiveIdleLabel)）"
                    : "⚡ 立即预热极速模式（免首句等待）"
                let fast = row(fastTitle, #selector(toggleKeepLive))
                fast.state = keepLive ? .on : .off
                if !driverReady || keepLiveStopping || closing || (job != nil && !keepLive) {
                    fast.action = nil
                }

                if job != nil && !keepLive {
                    row("停止当前收音", #selector(emergency))
                }

                let meetingRow = row("会议录音（\(link.deviceClips.count) 条）")
                meetingRow.submenu = buildMeetingSubmenu(for: link)
            }
            if !closing {
                let disconnectTitle =
                    (link.ready || wifiExportActive || link.waitingButton || link.needsBind)
                    ? "断开蓝牙" : "取消连接"
                row(disconnectTitle, #selector(releaseDevice))
            }
        } else if uploadingMinutes {
            row(exportProgress ?? "正在上传飞书妙记…")
        } else if autoReconnect != nil {
            row("立即重连录音豆", #selector(reconnectNow))
            row("取消自动重连", #selector(cancelAutoReconnect))
            if manualRevealVirtualMic {
                row("完成输入法选麦（恢复自动隐藏声卡）", #selector(toggleManualRevealVirtualMic))
            } else if driverStatus == .hidden {
                row("临时显示虚拟声卡（去输入法选麦）", #selector(toggleManualRevealVirtualMic))
            }
        } else {
            let hasBinding = BindingStore().load() != nil
            row(hasBinding ? "连接录音豆" : "查找并连接录音豆", #selector(connectPrimary))
            if manualRevealVirtualMic {
                row("完成输入法选麦（恢复自动隐藏声卡）", #selector(toggleManualRevealVirtualMic))
            } else if driverStatus == .hidden {
                row("临时显示虚拟声卡（去输入法选麦）", #selector(toggleManualRevealVirtualMic))
            }
        }

        menu.addItem(.separator())
        let moreRow = row("设置与更多")
        moreRow.submenu = buildSettingsSubmenu(driver: driver)
        row("退出", #selector(quit))
    }

    private func buildMeetingSubmenu(for link: Recorder) -> NSMenu {
        let sub = NSMenu()
        if keepLive || keepLiveStopping {
            sub.addItem(NSMenuItem(title: "请先取消勾选「⚡ 极速热待命」再导出", action: nil, keyEquivalent: ""))
        } else if job != nil {
            sub.addItem(NSMenuItem(title: "请等待当前收音结束后导出", action: nil, keyEquivalent: ""))
        } else if link.deviceClips.isEmpty {
            sub.addItem(NSMenuItem(title: "设备上暂无已结束的录音", action: nil, keyEquivalent: ""))
        } else {
            for clip in link.deviceClips {
                let item = NSMenuItem(
                    title: ExportStorage.clipLabel(clip),
                    action: #selector(handleClip(_:)),
                    keyEquivalent: ""
                )
                item.target = self
                item.representedObject = clip
                sub.addItem(item)
            }
        }
        sub.addItem(.separator())
        let busy = keepLive || keepLiveStopping || job != nil
        if !link.deviceClips.isEmpty {
            let clearAll = NSMenuItem(
                title: "清空全部设备录音（\(link.deviceClips.count) 条）…",
                action: busy ? nil : #selector(clearAllClips),
                keyEquivalent: ""
            )
            clearAll.target = self
            sub.addItem(clearAll)
        }
        let refresh = NSMenuItem(
            title: "刷新设备录音列表",
            action: busy ? nil : #selector(refreshClips),
            keyEquivalent: ""
        )
        refresh.target = self
        sub.addItem(refresh)
        let openDir = NSMenuItem(
            title: "打开本地导出目录", action: #selector(openExportFolder), keyEquivalent: "")
        openDir.target = self
        sub.addItem(openDir)
        return sub
    }

    private static let feishuMinutesHomeURL = URL(string: "https://feishu.cn/minutes/home")!

    private func buildSettingsSubmenu(driver: UInt32?) -> NSMenu {
        let sub = NSMenu()
        @discardableResult func addItem(
            to menu: NSMenu, _ title: String, _ action: Selector? = nil, checked: Bool = false
        ) -> NSMenuItem {
            let m = NSMenuItem(title: title, action: action, keyEquivalent: "")
            m.target = self
            m.state = checked ? .on : .off
            menu.addItem(m)
            return m
        }

        if isSmoke {
            addItem(to: sub, "开机自动启动", #selector(toggleLaunchAtLogin), checked: false)
        } else {
            let loginStatus = SMAppService.mainApp.status
            let loginTitle =
                loginStatus == .requiresApproval ? "开机自动启动（需在系统设置允许）" : "开机自动启动"
            addItem(to: sub, loginTitle, #selector(toggleLaunchAtLogin), checked: loginStatus == .enabled)
        }

        // 将“自动热待命”与“空闲休眠时长”合并为单一菜单项（-1 表示关闭自动热待命）
        let hotMenu = NSMenu()
        let currentHotChoice = prefs.autoKeepLiveAfterSpeech ? prefs.keepLiveIdleMinutes : -1
        for (value, label) in [
            (-1, "关闭（每次按需启动）"),
            (15, "空闲 15 分钟自动休眠"),
            (20, "空闲 20 分钟自动休眠（推荐）"),
            (30, "空闲 30 分钟自动休眠"),
            (0, "常开（仅手动关闭）"),
        ] {
            let m = addItem(
                to: hotMenu, label, #selector(selectHotStandbyMode(_:)),
                checked: currentHotChoice == value)
            m.representedObject = value
        }
        let hotRow = addItem(to: sub, "热待命模式")
        hotRow.submenu = hotMenu

        addItem(to: sub, "收音就绪时轻声提示", #selector(toggleReadySound), checked: prefs.playReadySound)

        // 高级选项折叠为三级菜单，保持默认行为最优且主设置页清爽
        let advMenu = NSMenu()
        let scopeMenu = NSMenu()
        for option in [TriggerScope.anyApp, .typelessAndDoubao, .typelessOnly] {
            let s = addItem(
                to: scopeMenu, option.label, #selector(selectTriggerScope(_:)),
                checked: prefs.triggerScope == option)
            s.representedObject = option.rawValue
        }
        addItem(to: advMenu, "触发范围").submenu = scopeMenu
        addItem(
            to: advMenu, "未待命时自动隐藏虚拟声卡（自动退回电脑麦）",
            #selector(toggleAutoHideVirtualMic), checked: prefs.autoHideVirtualMic)
        addItem(to: advMenu, "听写后自动清理设备录音", #selector(toggleAutoCleanup), checked: prefs.autoCleanup)
        addItem(to: advMenu, "连接后自动开启待命", #selector(toggleAutoArm), checked: prefs.autoArmOnConnect)
        addItem(to: advMenu, "显示屏幕顶部浮窗", #selector(toggleFloatingHud), checked: prefs.showFloatingHud)
        addItem(
            to: advMenu, "允许未经实测的固件版本（实验）",
            #selector(toggleAllowUnverifiedFirmware), checked: prefs.allowUnverifiedFirmware)
        advMenu.addItem(.separator())
        let sysIn = AudioInventory.label(kAudioHardwarePropertyDefaultInputDevice)
        addItem(to: advMenu, "系统默认输入：\(sysIn)")
        if link == nil {
            addItem(to: advMenu, "重新查找录音豆", #selector(rescanAll))
            if AudioInventory.driverInstalled && routeProbeUntil == 0 {
                addItem(to: advMenu, "检查输入通道（不连接录音豆）", #selector(probe))
            }
        }
        addItem(to: sub, "高级选项").submenu = advMenu

        sub.addItem(.separator())
        let drvTag: String
        switch AudioInventory.driverStatus {
        case .missing: drvTag = "声卡未安装"
        case .installedNotLoaded: drvTag = "声卡未加载（需重启 Mac）"
        case .hidden: drvTag = "声卡已就绪（自动隐藏）"
        case .conflict: drvTag = "声卡冲突"
        case .ready: drvTag = "声卡已就绪"
        }
        if let link, !link.firmware.isEmpty {
            let bindTag = link.authState == .authenticated ? "已绑定" : (link.needsBind ? "未鉴权" : "免鉴权")
            let boxTag = link.boxBattery.isEmpty ? "" : " · 盒 \(link.boxBattery)"
            addItem(to: sub, "固件 \(link.firmware) · \(bindTag)\(boxTag) · \(drvTag)")
        } else {
            let saved = BindingStore().load() != nil
            addItem(to: sub, "\(saved ? "未连接 · 已保存绑定" : "未连接 · 尚未绑定") · \(drvTag)")
        }

        sub.addItem(.separator())
        addItem(to: sub, "打开本地会议导出目录", #selector(openExportFolder))
        if let link, link.ready, link.hasSavedBinding, !keepLive, !keepLiveStopping, job == nil,
            !link.isExporting, !uploadingMinutes
        {
            addItem(to: sub, "解绑本机（切回原手机 App）…", #selector(unbindDevice))
        }
        let appVer = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "0.5"
        addItem(to: sub, "使用说明（\(appVer)）", #selector(help))
        return sub
    }

    // MARK: - 偏好切换

    @objc private func selectTriggerScope(_ item: NSMenuItem) {
        guard let raw = item.representedObject as? String, let next = TriggerScope(rawValue: raw) else {
            return
        }
        prefs.triggerScope = next
        prefsStore.save(prefs)
    }

    @objc private func toggleAutoCleanup() {
        prefs.autoCleanup.toggle()
        cleanup = prefs.autoCleanup
        prefsStore.save(prefs)
    }

    @objc private func toggleAutoArm() {
        prefs.autoArmOnConnect.toggle()
        prefsStore.save(prefs)
    }

    @objc private func toggleAutoHideVirtualMic() {
        prefs.autoHideVirtualMic.toggle()
        if !prefs.autoHideVirtualMic { manualRevealVirtualMic = false }
        prefsStore.save(prefs)
        syncVirtualMicVisibility()
    }

    @objc private func toggleManualRevealVirtualMic() {
        guard AudioInventory.driverInstalled else {
            showDriverHelp()
            return
        }
        manualRevealVirtualMic.toggle()
        syncVirtualMicVisibility()
        if manualRevealVirtualMic {
            display("已临时显示虚拟声卡（去输入法选完可恢复自动隐藏）")
        } else {
            display("未连接")
        }
    }

    @objc private func showDriverHelp() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        if AudioInventory.driverStatus == .installedNotLoaded {
            alert.messageText = "虚拟声卡已安装，但系统音频服务尚未加载"
            alert.informativeText = """
                检测到驱动文件已存在于 /Library/Audio/Plug-Ins/HAL/RecordingBeanAudio2ch.driver，但 macOS 音频服务（coreaudiod）尚未加载它。

                处理方式（任选其一）：
                1. 重新双击运行 BeanMic.pkg 安装包，安装程序会自动清理隔离属性并重载系统音频服务；
                2. 或者直接重启一次 Mac，开机后即可在豆包输入法 / Typeless 中看到 Recording Bean Audio 2ch。
                """
        } else {
            alert.messageText = "尚未安装专用虚拟声卡"
            alert.informativeText = """
                BeanMic 需要专用虚拟声卡（Recording Bean Audio 2ch）把录音豆的实时声音传给豆包输入法 / Typeless 等应用。

                处理方式：
                • 请下载并双击运行完整版 BeanMic.pkg 安装包（已内置主程序与虚拟声卡驱动，一次装好并自动生效）。
                • 如之前仅解压了便携 .zip 包，请改用 BeanMic.pkg 安装即可。
                """
        }
        alert.addButton(withTitle: "知道了")
        alert.runModal()
    }

    @objc private func selectHotStandbyMode(_ item: NSMenuItem) {
        guard let value = item.representedObject as? Int else { return }
        if value < 0 {
            prefs.autoKeepLiveAfterSpeech = false
        } else {
            prefs.autoKeepLiveAfterSpeech = true
            prefs.keepLiveIdleMinutes = value
            prefs.keepLiveIdleAutoOff = value > 0
        }
        prefsStore.save(prefs)
        if keepLive && keepLiveReady && !keepLiveGateOpen {
            display("极速热待命（\(keepLiveIdleLabel)）")
        }
    }

    @objc private func toggleReadySound() {
        prefs.playReadySound.toggle()
        prefsStore.save(prefs)
    }

    @objc private func toggleFloatingHud() {
        prefs.showFloatingHud.toggle()
        if !prefs.showFloatingHud { hint.hide() }
        prefsStore.save(prefs)
    }

    @objc private func toggleAllowUnverifiedFirmware() {
        prefs.allowUnverifiedFirmware.toggle()
        prefsStore.save(prefs)
    }

    @objc private func toggleLaunchAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled {
                try service.unregister()
                display("已关闭开机自动启动")
            } else {
                try service.register()
                if service.status == .requiresApproval {
                    display("请在系统设置「登录项与扩展」中允许开机自启")
                    SMAppService.openSystemSettingsLoginItems()
                } else {
                    display("已开启开机自动启动")
                }
            }
        } catch {
            notice("切换开机自启失败，请从「应用程序」打开后再试：\(error.localizedDescription)")
        }
    }

    // MARK: - 连接与绑定

    @objc private func help() {
        if let file = Bundle.main.url(forResource: "GUIDE", withExtension: "txt") {
            NSWorkspace.shared.open(file)
        }
    }

    private func notice(_ message: String, alwaysHud: Bool = true) {
        display(message)
        if alwaysHud || prefs.showFloatingHud {
            hint.show(message, color: .systemOrange, temporary: true)
        }
    }

    @objc private func connectPrimary() {
        isSystemSleeping = false
        clearAutoReconnectState()
        startScan(useSavedDevice: true)
    }

    @objc private func rescanAll() {
        isSystemSleeping = false
        clearAutoReconnectState()
        startScan(useSavedDevice: false)
    }

    @objc private func reconnectNow() {
        isSystemSleeping = false
        guard let ctx = autoReconnect else {
            connectPrimary()
            return
        }
        autoReconnectWork?.cancel()
        autoReconnectWork = nil
        guard link == nil, !armed else { return }
        autoReconnectScanning = false
        startScan(
            useSavedDevice: true,
            preferredDeviceID: ctx.deviceId,
            scanTimeout: 25,
            initialStatus: "正在重新连接录音豆…",
            silentAutoReconnect: false
        )
    }

    @objc private func cancelAutoReconnect() {
        clearAutoReconnectState()
        sleepReconnectSnapshot = nil
        if link != nil {
            shutdown()
        } else {
            cleanupIssue = nil
            display("未连接")
        }
    }

    private func activePendingOrphan(now: Instant = uptime()) -> OrphanedRecording? {
        guard let orphan = pendingOrphan else { return nil }
        if now - orphan.disconnectedAt > ReconnectPolicy.orphanMaxAge {
            pendingOrphan = nil
            return nil
        }
        return orphan
    }

    private func clearAutoReconnectState() {
        autoReconnectWork?.cancel()
        autoReconnectWork = nil
        autoReconnect = nil
        autoReconnectScanning = false
    }

    private func startAutoReconnect(_ ctx: AutoReconnectContext, initialDelay: TimeInterval) {
        guard !isSmoke, !FieldCheck.active, !quitting, !isSystemSleeping else { return }
        autoReconnectWork?.cancel()
        autoReconnect = ctx
        autoReconnectScanning = false
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.autoReconnectWork = nil
            guard let active = self.autoReconnect, !self.isSystemSleeping, !self.closing, !self.quitting,
                !self.uploadingMinutes, !self.wifiExportActive, self.link == nil, !self.armed
            else { return }
            self.startScan(
                useSavedDevice: true,
                preferredDeviceID: active.deviceId,
                scanTimeout: ReconnectPolicy.scanTimeout,
                initialStatus: "正在等待录音豆回到附近…",
                silentAutoReconnect: true
            )
        }
        autoReconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + initialDelay, execute: work)
    }

    private func scheduleNextAutoReconnect(_ ctx: AutoReconnectContext) {
        let elapsed = max(0, uptime() - ctx.retryStartedAt)
        guard let delay = ReconnectPolicy.retryDelay(elapsed: elapsed) else {
            clearAutoReconnectState()
            cleanupIssue = nil
            display("未连接")
            return
        }
        display(
            activePendingOrphan() != nil
                ? "等待录音豆回到附近自动重连（将清理残留录音）…"
                : "等待录音豆回到附近自动重连…"
        )
        startAutoReconnect(ctx, initialDelay: delay)
    }

    private func startScan(
        useSavedDevice: Bool,
        preferredDeviceID: UUID? = nil,
        scanTimeout: TimeInterval = 25,
        initialStatus: String = "正在查找录音豆…",
        silentAutoReconnect: Bool = false
    ) {
        guard link == nil, !armed else { return }
        wifiReconnectWork?.cancel()
        wifiReconnectWork = nil
        cleanupIssue = nil
        didInitialReady = false
        askedToConnect = false
        autoReconnectScanning = silentAutoReconnect
        let bean = Recorder()
        bean.orphanToRecover = activePendingOrphan()
        if FieldCheck.active, let index = CommandLine.arguments.firstIndex(of: "--device"),
            CommandLine.arguments.indices.contains(index + 1),
            let known = UUID(uuidString: CommandLine.arguments[index + 1])
        {
            bean.known = known
        } else if let preferredDeviceID {
            bean.known = preferredDeviceID
            bean.autoConnectSingle = true
        } else if useSavedDevice, let saved = bean.savedDeviceID {
            bean.known = saved
            bean.autoConnectSingle = true
        } else if useSavedDevice {
            bean.autoConnectSingle = true
        }

        bean.note = { [weak self, weak bean] message in
            guard let self, let bean, self.link === bean else { return }
            self.display(message)
            if (self.guided || self.catalogOnly), !self.askedToConnect, !bean.candidates.isEmpty {
                self.askedToConnect = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak bean] in
                    guard let self, let bean, self.link === bean, bean.candidates.count == 1,
                        let id = bean.candidates.keys.first
                    else { return }
                    bean.connect(id)
                }
            }
            if bean.waitingButton {
                self.hint.show("请 60 秒内按一下充电盒按键确认绑定", color: .systemBlue)
            } else if bean.needsBind {
                self.clearAutoReconnectState()
                self.hint.show("请在菜单点「绑定到本机 Mac」完成 05.00 鉴权", color: .systemOrange, temporary: true)
                if self.catalogOnly {
                    self.shutdown()
                    return
                }
            } else if bean.ready {
                if !self.keepLive && self.job == nil { self.hint.hide() }
                if !self.didInitialReady {
                    self.didInitialReady = true
                    self.isSystemSleeping = false
                    let reconnectCtx = self.autoReconnect
                    self.clearAutoReconnectState()
                    self.sleepReconnectSnapshot = nil
                    self.pendingOrphan = nil
                    self.recentProblemDrop = nil
                    self.pendingRestoreArmedAfterInPlaceRecovery = false
                    FieldCheck.report("电量 \(bean.battery)")
                    if let recovered = bean.recoveredOrphanResult {
                        let hudMsg: String
                        let hudColor: NSColor
                        switch recovered {
                        case .cleaned:
                            hudMsg = "已自动重连，并停止清理了断连前残留录音"
                            hudColor = .systemGreen
                        case .alreadyEnded(_, deleted: true):
                            hudMsg = "已自动重连，并清理了断连前残留录音"
                            hudColor = .systemGreen
                        case .stoppedKept:
                            hudMsg = "已自动重连，并停止了断连前残留录音（已保留）"
                            hudColor = .systemBlue
                        case .alreadyEnded(_, deleted: false):
                            hudMsg = "已自动重连，但残留录音未确认删除，请核对目录"
                            hudColor = .systemOrange
                        }
                        self.display(hudMsg)
                        if self.prefs.showFloatingHud || reconnectCtx != nil {
                            self.hint.show(hudMsg, color: hudColor, temporary: true)
                        }
                    }
                    if self.catalogOnly {
                        self.shutdown()
                        return
                    }
                    // 自动重连 / 休眠唤醒后仅恢复「按需待命」，不主动向硬件发 18/82 [1] 盲目开录：
                    // 既可防止携电脑去会议室开盖蹭到弱信号时隔空点亮桌上录音豆，回工位后说第一句也会按设置自动切回极速热待命。
                    if self.guided, bean.firmware == "05.00" {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                            self?.armStandby(interactive: false)
                        }
                    } else if self.prefs.autoArmOnConnect || self.pendingRestoreArmedAfterReconnect
                        || (reconnectCtx?.restoreArmed ?? false)
                    {
                        self.pendingRestoreArmedAfterReconnect = false
                        self.armStandby(interactive: false)
                    } else {
                        self.syncVirtualMicVisibility()
                    }
                } else if self.pendingRestoreArmedAfterInPlaceRecovery {
                    self.pendingRestoreArmedAfterInPlaceRecovery = false
                    if let recovered = bean.recoveredOrphanResult {
                        switch recovered {
                        case .cleaned, .alreadyEnded(_, deleted: true):
                            self.cleanupIssue = nil
                            self.pendingOrphan = nil
                            self.recentProblemDrop = nil
                            if !self.armed {
                                self.armStandby(interactive: false)
                            } else {
                                self.syncVirtualMicVisibility()
                            }
                        case .stoppedKept, .alreadyEnded(_, deleted: false):
                            self.syncVirtualMicVisibility()
                        }
                    } else {
                        self.syncVirtualMicVisibility()
                    }
                }
            }
        }
        bean.onLoss = { [weak self, weak bean] msg, reason in
            guard let self, let bean else { return }
            self.handleRecorderLoss(message: msg, reason: reason, from: bean)
        }
        bean.lost = { [weak self, weak bean] msg in
            guard let self, let bean else { return }
            self.handleRecorderLoss(message: msg, reason: .protocolError, from: bean)
        }
        bean.unbound = { [weak self] msg in self?.shutdown(noticeMessage: msg) }
        bean.pcm = { [weak self] pcm in
            guard let self, !self.closing else { return }
            if self.keepLive {
                if !self.keepLiveReady {
                    self.keepLiveReady = true
                    self.keepLiveStartedAt = uptime()
                    self.keepLiveLastActive = uptime()
                    self.display("极速热待命（\(self.keepLiveIdleLabel)）")
                    if self.prefs.showFloatingHud {
                        self.hint.show("极速模式已就绪 · 随时开口零延迟", color: .systemGreen, temporary: true)
                    }
                }
                guard self.keepLiveGateOpen else { return }
                if FieldCheck.active {
                    self.samples += pcm.count
                    for v in pcm { self.peak = max(self.peak, abs(Int(v))) }
                }
                self.output?.queue.push(pcm)
                return
            }
            guard self.gate.state == .active else { return }
            if FieldCheck.active {
                self.samples += pcm.count
                for v in pcm { self.peak = max(self.peak, abs(Int(v))) }
            }
            self.output?.queue.push(pcm)
        }
        link = bean
        bean.scan(timeout: scanTimeout, initialStatus: initialStatus)
        setTimer(interval: 0.15)
    }

    @objc private func selectDevice(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID { link?.connect(id) }
    }

    @objc private func bindDevice() {
        guard let bean = link, !armed, !bean.waitingButton, !bean.isExporting, !uploadingMinutes else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "将录音豆绑定到本机 Mac？"
        alert.informativeText = """
            目标设备固件 \(bean.firmware)，电量 \(bean.battery)。

            • 请确保录音头放在充电盒里（触点接通），并建议先在原手机 App 中解绑设备。
            • 点击「开始绑定」后，在 60 秒内按一下充电盒实体按键确认。
            • 若此前绑定在其他账号，按键确认后设备会自动清空旧录音文件。
            • 绑定密钥保存在本机 ~/Library/Application Support/BeanMic/binding.json（0600 权限），以后随时可解绑归还手机 App。
            """
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "开始绑定")
        guard alert.runModal() == .alertSecondButtonReturn, self.link === bean else { return }
        cleanupIssue = nil
        bean.startBind()
    }

    @objc private func unbindDevice() {
        guard let bean = link, bean.ready, !keepLive, !keepLiveStopping, job == nil,
            !bean.isExporting, !uploadingMinutes
        else { return }
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "解绑本机 Mac？"
        alert.informativeText = """
            将向录音豆发送解绑指令并清除本机保存的绑定密钥，随后断开蓝牙。
            如有未导出的会议录音，请先通过「会议录音」导出再解绑。
            """
        alert.addButton(withTitle: "取消")
        alert.addButton(withTitle: "确认解绑")
        guard alert.runModal() == .alertSecondButtonReturn, self.link === bean, bean.ready else { return }
        clearAutoReconnectState()
        sleepReconnectSnapshot = nil
        pendingOrphan = nil
        recentProblemDrop = nil
        if armed {
            output?.close()
            output = nil
            gate = TriggerGate()
            syncVirtualMicVisibility()
        }
        bean.unbindFromMac()
    }

    // MARK: - 待命与极速零延迟切换

    @objc private func toggleStandby() {
        if armed {
            disarmStandby()
        } else {
            armStandby(interactive: true)
        }
    }

    private func armStandby(interactive: Bool) {
        guard !catalogOnly, let bean = link, bean.ready, !armed, !bean.isExporting, !uploadingMinutes else {
            return
        }
        guard AudioInventory.driverInstalled else {
            let msg =
                AudioInventory.driverStatus == .installedNotLoaded
                ? "专用虚拟声卡已安装但尚未加载，请重启 Mac 或重新运行 BeanMic.pkg"
                : "专用虚拟声卡未安装，请运行 BeanMic.pkg 完成安装"
            if interactive { notice(msg) }
            else { display(msg) }
            return
        }
        if !FirmwareSupport.isAllowed(bean.firmware, allowUnverified: prefs.allowUnverifiedFirmware) {
            guard interactive else {
                display("未实测固件 \(bean.firmware)，请手动点击待命以实验性启用")
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = "实验性启用未实测固件 \(bean.firmware)？"
            alert.informativeText = """
                当前已实测兼容的固件版本：04.92 / 05.00。
                检测到设备固件为 \(bean.firmware)，仍可尝试沿用相同 BLE 协议启用实时收音，建议先用非重要短句测试收音与清理回读是否正常。
                """
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "实验性启用")
            guard alert.runModal() == .alertSecondButtonReturn, self.link === bean, bean.ready else { return }
            prefs.allowUnverifiedFirmware = true
            prefsStore.save(prefs)
        }
        guard let id = AudioInventory.ensureVirtualMicReady() else {
            syncVirtualMicVisibility()
            if interactive { notice("专用虚拟声卡唤醒较慢，请稍后再点一次「语音输入待命」") }
            else { display("专用虚拟声卡未能及时启用，未自动待命") }
            return
        }
        guard AudioInventory.safe(id) else {
            syncVirtualMicVisibility()
            if interactive { notice("请保持系统默认输入输出为原设备，仅在语音输入法中选专用声卡") }
            else { display("声卡设为系统默认设备，未自动待命") }
            return
        }
        guard AudioInventory.audience(id, scope: prefs.triggerScope) == .none else {
            syncVirtualMicVisibility()
            if interactive { notice("请先关闭麦克风设置预览并结束其他收音") }
            else { display("专用声卡正被占用，未自动待命") }
            return
        }
        cleanupIssue = nil
        cleanup = prefs.autoCleanup
        manualRevealVirtualMic = false
        lastReading = nil
        output = BeanOutput(id: id)
        gate = TriggerGate()
        setTimer(interval: 0.02)  // 20ms 高响应轮询
        if guided { _ = pad?.activate(options: [.activateAllWindows]) }
        display("按需待命")
        if prefs.showFloatingHud {
            hint.show("已待命 · 按语音输入快捷键即可收音", color: .labelColor, temporary: true)
        }
    }

    private func disarmStandby() {
        guard armed, !closing else { return }
        if keepLive {
            disArmAfterJob = true
            stopKeepLive(autoOff: false)
            return
        }
        if job != nil {
            disArmAfterJob = true
            stopJob(nil)
            return
        }
        finishDisarm()
    }

    private func finishDisarm() {
        disArmAfterJob = false
        keepLive = false
        keepLiveGateOpen = false
        keepLiveReady = false
        keepLiveStopping = false
        audible = false
        output?.close()
        output = nil
        gate = TriggerGate()
        setTimer(interval: 0.15)
        syncVirtualMicVisibility()
        hint.hide()
        if let link, link.ready {
            display("已暂停待命 · 可随时导出会议录音")
            link.refreshLibrary()
        } else {
            display("未连接")
        }
    }

    @objc private func toggleKeepLive() {
        guard !closing, !keepLiveStopping else { return }
        if keepLive {
            stopKeepLive(autoOff: false)
        } else {
            startKeepLive()
        }
    }

    private func startKeepLive() {
        guard let bean = link, bean.ready, job == nil, !bean.isExporting, !uploadingMinutes else { return }
        if !armed { armStandby(interactive: true) }
        guard armed, let output else { return }
        output.queue.setStartupSamples(960)  // 极速模式 20ms（1 帧）即吐声
        do { try output.start() } catch {
            notice("无法打开专用声卡，未进入极速模式")
            return
        }
        cleanupIssue = nil
        cleanup = prefs.autoCleanup
        keepLive = true
        keepLiveGateOpen = false
        keepLiveReady = false
        keepLiveStopping = false
        keepLiveStartedAt = uptime()
        keepLiveLastActive = keepLiveStartedAt
        audible = false
        samples = 0
        peak = 0
        gate = TriggerGate()
        setTimer(interval: 0.02)
        display("极速预热中…")

        let next = Dictation(cleanup: cleanup, knownBefore: bean.knownCleanLibrary)
        next.mayStart = { [weak self] in
            guard let self, self.keepLive, !self.closing, let id = self.output?.id else { return false }
            return AudioInventory.safe(id)
        }
        next.onFinish = { [weak self] result in self?.finished(result) }
        job = next
        bean.begin(next)
    }

    private func promoteToKeepLive(now: Instant) {
        guard let output else {
            stopJob(nil)
            return
        }
        keepLive = true
        keepLiveReady = true
        keepLiveGateOpen = false
        keepLiveStopping = false
        keepLiveStartedAt = job?.started ?? now
        keepLiveLastActive = now
        audible = false
        output.queue.clear()
        output.queue.setStartupSamples(960)  // 后续句 20ms（1 帧）即吐声
        gate = TriggerGate()  // 立刻归零，下一句 0ms 冷却即可零延迟开口
        display("极速热待命（\(keepLiveIdleLabel)）")
        if prefs.showFloatingHud { hint.hide() }
    }

    private func stopKeepLive(autoOff: Bool, customMessage: String? = nil) {
        guard keepLive, !keepLiveStopping else { return }
        keepLive = false
        keepLiveGateOpen = false
        keepLiveReady = false
        keepLiveStopping = true
        audible = false
        gate = TriggerGate()
        output?.close()
        let msg =
            customMessage
            ?? (autoOff
                ? "空闲 \(prefs.keepLiveIdleMinutes) 分钟，正在清理并退回省电待命…"
                : "正在退出极速热待命并清理…")
        display(msg)
        if let job {
            job.stop(uptime())
        } else {
            keepLiveStopping = false
            if disArmAfterJob { finishDisarm() } else { display("按需待命") }
        }
    }

    // MARK: - 会议录音导出与上传飞书妙记

    @objc private func refreshClips() {
        guard let bean = link, bean.ready, !keepLive, !keepLiveStopping, job == nil,
            !bean.isExporting, !uploadingMinutes
        else { return }
        bean.refreshLibrary()
    }

    @objc private func openExportFolder() {
        let dir = ExportStorage.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.open(dir)
    }

    @objc private func handleClip(_ item: NSMenuItem) {
        guard let clip = item.representedObject as? Clip,
            let bean = link, bean.ready, !keepLive, !keepLiveStopping, job == nil,
            !wifiExportActive, !bean.isExporting, !uploadingMinutes
        else { return }
        let wasArmed = armed
        if wasArmed {
            output?.close()
            output = nil
            gate = TriggerGate()
            setTimer(interval: 0.15)
        }
        NSApp.activate(ignoringOtherApps: true)
        let hasCLI = FeishuMinutesUploader.findLarkCLI() != nil
        let alert = NSAlert()
        alert.messageText = "会议录音：\(ExportStorage.clipLabel(clip))"
        alert.informativeText = """
            音频将无损封装为标准 OGG (Opus) 存入纯本地目录（不同步 iCloud）：
            \(ExportStorage.directory.path)

            • 导出完成后可直接点击「打开飞书妙记网页上传」拖入浏览器（免配置，支持所有飞书账号）；如本机已配置 lark-cli 也可勾选自动上传。
            • Wi-Fi 热点快传：速度快 10 倍以上，适合长会议（开启后会临时断开蓝牙并借用 Mac Wi-Fi 连入录音豆热点，传完自动切回蓝牙）。
            • 蓝牙导出：不切 Wi-Fi、不断蓝牙，适合 2 分钟以内短录音。
            """
        let wifiBox = NSButton(
            checkboxWithTitle: "使用 Wi-Fi 热点快传（推荐 2 分钟以上长会议）", target: nil, action: nil)
        wifiBox.state = clip.ms >= 120_000 ? .on : .off
        wifiBox.sizeToFit()

        let uploadBox = NSButton(
            checkboxWithTitle: hasCLI
                ? "导出后通过 lark-cli 自动创建飞书妙记（进阶）"
                : "仅导出本地 OGG（导出后可一键打开飞书妙记网页拖入）",
            target: nil, action: nil)
        uploadBox.state = hasCLI ? .on : .off
        uploadBox.isEnabled = hasCLI
        uploadBox.sizeToFit()

        let stack = NSStackView(views: [wifiBox, uploadBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: 46)
        alert.accessoryView = stack

        alert.addButton(withTitle: "开始导出")
        alert.addButton(withTitle: "直接删除这条录音")
        alert.addButton(withTitle: "取消")
        let choice = alert.runModal()
        guard self.link === bean, bean.ready else { return }
        if choice == .alertSecondButtonReturn {
            confirmDirectDelete(clip, on: bean, restoreArmed: wasArmed)
            return
        }
        guard choice == .alertFirstButtonReturn else {
            if wasArmed { armStandby(interactive: false) }
            return
        }
        let useWifi = wifiBox.state == .on
        let shouldUpload = hasCLI && uploadBox.state == .on

        if useWifi {
            startWifiExport(clip: clip, on: bean, shouldUpload: shouldUpload, restoreArmed: wasArmed)
            return
        }

        syncVirtualMicVisibility()
        exportProgress = "正在向录音豆请求音频…"
        display(exportProgress!)
        hint.show("正在通过蓝牙导出会议录音，请保持录音豆靠近 Mac", color: .systemBlue)

        bean.exportClip(
            clip,
            progress: { [weak self] msg in
                self?.exportProgress = msg
                self?.display(msg)
            },
            completion: { [weak self, weak bean] result in
                guard let self else { return }
                self.exportProgress = nil
                switch result {
                case .failure(let err):
                    self.hint.hide()
                    self.notice("会议录音导出失败（\(err)），设备原件未变动")
                    if wasArmed, self.link?.ready == true { self.armStandby(interactive: false) }
                case .success(let exported):
                    self.completeExportedClip(
                        exported, on: bean, shouldUpload: shouldUpload,
                        waitForNormalNetworkFrom: nil, restoreArmed: wasArmed)
                }
            }
        )
    }

    private func startWifiExport(
        clip: Clip, on bean: Recorder, shouldUpload: Bool, restoreArmed: Bool
    ) {
        guard let sessionKey = bean.currentSessionKey else {
            notice("缺少会话密钥，请重新连接录音豆")
            if restoreArmed, bean.ready { armStandby(interactive: false) }
            return
        }
        wifiReconnectWork?.cancel()
        wifiReconnectWork = nil
        wifiSessionToken += 1
        let token = wifiSessionToken
        wifiExportActive = true
        wifiRestoreArmed = restoreArmed
        wifiManualPrompted = false
        syncVirtualMicVisibility()
        bean.suppressDisconnectForWifi = true
        exportProgress = "正在开启录音豆 Wi-Fi 热点…"
        display(exportProgress!)
        hint.show("正在开启录音豆 Wi-Fi 热点…", color: .systemBlue)

        bean.openWifiSoftAp { [weak self, weak bean] result in
            guard let self, self.wifiExportActive, self.wifiSessionToken == token else { return }
            switch result {
            case .failure:
                self.recoverAfterWifi(
                    statusMessage: "开启录音豆 Wi-Fi 热点失败，可改用蓝牙导出",
                    showNotice: true,
                    reconnectDelay: 2.0,
                    restoreArmed: restoreArmed
                )
            case .success(let endpoint):
                self.activeWifiEndpoint = endpoint
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(endpoint.password, forType: .string)
                self.exportProgress = "热点启动中（\(endpoint.ssid)），约 8 秒后自动连接…"
                self.display(self.exportProgress!)
                self.hint.show(
                    "录音豆热点「\(endpoint.ssid)」正在启动（约 8 秒），稍后将自动连入…（密码已复制）",
                    color: .systemBlue
                )
                // 05.00 固件在 1A/05 后 2s 断开蓝牙并启动 35s 热点超时（t=2s→37s），约 6-10s 才发出广播。
                self.pollForSoftApJoin(
                    endpoint: endpoint, token: token, clip: clip, sessionKey: sessionKey, on: bean,
                    shouldUpload: shouldUpload, restoreArmed: restoreArmed)
                self.scheduleWifiAutoJoin(
                    endpoint: endpoint, token: token, attempt: 1, delays: [7.5, 3.5, 4.0])
            }
        }
    }

    private func scheduleWifiAutoJoin(
        endpoint: WifiEndpoint, token: Int, attempt: Int, delays: [TimeInterval]
    ) {
        guard attempt <= delays.count else { return }
        wifiAutoJoinWork?.cancel()
        let delay = delays[attempt - 1]
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.wifiExportActive, self.wifiSessionToken == token else { return }
            if WifiNetwork.isOnSoftApSubnet(deviceIP: endpoint.ip) { return }
            self.exportProgress = "正在自动连接热点「\(endpoint.ssid)」（\(attempt)/\(delays.count)）…"
            self.display(self.exportProgress!)
            WifiNetwork.tryAutoJoin(ssid: endpoint.ssid, password: endpoint.password) {
                [weak self] outcome in
                guard let self, self.wifiExportActive, self.wifiSessionToken == token else { return }
                if WifiNetwork.isOnSoftApSubnet(deviceIP: endpoint.ip) { return }
                switch outcome {
                case .joined:
                    self.exportProgress = "已加入热点「\(endpoint.ssid)」，等待分配 IP…"
                    self.display(self.exportProgress!)
                    self.hint.show("已自动连入录音豆热点，正在等待分配局域网 IP…", color: .systemBlue)
                case .notFound where attempt < delays.count:
                    self.exportProgress =
                        "热点仍在启动，即将重试自动连接（\(attempt + 1)/\(delays.count)）…"
                    self.display(self.exportProgress!)
                    self.scheduleWifiAutoJoin(
                        endpoint: endpoint, token: token, attempt: attempt + 1, delays: delays)
                case .notFound, .failed:
                    self.wifiManualPrompted = true
                    let rem = max(1, Int(ceil(self.wifiPollDeadline - uptime())))
                    self.exportProgress = "请手动连接 Wi-Fi：\(endpoint.ssid)（剩余 \(rem) 秒）"
                    self.display(self.exportProgress!)
                    self.hint.show(
                        "请立即在右上角 Wi-Fi 手动连接「\(endpoint.ssid)」（密码已复制，热点约 \(rem) 秒后自动关闭）",
                        color: .systemOrange
                    )
                }
            }
        }
        wifiAutoJoinWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func pollForSoftApJoin(
        endpoint: WifiEndpoint, token: Int, clip: Clip, sessionKey: Data, on bean: Recorder?,
        shouldUpload: Bool, restoreArmed: Bool
    ) {
        wifiPollTimer?.invalidate()
        // 匹配 05.00 固件 2s 延时 + 35s wifi_timeout_handler + 5s DHCP 余量，避免超时后让用户点击失效缓存热点。
        wifiPollDeadline = uptime() + 42
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self, weak bean] t in
            guard let self, self.wifiExportActive, self.wifiSessionToken == token else {
                t.invalidate()
                return
            }
            if WifiNetwork.isOnSoftApSubnet(deviceIP: endpoint.ip) {
                t.invalidate()
                self.wifiPollTimer = nil
                self.wifiAutoJoinWork?.cancel()
                self.wifiAutoJoinWork = nil
                self.exportProgress = "已连上热点，正在建立快传连接…"
                self.display(self.exportProgress!)
                self.hint.show("已连上录音豆热点，正在高速拉取录音…", color: .systemBlue)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self, weak bean] in
                    guard let self, self.wifiExportActive, self.wifiSessionToken == token else { return }
                    let transfer = WifiClipTransfer(
                        endpoint: endpoint,
                        clip: clip,
                        sessionKey: sessionKey,
                        progress: { [weak self] msg in
                            guard let self, self.wifiSessionToken == token else { return }
                            self.exportProgress = msg
                            self.display(msg)
                        },
                        completion: { [weak self, weak bean] res in
                            guard let self, self.wifiSessionToken == token else { return }
                            self.wifiTransfer = nil
                            switch res {
                            case .failure(let err):
                                self.recoverAfterWifi(
                                    statusMessage: err.localizedDescription,
                                    showNotice: true,
                                    reconnectDelay: 2.5,
                                    restoreArmed: restoreArmed
                                )
                            case .success(let exported):
                                bean?.closeWifiSoftAp()
                                bean?.suppressDisconnectForWifi = false
                                self.cleanupWifiState()
                                if self.link?.ready != true {
                                    self.detachZombieLinkForPostWifi()
                                }
                                self.completeExportedClip(
                                    exported, on: self.link, shouldUpload: shouldUpload,
                                    waitForNormalNetworkFrom: endpoint.ip, restoreArmed: restoreArmed,
                                    fromWifi: true)
                            }
                        }
                    )
                    self.wifiTransfer = transfer
                    transfer.start()
                }
                return
            }
            let remaining = self.wifiPollDeadline - uptime()
            if remaining <= 0 {
                t.invalidate()
                self.wifiPollTimer = nil
                self.recoverAfterWifi(
                    statusMessage: WifiExportError.subnetTimeout.localizedDescription,
                    showNotice: true,
                    reconnectDelay: 2.0,
                    restoreArmed: restoreArmed
                )
            } else if self.wifiManualPrompted {
                let rem = max(1, Int(ceil(remaining)))
                self.exportProgress = "请手动连接 Wi-Fi：\(endpoint.ssid)（剩余 \(rem) 秒）"
                self.display(self.exportProgress!)
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        wifiPollTimer = timer
    }

    @objc private func cancelWifiExport() {
        guard wifiExportActive else { return }
        recoverAfterWifi(
            statusMessage: "已取消 Wi-Fi 快传",
            showNotice: false,
            reconnectDelay: 2.0,
            restoreArmed: wifiRestoreArmed
        )
    }

    // 统一处理 Wi-Fi 快传取消、超时或失败后的状态回收：
    // 05.00 开启热点第 2 秒会主动断开 BLE；若此时蓝牙已断，必须清理僵尸连接并自动扫描重连，避免卡死。
    private func recoverAfterWifi(
        statusMessage: String, showNotice: Bool, reconnectDelay: TimeInterval, restoreArmed: Bool
    ) {
        wifiSessionToken += 1
        let ep = activeWifiEndpoint
        cleanupWifiState()
        if let ep {
            WifiNetwork.leaveSoftApIfNeeded(deviceIP: ep.ip)
        }
        if let bean = link, bean.ready {
            bean.closeWifiSoftAp()
            bean.suppressDisconnectForWifi = false
            if showNotice { notice(statusMessage) } else { display(statusMessage) }
            if restoreArmed { armStandby(interactive: false) }
            return
        }
        detachZombieLinkForPostWifi()
        let fullMsg =
            statusMessage.contains("重连")
            ? statusMessage : "\(statusMessage)，等待录音豆切回蓝牙并自动重连…"
        if showNotice { notice(fullMsg) } else { display(fullMsg) }
        schedulePostWifiReconnect(delay: reconnectDelay, restoreArmed: restoreArmed)
    }

    private func detachZombieLinkForPostWifi() {
        stopTimer()
        link?.disconnect()
        link = nil
        didInitialReady = false
    }

    private func schedulePostWifiReconnect(delay: TimeInterval, restoreArmed: Bool) {
        wifiReconnectWork?.cancel()
        pendingRestoreArmedAfterReconnect = restoreArmed
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.link == nil, !self.closing, !self.quitting, !self.uploadingMinutes
            else { return }
            self.wifiReconnectWork = nil
            // 扫描超时 50 秒，覆盖 05.00 固件最坏 35 秒热点超时后再恢复 BLE 广播的窗口。
            self.startScan(
                useSavedDevice: true, scanTimeout: 50,
                initialStatus: "等待录音豆切回蓝牙并自动重连…")
        }
        wifiReconnectWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func cleanupWifiState() {
        wifiAutoJoinWork?.cancel()
        wifiAutoJoinWork = nil
        wifiPollTimer?.invalidate()
        wifiPollTimer = nil
        wifiTransfer?.cancel()
        wifiTransfer = nil
        activeWifiEndpoint = nil
        wifiExportActive = false
        wifiManualPrompted = false
        exportProgress = nil
        hint.hide()
    }

    private func completeExportedClip(
        _ exported: ExportedClip, on bean: Recorder?, shouldUpload: Bool,
        waitForNormalNetworkFrom softApIP: String?, restoreArmed: Bool, fromWifi: Bool = false
    ) {
        do {
            let oggURL = try ExportStorage.saveOgg(exported.oggData, clip: exported.clip)
            let highlightNote =
                exported.highlightOffsetsMs.isEmpty
                ? ""
                : "（含 \(exported.highlightOffsetsMs.count) 处双击重点）"
            guard shouldUpload else {
                hint.hide()
                presentLocalExportDoneAlert(
                    oggURL: oggURL,
                    clip: exported.clip,
                    highlightNote: highlightNote,
                    on: bean,
                    fromWifi: fromWifi,
                    restoreArmed: restoreArmed
                )
                return
            }
            uploadingMinutes = true
            let runUpload = { [weak self, weak bean] in
                guard let self else { return }
                self.exportProgress = "音频已导出，正在上传飞书妙记…"
                self.display(self.exportProgress!)
                self.hint.show("音频已保存，正在上传生成飞书妙记…", color: .systemBlue)
                FeishuMinutesUploader.upload(
                    oggFile: oggURL,
                    progress: { [weak self] step in
                        self?.exportProgress = step
                        self?.display(step)
                    },
                    completion: { [weak self, weak bean] uploadResult in
                        guard let self else { return }
                        self.uploadingMinutes = false
                        self.exportProgress = nil
                        self.hint.hide()
                        switch uploadResult {
                        case .failure(let err):
                            self.display("上传失败，本地 OGG 已保存")
                            NSApp.activate(ignoringOtherApps: true)
                            let failAlert = NSAlert()
                            failAlert.messageText = "自动上传飞书妙记失败（本地音频已保存）"
                            failAlert.informativeText =
                                "\(err.localizedDescription)\n\n音频已完整保存在：\n\(oggURL.path)\n\n可直接点「打开飞书妙记网页上传」，把访达选中的文件拖入浏览器即可。"
                            failAlert.addButton(withTitle: "打开飞书妙记网页上传")
                            failAlert.addButton(withTitle: "在访达中显示")
                            failAlert.addButton(withTitle: "关闭")
                            let resp = failAlert.runModal()
                            if resp == .alertFirstButtonReturn {
                                NSWorkspace.shared.open(Self.feishuMinutesHomeURL)
                                NSWorkspace.shared.activateFileViewerSelecting([oggURL])
                            } else if resp == .alertSecondButtonReturn {
                                NSWorkspace.shared.activateFileViewerSelecting([oggURL])
                            }
                        case .success(let res):
                            let localRemoved = ExportStorage.removeLocalFile(at: oggURL)
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(res.minuteURL, forType: .string)
                            self.display("已上传飞书妙记\(highlightNote) · 链接已复制")
                            NSApp.activate(ignoringOtherApps: true)
                            let okAlert = NSAlert()
                            okAlert.messageText = "飞书妙记已创建\(highlightNote)"
                            let localNote =
                                localRemoved
                                ? "本机临时音频文件已自动清理。"
                                : "本机临时文件未能自动删除：\n\(oggURL.path)"
                            okAlert.informativeText = """
                                妙记链接（已复制到剪贴板）：
                                \(res.minuteURL)

                                \(localNote)
                                妙记正在飞书云端异步转写，打开链接即可查看进度。
                                """
                            okAlert.addButton(withTitle: "在浏览器打开妙记")
                            okAlert.addButton(withTitle: "完成")
                            if okAlert.runModal() == .alertFirstButtonReturn,
                                let linkURL = URL(string: res.minuteURL)
                            {
                                NSWorkspace.shared.open(linkURL)
                            }
                            if let bean, self.link === bean, bean.ready {
                                self.askDeleteExportedClip(exported.clip, on: bean)
                            }
                        }
                        if restoreArmed, self.link?.ready == true {
                            self.armStandby(interactive: false)
                        } else if fromWifi && self.link == nil {
                            self.schedulePostWifiReconnect(delay: 1.5, restoreArmed: restoreArmed)
                        }
                    }
                )
            }

            if let softApIP, !WifiNetwork.hasNormalNetwork(excludingSoftApIP: softApIP) {
                exportProgress = "快传完成，等待 Mac 切回正常网络后上传妙记…"
                display(exportProgress!)
                hint.show("快传完成，等待 Mac 切回正常网络后自动上传飞书妙记…", color: .systemBlue)
                let deadline = uptime() + 45
                let forceLeaveAt = uptime() + 4
                var forcedLeave = false
                let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] t in
                    guard let self else {
                        t.invalidate()
                        return
                    }
                    if WifiNetwork.hasNormalNetwork(excludingSoftApIP: softApIP) {
                        t.invalidate()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { runUpload() }
                    } else if !forcedLeave && uptime() >= forceLeaveAt {
                        forcedLeave = true
                        WifiNetwork.leaveSoftApIfNeeded(deviceIP: softApIP)
                    } else if uptime() >= deadline {
                        t.invalidate()
                        self.uploadingMinutes = false
                        self.exportProgress = nil
                        self.hint.hide()
                        self.presentLocalExportDoneAlert(
                            oggURL: oggURL,
                            clip: exported.clip,
                            highlightNote: highlightNote,
                            on: bean,
                            fromWifi: fromWifi,
                            restoreArmed: restoreArmed,
                            extraNote: "未检测到 Mac 切回正常网络，已跳过自动上传；联网后点击下方按钮拖入飞书妙记即可。"
                        )
                    }
                }
                RunLoop.main.add(timer, forMode: .common)
            } else {
                runUpload()
            }
        } catch {
            hint.hide()
            notice("保存本地 OGG 失败：\(error.localizedDescription)")
            if restoreArmed, self.link?.ready == true {
                armStandby(interactive: false)
            } else if fromWifi && self.link == nil {
                schedulePostWifiReconnect(delay: 2.0, restoreArmed: restoreArmed)
            }
        }
    }

    private func presentLocalExportDoneAlert(
        oggURL: URL, clip: Clip, highlightNote: String, on bean: Recorder?,
        fromWifi: Bool, restoreArmed: Bool, extraNote: String? = nil
    ) {
        let statusLine =
            fromWifi && self.link == nil
            ? "已导出 OGG\(highlightNote)，正在自动重连蓝牙…"
            : "已导出 OGG\(highlightNote)：\(oggURL.lastPathComponent)"
        display(statusLine)
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "会议录音已导出到本地\(highlightNote)"
        let prefix = extraNote.map { "\($0)\n\n" } ?? ""
        alert.informativeText = """
            \(prefix)文件位置：
            \(oggURL.path)

            点击「打开飞书妙记网页上传」会同时打开浏览器并高亮选中此文件，直接拖入页面即可生成妙记（免配置，支持所有飞书账号）。
            """
        alert.addButton(withTitle: "打开飞书妙记网页上传")
        alert.addButton(withTitle: "在访达中显示")
        alert.addButton(withTitle: "完成")
        let choice = alert.runModal()
        if choice == .alertFirstButtonReturn {
            NSWorkspace.shared.open(Self.feishuMinutesHomeURL)
            NSWorkspace.shared.activateFileViewerSelecting([oggURL])
        } else if choice == .alertSecondButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([oggURL])
        }
        if let bean, self.link === bean, bean.ready {
            askDeleteExportedClip(clip, on: bean)
            if restoreArmed, self.link?.ready == true { armStandby(interactive: false) }
        } else if fromWifi && self.link == nil {
            schedulePostWifiReconnect(delay: 2.5, restoreArmed: restoreArmed)
        }
    }

    private func confirmDirectDelete(_ clip: Clip, on bean: Recorder, restoreArmed: Bool) {
        NSApp.activate(ignoringOtherApps: true)
        let confirm = NSAlert()
        confirm.messageText = "确认直接永久删除这条录音？"
        confirm.informativeText = """
            录音：\(ExportStorage.clipLabel(clip))
            尚未导出备份，删除后无法恢复。删除后会自动回读设备目录确认。
            """
        confirm.addButton(withTitle: "取消")
        confirm.addButton(withTitle: "永久删除")
        guard confirm.runModal() == .alertSecondButtonReturn, self.link === bean, bean.ready else {
            if restoreArmed, self.link?.ready == true { armStandby(interactive: false) }
            return
        }
        bean.deleteClip(clip) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success:
                self.display("已核对并删除该条设备录音")
            case .failure:
                self.notice("删除或回读目录未确认，请先刷新列表核对")
            }
            if restoreArmed, self.link?.ready == true { self.armStandby(interactive: false) }
        }
    }

    @objc private func clearAllClips() {
        guard let bean = link, bean.ready, !bean.deviceClips.isEmpty, !keepLive, !keepLiveStopping,
            job == nil, !bean.isExporting, !uploadingMinutes
        else { return }
        let clips = bean.deviceClips
        let wasArmed = armed
        if wasArmed {
            output?.close()
            output = nil
            gate = TriggerGate()
            setTimer(interval: 0.15)
        }
        let totalSec = clips.reduce(0) { $0 + max(1, Int(($1.ms + 500) / 1000)) }
        let totalMin = totalSec / 60
        let remSec = totalSec % 60
        let totalLabel = totalMin > 0 ? "\(totalMin)分\(remSec)秒" : "\(remSec)秒"
        NSApp.activate(ignoringOtherApps: true)
        let confirm = NSAlert()
        confirm.messageText = "确认清空录音豆上的全部 \(clips.count) 条录音？"
        confirm.informativeText = """
            将永久删除设备上全部 \(clips.count) 条已结束录音（总时长约 \(totalLabel)），删除后无法恢复。
            删除完毕后会自动回读目录确认已清零。
            """
        confirm.addButton(withTitle: "取消")
        confirm.addButton(withTitle: "全部永久删除")
        guard confirm.runModal() == .alertSecondButtonReturn, self.link === bean, bean.ready else {
            if wasArmed, self.link?.ready == true { armStandby(interactive: false) }
            return
        }
        bean.deleteClips(clips) { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let count):
                self.display("已核对并清空全部 \(count) 条设备录音")
            case .failure:
                self.notice("批量删除或回读目录未确认，请刷新列表核对")
            }
            if wasArmed, self.link?.ready == true { self.armStandby(interactive: false) }
        }
    }

    private func askDeleteExportedClip(_ clip: Clip, on bean: Recorder) {
        NSApp.activate(ignoringOtherApps: true)
        let confirm = NSAlert()
        confirm.messageText = "是否从录音豆删除这条已导出录音？"
        confirm.informativeText = """
            录音：\(ExportStorage.clipLabel(clip))
            本地备份已保存完毕。删除后不可恢复；如需保险，可保留在录音豆上。
            """
        confirm.addButton(withTitle: "保留在录音豆上")
        confirm.addButton(withTitle: "删除并回读核对")
        guard confirm.runModal() == .alertSecondButtonReturn, self.link === bean, bean.ready else { return }
        bean.deleteClip(clip) { [weak self] result in
            switch result {
            case .success:
                self?.display("已核对并删除该条录音")
            case .failure:
                self?.notice("删除或回读目录未确认，请先刷新列表核对")
            }
        }
    }

    // MARK: - 通道检查

    @objc private func probe() {
        guard link == nil, !armed, AudioInventory.driverInstalled else { return }
        guard let target = AudioInventory.ensureVirtualMicReady() else {
            syncVirtualMicVisibility()
            notice("专用虚拟声卡唤醒较慢，请稍后再试")
            return
        }
        guard AudioInventory.safe(target) else {
            syncVirtualMicVisibility()
            notice("请保留原系统输入输出，仅在语音输入法中选择专用声卡")
            return
        }
        routeProbeUntil = uptime() + 25
        display("等待语音输入法打开专用声卡…")
        hint.show("请按你的语音输入快捷键测试通道，再按一次结束", color: .labelColor)
        setTimer(interval: 0.02)
    }

    @objc private func cancelProbe() {
        routeProbeUntil = 0
        stopTimer()
        syncVirtualMicVisibility()
        hint.hide()
        display("未连接")
    }

    // MARK: - 轮询与核心状态流转

    private func setTimer(interval: TimeInterval) {
        if ticker != nil && abs(tickerInterval - interval) < 0.001 { return }
        ticker?.invalidate()
        tickerInterval = interval
        let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        ticker = t
    }

    private func stopTimer() {
        ticker?.invalidate()
        ticker = nil
        tickerInterval = 0
    }

    private func actOnDemand(_ action: TriggerGate.Action, now: Instant) {
        switch action {
        case .none: break
        case .start:
            guard let bean = link, bean.ready, let output, job == nil else {
                shutdown(error: "连接不可用")
                return
            }
            output.queue.setStartupSamples(1920)  // 40ms（2 帧）启动缓冲
            do { try output.start() } catch {
                shutdown(error: "无法打开专用声卡，未启动录音豆")
                return
            }
            cleanup = prefs.autoCleanup
            samples = 0
            peak = 0
            let next = Dictation(cleanup: cleanup, knownBefore: bean.knownCleanLibrary)
            next.mayStart = { [weak self] in
                guard let self, self.gate.state == .active, !self.closing, let id = self.output?.id else {
                    return false
                }
                return self.allowedFocus() && AudioInventory.safe(id)
                    && AudioInventory.audience(id, scope: self.prefs.triggerScope) == .active
            }
            next.onFinish = { [weak self] result in self?.finished(result) }
            job = next
            display("正在准备收音…")
            if prefs.showFloatingHud { hint.show("正在准备录音豆…", color: .labelColor) }
            bean.begin(next)
        case .stop:
            if prefs.autoKeepLiveAfterSpeech, !guided, !closing, !disArmAfterJob,
                let job, job.stage == .streaming, job.receivedAudio
            {
                promoteToKeepLive(now: now)
            } else {
                stopJob(nil)
            }
        }
    }

    private func actKeepLive(_ action: TriggerGate.Action, now: Instant) {
        guard let output else { return }
        switch action {
        case .none: break
        case .start:
            output.queue.clear()
            keepLiveGateOpen = true
            keepLiveLastActive = now
            audible = true
            display("极速收音中")
            playReadyCue()
            if prefs.showFloatingHud { hint.show("极速收音中", color: .systemGreen) }
        case .stop:
            keepLiveGateOpen = false
            audible = false
            output.queue.clear()
            gate = TriggerGate()  // 立刻归零，下一句 0ms 冷却即可再次开口
            keepLiveLastActive = now
            display("极速热待命（\(keepLiveIdleLabel)）")
            if prefs.showFloatingHud { hint.hide() }
            if guided {
                disArmAfterJob = true
                stopKeepLive(autoOff: false)
            }
        }
    }

    private func tick() {
        let now = uptime()
        if routeProbeUntil > 0 {
            guard let id = AudioInventory.target, AudioInventory.safe(id), now < routeProbeUntil else {
                cancelProbe()
                notice("通道尚未确认，请检查语音输入法的麦克风选择")
                return
            }
            if AudioInventory.audience(id, scope: prefs.triggerScope) == .active {
                cancelProbe()
                display("已确认语音输入法接入专用声卡")
                hint.show("通道已确认 · 请再按快捷键结束", color: .systemGreen, temporary: true)
            }
            return
        }

        link?.tick(now)
        guard let output, armed else { return }
        if let until = releasingAt, now >= until {
            shutdown(error: "设备未确认收尾，请检查录音状态")
            return
        }
        guard !closing, !keepLiveStopping else { return }

        if guided && pad?.isTerminated != false {
            deactivate("测试框已关闭")
            return
        }
        if !AudioInventory.safe(output.id) {
            deactivate("声卡已移除或成为系统默认设备")
            return
        }

        // 极速零延迟 / 智能热待命模式：音频流常开，仅控制内存闸门
        if keepLive {
            let idleLimit = TimeInterval(prefs.keepLiveIdleMinutes * 60)
            if prefs.keepLiveIdleMinutes > 0 && keepLiveReady && !keepLiveGateOpen
                && (now - keepLiveLastActive >= idleLimit)
            {
                stopKeepLive(autoOff: true)
                return
            }
            if keepLiveReady && !keepLiveGateOpen && (now - keepLiveLastActive >= 5)
                && (now - keepLiveStartedAt >= Self.keepLiveMaxContinuousDuration)
            {
                stopKeepLive(autoOff: true, customMessage: "连续热待命满 90 分钟，自动清理临时文件并回到待命…")
                return
            }
            guard keepLiveReady else { return }
            let reading = AudioInventory.audience(output.id, scope: prefs.triggerScope)
            if reading == .conflict {
                if keepLiveGateOpen { actKeepLive(.stop, now: now) }
                return
            }
            let allowed = allowedFocus()
            if lastReading != reading {
                FieldCheck.report("专用声卡  \(reading)  允许触发  \(allowed)  极速")
                lastReading = reading
            }
            actKeepLive(gate.poll(typelessReading: reading == .active, allowed: allowed, now: now), now: now)
            return
        }

        // 按需模式：检测到语音输入法开麦再启停设备
        if gate.state == .active, let job, job.stage == .pausing {
            gate.finish()
            output.close()
            audible = false
            display("停止收音，正在确认设备状态…")
            if prefs.showFloatingHud { hint.show("正在检查录音豆…", color: .systemOrange) }
            return
        }
        guard gate.state != .finishing else { return }
        let reading = AudioInventory.audience(output.id, scope: prefs.triggerScope)
        if reading == .conflict {
            deactivate("其他未允许的应用占用专用声卡")
            return
        }
        let allowed = allowedFocus()
        if lastReading != reading {
            FieldCheck.report("专用声卡  \(reading)  允许触发  \(allowed)")
            lastReading = reading
        }
        actOnDemand(gate.poll(typelessReading: reading == .active, allowed: allowed, now: now), now: now)
        if gate.state == .active, !audible, output.queue.hasRendered {
            audible = true
            display("实时收音中")
            playReadyCue()
            if prefs.showFloatingHud { hint.show("可以说话", color: .systemGreen) }
        }
    }

    private func stopJob(_ reason: String?) {
        gate.finish()
        audible = false
        output?.close()
        display("正在清理本次录音…")
        if prefs.showFloatingHud { hint.show("正在结束录音…", color: .labelColor) }
        job?.stop(uptime(), reason: reason)
    }

    private func finished(_ result: Finish) {
        FieldCheck.report("实时解码 \(samples) 样本，峰值 \(peak)，缺帧 \(link?.gaps ?? 0)")
        let now = uptime()
        let wasKeepLive = keepLive || keepLiveStopping
        let wasArmed = armed
        let finishedFileId = job?.file
        keepLive = false
        keepLiveGateOpen = false
        keepLiveReady = false
        keepLiveStopping = false
        audible = false
        output?.close()
        link?.releaseJob()
        job = nil
        gate = TriggerGate()

        var msg: String
        switch result {
        case .cancelled:
            msg = "按需待命"
        case .kept:
            link?.markSnapshotDirty()
            msg =
                link?.authState == .authenticated
                ? "按需待命（上次录音已保留在设备）" : "录音已保留 · 回连飞书可能同步"
            cleanupIssue = nil
        case .cleaned:
            msg = wasKeepLive ? "已退出极速模式并清理 · 回到按需待命" : "按需待命"
            cleanupIssue = nil
        case .problem(let why):
            // 带着录音豆离开时，往往会先触发 2s 音频流超时并进入停录超时，随后蓝牙才彻底断开；
            // 提前记下本次 fileId 与断连前模式，确保紧接着蓝牙断开后自动重连能准确收尾并恢复。
            if let fileId = finishedFileId {
                pendingOrphan = OrphanedRecording(
                    deviceId: link?.lastConnectedDeviceID ?? link?.savedDeviceID,
                    fileId: fileId,
                    allowCleanup: cleanup,
                    wasKeepLive: wasKeepLive,
                    disconnectedAt: now
                )
            }
            recentProblemDrop = (at: now, wasArmed: wasArmed, wasKeepLive: wasKeepLive)
            link?.markSnapshotDirty()
            cleanupIssue = why
            if closing || link?.ready != true {
                shutdown(error: why)
                return
            }
            output = nil
            disArmAfterJob = false
            setTimer(interval: 0.15)
            let orphanForInPlace = activePendingOrphan(now: now)
            pendingRestoreArmedAfterInPlaceRecovery = wasArmed && orphanForInPlace != nil
            syncVirtualMicVisibility()
            link?.orphanToRecover = orphanForInPlace
            link?.refreshLibrary()
            if !pendingRestoreArmedAfterInPlaceRecovery {
                notice(why, alwaysHud: true)
            } else {
                display("正在核对并自动清理残留录音…")
            }
            return
        }

        if closing {
            shutdown(error: cleanupIssue)
            return
        }
        if disArmAfterJob || guided {
            finishDisarm()
            return
        }
        display(msg)
        if prefs.showFloatingHud {
            hint.show(
                result == .cleaned ? "已核对并清理本次设备录音" : msg,
                color: result == .kept ? .systemOrange : .labelColor,
                temporary: true
            )
        }
    }

    private func deactivate(_ reason: String? = nil) {
        guard !closing else { return }
        if let reason { cleanupIssue = reason }
        guard job != nil else {
            shutdown(error: reason)
            return
        }
        closing = true
        releasingAt = uptime() + 12
        if keepLive {
            stopKeepLive(autoOff: false)
        } else {
            stopJob(reason)
        }
    }

    private func handleRecorderLoss(message: String, reason: RecorderLossReason, from bean: Recorder) {
        guard self.link === bean else { return }
        let now = uptime()
        let devId = bean.lastConnectedDeviceID ?? bean.savedDeviceID
        if let fileId = job?.file {
            pendingOrphan = OrphanedRecording(
                deviceId: devId,
                fileId: fileId,
                allowCleanup: cleanup,
                wasKeepLive: keepLive || keepLiveStopping,
                disconnectedAt: now
            )
        }

        // 后台自动重连扫描阶段：未发现设备或闪断时静默按退避重试，遇到外部会议录音或蓝牙不可用则立刻停止。
        if autoReconnectScanning, let ctx = autoReconnect {
            switch reason {
            case .scanTimeout, .connectFailed, .bluetoothDropped:
                shutdown(preserveAutoReconnect: true, silent: true)
                if !isSystemSleeping {
                    scheduleNextAutoReconnect(ctx)
                }
                return
            case .externalRecording:
                pendingOrphan = nil
                clearAutoReconnectState()
                shutdown(error: message)
                return
            case .bluetoothUnavailable, .protocolError:
                clearAutoReconnectState()
                shutdown(error: message)
                return
            }
        }

        if reason == .externalRecording {
            pendingOrphan = nil
            clearAutoReconnectState()
            shutdown(error: message)
            return
        }

        let recentDrop = recentProblemDrop.flatMap { (now - $0.at <= 20) ? $0 : nil }
        let shouldAutoReconnect =
            !isSmoke && !FieldCheck.active && !closing && !quitting && !wifiExportActive
            && reason == .bluetoothDropped
            && (didInitialReady || job != nil || keepLive || recentDrop != nil)

        if shouldAutoReconnect {
            let ctx = AutoReconnectContext(
                deviceId: devId,
                disconnectedAt: now,
                retryStartedAt: now,
                restoreArmed: armed || (recentDrop?.wasArmed ?? false) || prefs.autoArmOnConnect,
                reasonLabel: "蓝牙断开"
            )
            recentProblemDrop = nil
            if isSystemSleeping {
                if sleepReconnectSnapshot == nil { sleepReconnectSnapshot = ctx }
                shutdown(preserveAutoReconnect: false, silent: true)
                return
            }
            shutdown(preserveAutoReconnect: false, silent: true)
            let waitMsg =
                activePendingOrphan(now: now) != nil
                ? "蓝牙已断开，回来后将自动重连并清理残留录音"
                : "蓝牙已断开，回来后将自动重连"
            display(waitMsg)
            if prefs.showFloatingHud {
                hint.show(waitMsg, color: .systemOrange, temporary: true)
            }
            startAutoReconnect(ctx, initialDelay: 3.0)
            return
        }

        shutdown(error: message)
    }

    private func shutdown(
        error: String? = nil,
        noticeMessage: String? = nil,
        preserveAutoReconnect: Bool = false,
        silent: Bool = false
    ) {
        stopTimer()
        wifiSessionToken += 1
        wifiReconnectWork?.cancel()
        wifiReconnectWork = nil
        wifiRestoreArmed = false
        pendingRestoreArmedAfterReconnect = false
        pendingRestoreArmedAfterInPlaceRecovery = false
        if !preserveAutoReconnect {
            clearAutoReconnectState()
        } else {
            autoReconnectScanning = false
        }
        cleanupWifiState()
        routeProbeUntil = 0
        manualRevealVirtualMic = false
        link?.disconnect()
        link = nil
        output?.close()
        output = nil
        job = nil
        keepLive = false
        keepLiveGateOpen = false
        keepLiveReady = false
        keepLiveStopping = false
        disArmAfterJob = false
        audible = false
        closing = false
        releasingAt = nil
        exportProgress = nil
        didInitialReady = false
        gate = TriggerGate()
        syncVirtualMicVisibility()
        hint.hide()
        if silent {
            cleanupIssue = nil
        } else if let error {
            cleanupIssue = error
            notice(error, alwaysHud: true)
        } else if let noticeMessage {
            cleanupIssue = nil
            display(noticeMessage)
            hint.show(noticeMessage, color: .systemGreen, temporary: true)
        } else {
            cleanupIssue = nil
            display("未连接")
        }
        if quitting {
            DispatchQueue.main.async { NSApp.reply(toApplicationShouldTerminate: true) }
        }
    }

    @objc private func emergency() {
        if keepLive {
            stopKeepLive(autoOff: false)
        } else {
            deactivate("已请求紧急停止，请核对设备状态")
        }
    }

    @objc private func releaseDevice() {
        if cleanupIssue != nil, job == nil, link?.authState != .authenticated {
            let alert = NSAlert()
            alert.messageText = "确认释放录音豆？"
            alert.informativeText = "可能仍有录音保存在设备上。若设备仍绑定手机飞书，重连后可能自动同步，请先确认录音状态。"
            alert.addButton(withTitle: "保持连接")
            alert.addButton(withTitle: "释放蓝牙")
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        clearAutoReconnectState()
        sleepReconnectSnapshot = nil
        deactivate()
    }

    @objc private func sleeping() {
        isSystemSleeping = true
        if let existing = autoReconnect {
            if sleepReconnectSnapshot == nil { sleepReconnectSnapshot = existing }
            clearAutoReconnectState()
            if link != nil { shutdown(preserveAutoReconnect: false, silent: true) }
            return
        }
        if let currentLink = link {
            if sleepReconnectSnapshot == nil && (didInitialReady || job != nil || keepLive) {
                let now = uptime()
                sleepReconnectSnapshot = AutoReconnectContext(
                    deviceId: currentLink.lastConnectedDeviceID ?? currentLink.savedDeviceID,
                    disconnectedAt: now,
                    retryStartedAt: now,
                    restoreArmed: armed || prefs.autoArmOnConnect,
                    reasonLabel: "系统休眠"
                )
            }
            deactivate("系统休眠，已自动收尾并断开")
        } else if routeProbeUntil > 0 {
            cancelProbe()
        }
    }

    @objc private func wokeUp() {
        isSystemSleeping = false
        guard !isSmoke, !FieldCheck.active, !quitting else { return }
        guard let snap = sleepReconnectSnapshot else { return }
        sleepReconnectSnapshot = nil
        let ctx = AutoReconnectContext(
            deviceId: snap.deviceId,
            disconnectedAt: snap.disconnectedAt,
            retryStartedAt: uptime(),
            restoreArmed: snap.restoreArmed,
            reasonLabel: snap.reasonLabel
        )
        display("系统已唤醒，即将自动重连录音豆…")
        startAutoReconnect(ctx, initialDelay: 2.0)
    }

    @objc private func quit() {
        clearAutoReconnectState()
        sleepReconnectSnapshot = nil
        NSApp.terminate(nil)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if job != nil {
            quitting = true
            deactivate()
            return .terminateLater
        }
        shutdown()
        return .terminateNow
    }
}
