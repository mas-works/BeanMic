import AppKit
import CoreAudio

if CommandLine.arguments.contains("--check-driver") {
    exit(AudioInventory.driverInstalled ? 0 : 1)
} else if CommandLine.arguments.contains("--check") {
    print("系统输入    " + AudioInventory.label(kAudioHardwarePropertyDefaultInputDevice))
    print("系统输出    " + AudioInventory.label(kAudioHardwarePropertyDefaultOutputDevice))
    print(
        "Typeless    "
            + (NSRunningApplication.runningApplications(withBundleIdentifier: AudioInventory.appID).isEmpty
                ? "未运行" : "已运行"))
    switch AudioInventory.driverStatus {
    case .ready:
        print("专用声卡    已就绪")
        if let id = AudioInventory.target {
            print("专用声卡是否正在被读取    " + (AudioInventory.audience(id) == .active ? "是" : "否"))
        }
    case .conflict:
        print("专用声卡    请检查系统默认输入输出")
    case .hidden:
        print("专用声卡    已自动隐藏（待命时自动开启）")
    case .installedNotLoaded:
        print("专用声卡    驱动文件已存在，但系统音频服务尚未加载（请重载音频服务或重启 Mac）")
    case .missing:
        print("专用声卡    未安装")
    }
    print("只读检查完成，未启动蓝牙、音频流或快捷键监听。")
} else {
    let delegate = BeanMenu()
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    app.run()
}
