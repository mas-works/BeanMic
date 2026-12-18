import AppKit
import CoreAudio

if CommandLine.arguments.contains("--check") {
    print("系统输入    " + AudioInventory.label(kAudioHardwarePropertyDefaultInputDevice))
    print("系统输出    " + AudioInventory.label(kAudioHardwarePropertyDefaultOutputDevice))
    print(
        "Typeless    "
            + (NSRunningApplication.runningApplications(withBundleIdentifier: AudioInventory.appID).isEmpty
                ? "未运行" : "已运行"))
    if let id = AudioInventory.target {
        print("专用声卡    " + (AudioInventory.safe(id) ? "已就绪" : "请检查系统默认输入输出"))
        print("专用声卡是否正在被读取    " + (AudioInventory.audience(id) == .active ? "是" : "否"))
    } else if AudioInventory.driverInstalled {
        print("专用声卡    已自动隐藏（待命时自动开启）")
    } else {
        print("专用声卡    未安装或未加载")
    }
    print("只读检查完成，未启动蓝牙、音频流或快捷键监听。")
} else {
    let delegate = BeanMenu()
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    app.run()
}
