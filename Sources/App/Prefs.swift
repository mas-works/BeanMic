import Foundation

// 本地偏好设置，保存在 ~/Library/Application Support/BeanMic/prefs.json。
// 仅在用户主动切换菜单勾选项时写入，不在冷启动或只读检查时写盘。
enum FirmwareSupport {
    static let verifiedVersions: Set<String> = ["04.92", "05.00", "5.00"]

    static func isVerified(_ firmware: String) -> Bool {
        verifiedVersions.contains(firmware.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func isAllowed(_ firmware: String, allowUnverified: Bool) -> Bool {
        let trimmed = firmware.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return isVerified(trimmed) || allowUnverified
    }
}

enum TriggerScope: String, Codable, Equatable {
    case anyApp = "any_app"
    case typelessAndDoubao = "typeless_and_doubao"
    case typelessOnly = "typeless_only"

    var label: String {
        switch self {
        case .anyApp: return "任意自选此声卡的应用（推荐）"
        case .typelessAndDoubao: return "仅 Typeless 与豆包输入法"
        case .typelessOnly: return "仅 Typeless"
        }
    }
}

struct AppPrefs: Codable, Equatable {
    var triggerScope: TriggerScope = .anyApp
    var autoCleanup: Bool = true
    var autoArmOnConnect: Bool = true
    var autoKeepLiveAfterSpeech: Bool = true
    var keepLiveIdleMinutes: Int = 20  // 0 表示不自动休眠，仅手动关闭
    var keepLiveIdleAutoOff: Bool = true  // 兼容旧版配置字段
    var playReadySound: Bool = false
    var showFloatingHud: Bool = false
    var autoHideVirtualMic: Bool = true
    var allowUnverifiedFirmware: Bool = false

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        triggerScope = try c.decodeIfPresent(TriggerScope.self, forKey: .triggerScope) ?? .anyApp
        autoCleanup = try c.decodeIfPresent(Bool.self, forKey: .autoCleanup) ?? true
        autoArmOnConnect = try c.decodeIfPresent(Bool.self, forKey: .autoArmOnConnect) ?? true
        autoKeepLiveAfterSpeech =
            try c.decodeIfPresent(Bool.self, forKey: .autoKeepLiveAfterSpeech) ?? true
        let legacyAutoOff = try c.decodeIfPresent(Bool.self, forKey: .keepLiveIdleAutoOff) ?? true
        if let mins = try c.decodeIfPresent(Int.self, forKey: .keepLiveIdleMinutes) {
            keepLiveIdleMinutes = max(0, mins)
        } else {
            keepLiveIdleMinutes = legacyAutoOff ? 20 : 0
        }
        keepLiveIdleAutoOff = keepLiveIdleMinutes > 0
        playReadySound = try c.decodeIfPresent(Bool.self, forKey: .playReadySound) ?? false
        showFloatingHud = try c.decodeIfPresent(Bool.self, forKey: .showFloatingHud) ?? false
        autoHideVirtualMic = try c.decodeIfPresent(Bool.self, forKey: .autoHideVirtualMic) ?? true
        allowUnverifiedFirmware = try c.decodeIfPresent(Bool.self, forKey: .allowUnverifiedFirmware) ?? false
    }
}

final class PrefsStore {
    let url: URL

    init(url: URL = PrefsStore.defaultURL) {
        self.url = url
    }

    static var defaultURL: URL {
        let base =
            FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("BeanMic", isDirectory: true)
            .appendingPathComponent("prefs.json")
    }

    func load() -> AppPrefs {
        guard let data = try? Data(contentsOf: url),
            let decoded = try? JSONDecoder().decode(AppPrefs.self, from: data)
        else { return AppPrefs() }
        return decoded
    }

    func save(_ prefs: AppPrefs) {
        do {
            let dir = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(prefs)
            try data.write(to: url, options: .atomic)
        } catch {
            // 偏好保存失败不影响当前会话运行
        }
    }
}
