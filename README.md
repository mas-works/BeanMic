# BeanMic（豆麦）— 安克 AI 录音豆（soundcore Work D3200）Mac 实时语音输入工具

[![macOS CI](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml/badge.svg)](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[English Documentation](README_EN.md)

让**国内飞书版安克 AI 录音豆（Anker soundcore Work / D3200，支持 04.92 / 05.00 原厂固件，免刷机）**在 Mac 上实现**“一豆两用”**：
1. **日常口喷式语音输入（搭配 Typeless / 豆包输入法等）**：直接作为 Mac 实时无线麦克风使用，保留你原有的快捷键（如 Typeless 左 Option），随按随说、实时转写上屏，说完自动清理临时录音文件；
2. **保留会议录音与飞书妙记能力**：开会照常按实体键离机录音，回到 Mac 支持 **Wi-Fi 热点快传 / 蓝牙导出**无损 Ogg Opus 音频，并支持一键上传生成飞书妙记。

![BeanMic 的 14 秒操作演示，连接录音豆、用原快捷键听写、快传会议录音，再断开蓝牙切回电脑麦](docs/assets/demo.gif)

### 为什么做 BeanMic？

国际版 soundcore Work 已原生支持与 Typeless 联动听写，但**国内飞书版安克 AI 录音豆**默认只面向会议录音与飞书妙记，无法直接在 macOS 上作为 Typeless 的实时麦克风，且升级到 `05.00` 固件后新增了应用绑定鉴权门禁。BeanMic 在**不刷写固件**的前提下，用原生 macOS 菜单栏工具把国内版录音豆变成了高频日常口喷输入利器，同时不影响有线耳机、扬声器与原有的会议录音习惯。

> **免责声明**：本项目为个人非商业开源工具，文中提及的「安克 / Anker」「soundcore Work」「Typeless」「飞书 / Lark」「豆包输入法」仅用于说明所兼容的软硬件对象。本项目与上述任何厂商均无官方关联或背书，请仅用于本人自有设备。

---

## 核心特性

![一豆两用，蓝牙音频在 Mac 本地解码供输入法听写，离机会议录音可通过 Wi-Fi 快传导出](docs/assets/hero-overview.png)

- **通用实时麦克风（免刷固件）**：通过 BLE 接收设备实时加密音频流 → 本机内存 AES-CTR 解密 → Opus 48 kHz 解码 → 注入独立虚拟麦克风 `Recording Bean Audio 2ch`，**不改动 macOS 系统默认输入/输出**，不影响有线耳机或扬声器。
- **不监听全局键盘，适配任意语音输入法**：通过 macOS CoreAudio 进程音频状态检测输入法是否开麦，完美保留你原有的快捷键，支持 **Typeless**、**豆包输入法**、**Superwhisper** 等任意可自选麦克风的语音输入法。
- **虚拟声卡自动显隐（无感切换电脑麦 ↔ 录音豆）**：基于 CoreAudio `AudioBox`（`kAudioBoxPropertyAcquired`）热插拔控制：
  - 连上录音豆并进入待命 → 自动显现虚拟声卡，输入法自动切到录音豆；
  - 没连录音豆 / 断开蓝牙 / 暂停待命 / 导出会议 / 退出 App → 自动隐藏虚拟声卡，输入法自动退回 MacBook 内置麦或有线耳机麦，无需每次手动切换。
- **智能热待命（解决首字吞音与冷启动延迟）**：
  - 刚连接时按需省电待命；说完第一句后自动无缝保持后台实时流，从第二句起，约 **0.06 秒** 即可响应，不吞首字；
  - 支持自定义空闲自动休眠时长（15 / 20 / 30 分钟 / 关闭）与 90 分钟单次安全上限，合盖休眠自动收尾清理。
- **严谨的听写临时文件核对与自动清理**：采用开录前/后目录快照比对、起止回执校验、帧头与时长核验、删除后目录回读等全链路保护，仅清理本次听写产生的新增文件，绝不误删设备上的既有会议录音。
- **原生 05.00+ 本机绑定与防重放鉴权**：支持通过充电盒实体按键确认完成 `0B/87 → 0B/88` 本机绑定，重连自动 `0B/8B` 鉴权（密钥以 `0600` 权限保存在本机，随时可一键解绑切回原手机飞书）。
- **离机会议录音导出（蓝牙 + Wi-Fi 热点快传）**：
  - 纯 Swift 实现 RFC 7845 无损 **Ogg Opus** 封装，导出到纯本地目录 `~/Library/Application Support/BeanMic/Exports`（不同步 iCloud）；
  - 支持 **Wi-Fi SoftAP + WSS 快传**（自动切热点、自动绕过系统代理直连 Wi-Fi 网卡、传完自动切回原 Wi-Fi 与蓝牙）与 **BLE 蓝牙导出**；
  - 可选扩展：若本机已安装并登录飞书官方 CLI（`lark-cli`），支持一键创建飞书妙记并在成功后自动清理本地临时 `.ogg` 文件。

---

## 固件与系统兼容表

| 项目 | 支持情况 | 说明 |
|---|---|---|
| macOS | macOS 15.0+（Apple Silicon & Intel） | Releases 提供 Apple Silicon 预编译包；Intel 或 macOS 14.2+ 可源码编译（`BEANMIC_MACOS_MIN=14.2`） |
| 固件 `04.92` | ✅ 已真机验证 | 无需解绑飞书或本机绑定，直接可用 |
| 固件 `05.00` | ✅ 已真机验证 | 需先解绑手机飞书并绑定本机 Mac；全功能支持（实时收音、智能热待命、Wi-Fi 快传、实时电量） |
| 其他 D3200 固件 | 🧪 实验性支持 | 可在「设置与更多」开启「允许未经实测的固件版本（实验）」测试，欢迎提交 Issue 反馈 |

---

## 安装方式

### 方式一：直接下载安装包（推荐普通用户，免装 Xcode / Homebrew）

1. **安装独立虚拟声卡（首次只需做一次）**
   下载并双击安装上游通用驱动包（同时支持 Apple Silicon 与 Intel，独立 GPL-3.0 组件）：
   👉 [RecordingBeanAudio2ch-1.0.1-universal.pkg](https://github.com/maple-space/open-recording-bean/releases/tag/audio-v1.0.1)
2. **下载 BeanMic**
   前往本仓库 [Releases 页面](https://github.com/mas-works/BeanMic/releases) 下载 `BeanMic-vX.Y.Z-macos-arm64.zip`，解压后将 **`BeanMic.app`** 拖入「应用程序（`/Applications`）」。
3. **解除 macOS 首次下载拦截（一行命令）**
   因免费开源版未做 Apple 开发者公证，首次打开前在「终端」执行：
   ```bash
   xattr -cr /Applications/BeanMic.app
   ```
   然后双击打开 **BeanMic**，在弹窗中允许「蓝牙」权限即可。

---

### 方式二：从源码编译（开发者 / Intel Mac / macOS 14.2+）

需要 Xcode Command Line Tools（`xcode-select --install`）与 Homebrew `opus`（`brew install opus`）：

```bash
# 1. （若尚未安装虚拟声卡）校验上游固定版本源码并离线构建驱动安装包
./scripts/prepare-driver.sh
# 进入 build/driver-*/ 运行其中的 install.command

# 2. （推荐）创建本机固定自签名证书，以后重新编译升级不会掉蓝牙/局域网权限
./scripts/setup-local-signing.sh

# 3. 运行 203 项离线验收并安装到 /Applications/BeanMic.app
./scripts/verify.sh
./scripts/build.sh install
```

*(macOS 14.2–14.x 可在编译前加上 `BEANMIC_MACOS_MIN=14.2`)*

---

## 国内飞书版安克录音豆完整上手指引（05.00 固件）

> **开始前请先了解（重要）**：
> - `05.00` 固件的录音豆内部**只有一个绑定槽位**，无法同时绑定手机飞书和 Mac。
> - 切换绑定账号时，设备固件会**自动清空机内旧录音**——解绑前请先确认手机飞书已同步完重要会议录音。
> - 如果你的设备仍在 `04.92` 旧固件，无需解绑飞书，直接从**第 3 步**开始即可。

![05.00 固件首次绑定，先同步旧录音并解绑手机飞书，再将录音头入盒并按键确认，之后 Mac 自动鉴权](docs/assets/step-bind.png)

### 第 1 步：先在手机飞书解绑录音豆
打开手机飞书 → 进入「飞书妙记 / 智能录音硬件」设备管理页 → 将录音豆从飞书解绑（防止手机端自动回连抢占蓝牙通道）。

### 第 2 步：在 Mac 上通过充电盒按键完成绑定（只需做一次）
1. **将录音头放回充电盒里**，确认金属触点已接通（按键确认信号通过充电盒触点发送给录音头）；
2. 点击 Mac 顶部菜单栏的 **BeanMic 图标 → 查找并连接录音豆**；
3. 首次连接后，菜单会提示 **「绑定到本机 Mac（需按充电盒按键）…」**，点击 **开始绑定**；
4. 在 **60 秒内轻按一下充电盒实体按键**，几秒内即完成绑定并自动进入待命。
5. 绑定密钥以 `0600` 权限保存在本机 `~/Library/Application Support/BeanMic/binding.json`，**以后重连自动鉴权，无需再放回充电盒或按键**。

### 第 3 步：在 Typeless / 豆包输入法中选一次虚拟声卡（以后永久免切）
1. 确保 BeanMic 已连上录音豆并处于「待命」状态（此时虚拟声卡自动显现）；
2. 打开 **Typeless**（或豆包输入法 / Superwhisper）设置 → 麦克风 → 选择 **`Recording Bean Audio 2ch`**，然后**关闭设置页**（不要停留在试音预览页）；
3. **不要修改** macOS「系统设置 → 声音」的默认输入输出，继续保持你的 MacBook 麦、有线耳机或扬声器。

![首次设置后的麦克风选择，未待命时自动检测电脑麦或耳机麦，待命时自动使用 Recording Bean Audio 2ch](docs/assets/step-autoswitch.png)

### 第 4 步：开始口喷式输入 & 享受无感自动切换
- **日常语音输入**：像平时一样按 Typeless 左 Option（或其他输入法的快捷键）开口说话，再按一次结束。菜单栏会显示「准备…」和「收音中」。默认在退出极速热待命时核对并清理本次听写的临时录音。未开启热待命时，每轮听写结束后单独清理。
- **零延迟智能热待命**：刚连上时不耗电；说完第一句后自动进入 **⚡ 极速热待命**，后续每轮对话只要间隔不超过 20 分钟（设置里可调 15 / 20 / 30 分钟），响应仅约 **0.06 秒**、不吞首字。如果连第一句也不想等约 1 秒唤醒，可点主菜单 **「⚡ 立即预热极速模式」**。
- **自动退回电脑麦 / 有线耳机麦**：没连录音豆、点「暂停待命」、点「断开蓝牙」或退出 BeanMic 时，虚拟声卡会自动隐藏，Typeless 会自动退回 MacBook 麦或有线耳机麦，再也不用手动改设置。
- **开机自启**：从 `/Applications/BeanMic.app` 打开后，可在「设置与更多」勾选 **「开机自动启动」**。

![BeanMic 菜单栏指南，查看电量、切换待命、导出录音、断开蓝牙和调整设置](docs/assets/step-menu-tour.png)

### 第 5 步：外出开会录音 & Wi-Fi 快传导出飞书妙记
1. **离机开会**：直接按录音豆实体按键录音（如果之前开着「极速热待命」，离机前请先取消勾选或断开蓝牙）。
2. **导出会议录音**：回到 Mac 连接录音豆，点击菜单栏 **「会议录音（N 条）」** → 点选要导出的录音：
   - **Wi-Fi 热点快传（推荐 2 分钟以上长会议）**：速度快 10 倍以上，BeanMic 会自动让录音豆开启热点并自动连入，传完后自动切回原 Wi-Fi 和蓝牙。首次使用时 macOS 若弹出「允许访问本地网络」，请点击 **允许**；
   - **蓝牙导出**：不切 Wi-Fi、不断蓝牙，适合 2 分钟以内短录音；
   - **纯本地无损 OGG**：默认保存到 `~/Library/Application Support/BeanMic/Exports`（不进 iCloud 同步）；
   - **可选：一键创建飞书妙记**：如果你的 Mac 已安装并登录飞书官方 CLI（`lark-cli`），导出弹窗会自动开放「导出后自动上传到飞书妙记」复选框，创建成功后自动复制妙记链接并清理本机临时 `.ogg` 文件。
3. 导出完成后可按需选择删除设备原件，或在列表里单条删除 / 一键清空（每次删除均执行目录回读核对）。

### 第 6 步：想切回手机飞书怎么办？
先导出或确认已备份机内会议录音，再点击菜单栏 **设置与更多 → 解绑本机（切回原手机 App）…**，清除绑定后即可在手机飞书中重新绑定使用。

---

## 常见问题（FAQ）

- **Q：为什么菜单里电量总是按 10% 跳（比如一直在“约 80%”）？**
  A：这是 D3200 固件本身的设计，设备协议将电量按 10 档（10% 一档）上报，71%–80% 均显示“约 80%”。BeanMic 会在空闲时定期刷新，打开菜单时也会自动拉取最新电量与充电状态。
- **Q：为什么第一句话刚按快捷键开口会吞掉前两个字？**
  A：设备空闲超过数秒后闪存会休眠，冷启动首次唤醒硬件需要约 1 秒。开启默认的 **「说完首句自动保持热待命」** 后，从第二轮对话起，约 **0.06 秒** 即可响应，不再吞字；若第一句也想秒开，可在菜单点「⚡ 立即预热极速模式」，或在设置里打开「收音就绪时轻声提示」。
- **Q：收音时不小心碰到了录音头、震动了一下会怎样？**
  A：录音期间双击录音头是固件原生的「重点标注」功能（震动 100 ms），仅在音频帧内打标记，**不会生成额外文件**；日常听写结束时会随临时文件一并清理，离线会议导出时还会自动统计标注次数。
- **Q：更新软件后提示「需要蓝牙权限」但系统设置里已经勾着怎么办？**
  A：使用临时签名（ad-hoc）重编译会导致签名哈希变化，macOS 会拒绝旧授权。到「系统设置 → 隐私与安全性 → 蓝牙」把旧的 BeanMic 条目点 `-` 删掉再重新打开即可；源码编译用户建议运行一次 `./scripts/setup-local-signing.sh` 永久根治。

---

## 目录结构

```text
Sources/
├── Protocol/        # Wire.swift, Binding.swift, Recorder.swift（BLE 帧协议、ECDH/AES-CTR、Opus 实时解码、绑定与目录管理）
├── Audio/           # Audio.swift, Control.swift（CoreAudio 进程检测、AudioBox 自动显隐、内存缓冲、安全停录清理状态机）
├── Export/          # Export.swift, WifiExport.swift（Ogg Opus 无损封装、Wi-Fi SoftAP WSS 快传、可选 lark-cli 飞书上传）
└── App/             # main.swift, Prefs.swift, HintPanel.swift, Menu.swift（菜单栏应用入口、偏好与交互编排）
Resources/           # Info.plist, AppIcon.icns, GUIDE.txt
Tests/               # 离线协议、状态机、加密、显隐与固件策略单测（203 项断言）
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
