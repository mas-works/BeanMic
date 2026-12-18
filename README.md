# BeanMic（豆麦）

[![macOS CI](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml/badge.svg)](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[English Documentation](README_EN.md)

**BeanMic** 是一个轻量级的 macOS 菜单栏工具，用来把支持 BLE 实时音频协议的 **D3200 蓝牙录音豆（含国内版 04.92 / 05.00 固件）** 变成 macOS 上的通用实时麦克风，同时保留离机会议录音与高速导出能力。

> **免责声明**：本项目为独立的开源社区工具，与 Anker、soundcore、Typeless、飞书 / Lark 及其他任何硬件或软件厂商均无官方关联。使用前请遵守设备与平台的相关条款。

---

## 核心特性

- **通用实时麦克风（免刷固件）**：通过 BLE 接收设备实时加密音频流 → 本机内存 AES-CTR 解密 → Opus 48 kHz 解码 → 注入独立虚拟麦克风 `Recording Bean Audio 2ch`，**不改动 macOS 系统默认输入/输出**，不影响有线耳机或扬声器。
- **不监听全局键盘，适配任意语音输入法**：通过 macOS CoreAudio 进程音频状态检测输入法是否开麦，完美保留你原有的快捷键，支持 **Typeless**、**豆包输入法**、**Superwhisper** 等任意可自选麦克风的语音输入法。
- **虚拟声卡自动显隐（无感切换电脑麦 ↔ 录音豆）**：基于 CoreAudio `AudioBox`（`kAudioBoxPropertyAcquired`）热插拔控制：
  - 连上录音豆并进入待命 → 自动显现虚拟声卡，输入法自动切到录音豆；
  - 没连录音豆 / 断开蓝牙 / 暂停待命 / 导出会议 / 退出 App → 自动隐藏虚拟声卡，输入法自动退回 MacBook 内置麦或有线耳机麦，无需每次手动切换。
- **智能热待命（解决首字吞音与冷启动延迟）**：
  - 刚连接时按需省电待命；说完第一句后自动无缝保持后台实时流，后续每一轮对话约 **60 ms** 秒开、不吞首字；
  - 支持自定义空闲自动休眠时长（15 / 20 / 30 分钟 / 关闭）与 90 分钟单次安全上限，合盖休眠自动收尾清理。
- **严谨的听写临时文件核对与自动清理**：采用开录前/后目录快照比对、起止回执校验、帧头与时长核验、删除后目录回读等全链路保护，仅清理本次听写产生的新增文件，绝不误删设备上的既有会议录音。
- **原生 05.00+ 本机绑定与防重放鉴权**：支持通过充电盒实体按键确认完成 `0B/87 → 0B/88` 本机绑定，重连自动 `0B/8B` 鉴权（密钥以 `0600` 权限保存在本机，随时可一键解绑切回原手机 App）。
- **离机会议录音导出（蓝牙 + Wi-Fi 热点快传）**：
  - 纯 Swift 实现 RFC 7845 无损 **Ogg Opus** 封装，导出到纯本地目录 `~/Library/Application Support/BeanMic/Exports`（不同步 iCloud）；
  - 支持 **Wi-Fi SoftAP + WSS 快传**（自动切热点、自动绕过系统代理直连 Wi-Fi 网卡、传完自动切回原 Wi-Fi 与蓝牙）与 **BLE 蓝牙导出**；
  - 可选扩展：若本机已安装并登录 `lark-cli`，支持一键创建飞书妙记并在成功后自动清理本地临时 `.ogg` 文件。

---

## 固件与系统兼容表

| 项目 | 支持情况 | 说明 |
|---|---|---|
| macOS | macOS 15.0+（Apple Silicon & Intel） | 默认匹配 Homebrew `libopus`；macOS 14.2+ 可通过 `BEANMIC_MACOS_MIN=14.2` 源码编译 |
| 固件 `04.92` | ✅ 已真机验证 | 无需本机绑定，直接可用 |
| 固件 `05.00` | ✅ 已真机验证 | 支持本机按键绑定、实时收音、智能热待命、Wi-Fi 快传与电量刷新 |
| 其他 D3200 固件 | 🧪 实验性支持 | 可在「设置与更多」开启「允许未经实测的固件版本（实验）」测试，欢迎提交 Issue 反馈 |

---

## 快速开始（从源码构建）

### 环境要求

- macOS 14.2 及以上
- Xcode Command Line Tools（`xcode-select --install`）
- Homebrew 与 `opus`：
  ```bash
  brew install opus
  ```

### 第 1 步：构建并安装独立虚拟声卡（首次只需做一次）

虚拟声卡 `RecordingBeanAudio2ch.driver` 源自开源项目 [maple-space/open-recording-bean](https://github.com/maple-space/open-recording-bean)（GPL-3.0 独立组件）：

```bash
./scripts/prepare-driver.sh
```

脚本会按 `scripts/driver.sha256` 校验固定版本的上游源码，在 `build/driver-*/` 下生成离线构建产物及完整 GPL-3.0 许可证与源码包。进入该目录运行 `install.command` 完成安装即可。

### 第 2 步：（可选但强烈推荐）创建本机固定签名证书

为了避免以后重新编译升级 BeanMic 时 macOS 反复重置蓝牙和本地网络隐私权限，建议先跑一次：

```bash
./scripts/setup-local-signing.sh
```

这会在你的登录钥匙串中生成仅本机有效的 `BeanMic Local Signing` 证书，后续编译会自动使用该证书签名。

### 第 3 步：运行离线验收并安装到「应用程序」

```bash
# 运行全部 200+ 项离线测试、静态安全审计与编译
./scripts/verify.sh

# 编译并安装到 /Applications/BeanMic.app
./scripts/build.sh install
```

之后在「应用程序」或聚焦搜索中打开 **BeanMic** 即可。

---

## 日常使用指南

1. **首次绑定（05.00+ 固件）**：
   - 如设备此前绑定在手机 App，建议先在手机端解绑（或确认旧录音已备份，因为切换绑定账号时设备固件会自动清空旧录音）；
   - 将录音头放回充电盒并确保触点接通，点击菜单栏 **BeanMic → 查找并连接录音豆 → 绑定到本机 Mac**，60 秒内按一下充电盒实体键即可完成。
2. **一次性选定虚拟声卡**：
   - 在录音豆已连上并进入待命时，打开你的语音输入法（如 Typeless），将麦克风设为 **`Recording Bean Audio 2ch`** 后关闭设置页；
   - Mac 系统默认输入输出保持你日常的内置麦 / 有线耳机即可。
3. **无感切换**：
   - 以后连上录音豆待命时，输入法自动使用录音豆；断开蓝牙、暂停待命或退出 BeanMic 时，虚拟声卡自动隐藏，输入法自动退回电脑麦 / 耳机麦。
4. **随时归还手机 App**：
   - 在菜单栏点击 **设置与更多 → 解绑本机（切回原手机 App）…** 即可安全解绑并清除本地密钥。

---

## 目录结构

```text
Sources/
├── Protocol/        # Wire.swift, Binding.swift, Recorder.swift（BLE 帧协议、ECDH/AES-CTR、Opus 实时解码、绑定与目录管理）
├── Audio/           # Audio.swift, Control.swift（CoreAudio 进程检测、AudioBox 自动显隐、内存缓冲、安全停录清理状态机）
├── Export/          # Export.swift, WifiExport.swift（Ogg Opus 无损封装、Wi-Fi SoftAP WSS 快传、可选 lark-cli 飞书上传）
└── App/             # main.swift, Prefs.swift, HintPanel.swift, Menu.swift（菜单栏应用入口、偏好与交互编排）
Resources/           # Info.plist, AppIcon.icns, GUIDE.txt
Tests/               # 离线协议、状态机、加密、显隐与固件策略单测（200+ 项断言）
scripts/             # build.sh, verify.sh, prepare-driver.sh, setup-local-signing.sh, driver.sha256
```

---

## 隐私与安全设计

- **100% 本地运行**：无遥测、无埋点、无云端账号服务；所有蓝牙音频解码均在内存完成，不向磁盘写入实时听写音频。
- **严禁触碰系统默认音频路由**：`scripts/verify.sh` 内置静态代码审计，强制校验整个工程仅允许 `Audio.swift` 中唯一一处针对专用虚拟声卡盒子的 `kAudioBoxPropertyAcquired` 显隐开关，绝不修改系统默认输入/输出或模拟键盘事件。
- **凭据最小权限**：本机绑定密钥仅存储在 `~/Library/Application Support/BeanMic/binding.json`（POSIX `0600` 权限）。

---

## 开源许可与致谢

- BeanMic 主程序采用 [MIT License](LICENSE) 开源。
- 第三方组件（`libopus` BSD-3-Clause、`RecordingBeanAudio2ch` GPL-3.0 独立驱动）及社区协议研究致谢详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
