# BeanMic（豆麦）— 安克 AI 录音豆（soundcore Work D3200）Mac 实时语音输入工具

[![macOS CI](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml/badge.svg)](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/mas-works/BeanMic?label=下载最新版本)](https://github.com/mas-works/BeanMic/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[English](README_EN.md) · [3 分钟安装](#3-分钟安装) · [首次使用步骤](#首次使用步骤) · [核心特性](#核心特性) · [常见问题](#常见问题faq)

> **一句话看懂**：让**国内飞书版安克 AI 录音豆（Anker soundcore Work / D3200，04.92 / 05.00 原厂固件免刷机）**在 Mac 上实现**“一豆两用”**——
> 1. **日常口喷式语音输入**：连上 Mac 直接当实时蓝牙麦克风，无缝搭配 **Typeless / 豆包输入法 / 任意语音输入法**，保留原快捷键、随按随说上屏，说完自动清理临时录音；
> 2. **保留会议录音与飞书妙记**：外出开会照常按实体键离机录音，回到 Mac 通过 **Wi-Fi 热点快传**（或蓝牙）无损导出音频，支持一键生成飞书妙记。

![豆麦 16.5 秒操作演示，蓝牙连接与自动鉴权、Typeless 切麦听写、Wi-Fi 快传和飞书妙记网页上传入口，断开后切回电脑麦](docs/assets/demo.gif)

![一豆两用，蓝牙音频在 Mac 本地解码供输入法听写，离机会议录音可通过 Wi-Fi 快传导出](docs/assets/hero-overview.png)

> **适用前提与免责声明**：预编译安装包适用于 **Apple Silicon（M 系列芯片）macOS 15.0+**（源码编译支持 macOS 14.2+）。本项目为个人非商业开源工具，文中提及的「安克 / Anker」「soundcore Work」「Typeless」「飞书 / Lark」「豆包输入法」仅用于说明兼容软硬件，与上述厂商无任何官方关联，请仅用于本人自有设备。

---

## 3 分钟安装

### 普通用户：1 个安装包直装（已内置虚拟声卡，免单独装驱动、免敲终端）

![双击 BeanMic.pkg 安装并在系统设置隐私与安全性点击仍要打开，自动装入应用程序显示为豆麦](docs/assets/step-open-app.png)

1. **下载并双击 `BeanMic.pkg`（二合一完整安装包）**
   前往 **[Releases 页面](https://github.com/mas-works/BeanMic/releases/latest)** 下载 **`BeanMic.pkg`** 并双击：
   - **一次装齐主程序与虚拟声卡**：安装包已内置 **豆麦（BeanMic）主程序（MIT）** 与 **Recording Bean Audio 2ch 虚拟声卡驱动（GPL-3.0 独立组件）**，安装完成后会自动清除隔离属性并按需重载系统音频服务，**通常无需重启电脑**；
   - 因免费开源版未做 Apple 开发者公证，首次双击会提示「未打开 “BeanMic.pkg”」或「无法验证开发者」→ 先点 **「完成」**；
   - 打开 **系统设置 → 隐私与安全性** → 拉到底部点 **「仍要打开」** → 在二次确认弹窗中再点一次 **「仍要打开」**；
   - 安装器打开后一路点 **「继续 → 同意 → 安装」** 并输入开机密码，会自动把主程序装入「应用程序」（中文系统显示为 **`豆麦`**，英文系统显示为 **`BeanMic`**），同时安装并激活虚拟声卡 **`Recording Bean Audio 2ch`**。
2. **直接打开使用**
   在「应用程序」或聚焦搜索中打开 **`豆麦`**（安装器已自动放行，无需再次去系统设置允许），弹窗中允许「蓝牙」权限即可。
   - **首次装完即可直接看到声卡**：在尚未绑定录音豆之前，虚拟声卡 `Recording Bean Audio 2ch` 会保持可见，你可以直接在豆包输入法 / Typeless 的声音设置里看到它；完成首次绑定后，断开蓝牙或未待命时会自动隐藏并退回电脑麦。

<details>
<summary><strong>如果使用便携 .zip 包，或系统声音设置里暂未出现虚拟声卡（兜底说明）</strong></summary>

- 便携 `.zip` 仅包含 `BeanMic.app`，不包含虚拟声卡驱动；首次安装请直接使用 **`BeanMic.pkg`**。
- 如装完 `BeanMic.pkg` 后极少数情况下输入法里尚未出现 `Recording Bean Audio 2ch`，重启一次 Mac 即可生效。
- 如 `.zip` 手动拖入 `/Applications` 后 macOS 提示已损坏，可在「终端」执行：
```bash
xattr -cr /Applications/BeanMic.app
```

</details>

<details>
<summary><strong>开发者 / macOS 14.2+：展开查看从源码编译步骤</strong></summary>

需要 Xcode Command Line Tools（`xcode-select --install`）与 Homebrew `opus`（`brew install opus`）：

```bash
# 1. （可选）创建本机固定自签名证书，以后重新编译升级不会掉蓝牙/局域网权限
./scripts/setup-local-signing.sh

# 2. 运行离线验收并打包二合一安装包（会自动校验并编译上游固定版本虚拟声卡驱动）
./scripts/verify.sh
./scripts/build.sh pkg
```

*(如需单独离线构建虚拟声卡目录，可运行 `./scripts/prepare-driver.sh`；macOS 14.2–14.x 可在编译前加上 `BEANMIC_MACOS_MIN=14.2`)*

</details>

---

## 首次使用步骤

> **开始前必看（针对 05.00 固件）**：
> - `05.00` 固件的录音豆内部**只有一个绑定槽位**，无法同时绑定手机飞书和 Mac。
> - 切换绑定账号时，设备固件会**自动清空机内未导出的旧录音**——解绑前请先在手机飞书确认重要会议录音已同步完成。
> - 如果你的设备仍在 **`04.92` 旧固件**，无需解绑飞书，直接跳到 **第 3 步** 即可。

![05.00 固件首次绑定，先同步旧录音并解绑手机飞书，再将录音头入盒并按键确认，之后 Mac 自动鉴权](docs/assets/step-bind.png)

### 第 1 步：在手机飞书解绑录音豆
打开手机飞书 → 进入「飞书妙记 / 智能录音硬件」设备管理页 → 先确认旧录音已同步，再点**解绑设备**（防止手机自动回连抢占蓝牙）。

### 第 2 步：入盒按充电盒按键，绑定到本机 Mac（只需做一次）
1. **将录音头放回充电盒**，确保金属触点接通（按键确认信号通过触点传给录音头）；
2. 点 Mac 顶部菜单栏 **BeanMic 图标 → 查找并连接录音豆**；
3. 点菜单里的 **「绑定到本机 Mac（需按充电盒按键）…」→ 开始绑定**；
4. **60 秒内轻按一下充电盒实体按键**，几秒内即提示绑定成功并自动进入待命。以后重连会自动鉴权，不用再入盒按键。

### 第 3 步：在 Typeless / 豆包输入法中选一次虚拟声卡（以后永久免切）
1. 首次绑定前虚拟声卡保持可见；已绑定后保持 BeanMic 处于「待命」状态（或在未连接时点菜单里的 **「临时显示虚拟声卡（去输入法选麦）」**），此时虚拟声卡自动显现；
2. 打开 **Typeless**（或豆包输入法 / Superwhisper）设置 → 麦克风 → 选择 **`Recording Bean Audio 2ch`**，然后**关闭设置页**（不要停留在试音预览页）；
3. **不要改动** Mac「系统设置 → 声音」的默认输入输出，继续保持你的内置麦 / 有线耳机 / 扬声器。

![首次设置后的麦克风选择，未待命时自动检测电脑麦或耳机麦，待命时自动使用 Recording Bean Audio 2ch](docs/assets/step-autoswitch.png)

### 第 4 步：日常口喷输入 & 自动切换电脑麦
- **直接按原快捷键说话**：按 Typeless 默认 `fn`（或你自定义的输入法快捷键）开口说话，再按一次结束，实时转写上屏。
- **自动热待命不吞首字**：刚连上时按需省电待命；说完第一句后自动进入 **⚡ 极速热待命**，后续每轮对话间隔 20 分钟内仅约 **0.06 秒** 响应、不吞首字（默认在退出热待命时核对并清理本次临时录音；未开热待命时每轮结束单独清理）。
- **无感退回电脑麦 / 耳机麦**：没连录音豆、暂停待命、断开蓝牙或退出 BeanMic 时，虚拟声卡自动隐藏，Typeless 自动退回电脑麦或有线耳机麦，无需再进设置手动切。
- **开机自启**：从 `/Applications/BeanMic.app` 打开后，可在「设置与更多」勾选 **「开机自动启动」**。

![BeanMic 菜单栏指南，查看电量、切换待命、导出录音、断开蓝牙和调整设置](docs/assets/step-menu-tour.png)

### 第 5 步：外出开会离机录音 & Wi-Fi 快传飞书妙记
1. **离机录音**：外出开会直接按录音豆实体按键录音（如果之前开着「⚡ 极速热待命」，离机前请先取消勾选或断开蓝牙）。
2. **导出会议录音**：回到 Mac 连接录音豆，打开菜单 **「会议录音（N 条）」** → 点选录音：
   - **Wi-Fi 热点快传（推荐 2 分钟以上长会议）**：速度快 10 倍以上，自动让设备开热点并自动连入，传完自动切回原 Wi-Fi 与蓝牙；首次使用时 macOS 若弹出「允许访问本地网络」，点 **允许** 即可；
   - **蓝牙导出**：不切 Wi-Fi、不断蓝牙，适合 2 分钟以内短录音；
   - **导出到飞书妙记（推荐 · 零配置）**：音频无损保存至纯本地目录 `~/Library/Application Support/BeanMic/Exports`（不同步 iCloud），导出后直接点弹窗里的 **「打开飞书妙记网页上传」**，会自动打开浏览器飞书妙记页面并在访达高亮选中该 `.ogg` 文件，直接拖进网页即可转写，**支持所有个人版和企业版飞书，无需额外配置**。
   - **进阶：自动直传飞书妙记（可选）**：若本机已安装并登录飞书官方命令行 [`lark-cli`](https://github.com/larksuite/cli)（`npm i -g @larksuite/cli && lark-cli auth login`），导出弹窗会自动开放「通过 lark-cli 自动创建飞书妙记」复选框，切回正常网络后自动上传、复制链接并清理本机临时 `.ogg`。
3. 导出完成后可按需选择删除设备原件，或在列表单条删除 / 一键清空（每次删除均执行目录回读核对）。

### 第 6 步：随时切回手机飞书
先导出或备份机内会议录音，再点菜单 **设置与更多 → 解绑本机（切回原手机 App）…**，清除本地绑定后即可在手机飞书重新绑定。

---

## 核心特性

- **免刷机、零侵入系统音频**：通过 BLE 接收设备实时加密流 → 本机内存 AES-CTR 解密 → Opus 48 kHz 解码 → 仅输出到专用虚拟麦 `Recording Bean Audio 2ch`，绝不改动 macOS 系统默认输入/输出。
- **不监听全局键盘，通用任意语音输入法**：基于 CoreAudio 进程音频状态自动感知输入法开麦，兼容 **Typeless**、**豆包输入法**、**Superwhisper** 等任意可自选麦克风的应用。
- **虚拟声卡自动显隐**：通过专用 `AudioBox`（`kAudioBoxPropertyAcquired`）热插拔控制，实现「连豆切录音豆 ↔ 断开回电脑/耳机麦」零手动切换。
- **智能热待命 + 安全上限**：首句后自动无缝热待命（约 0.06 秒响应），支持自定义空闲自动休眠（15 / 20 / 30 分钟 / 关闭）、90 分钟单次安全上限与合盖休眠自动清理。
- **全链路临时文件归属核对**：开录前/后目录快照比对、起止回执校验、帧头与时长核验、删除后目录回读，绝不误删设备上的既有会议录音。
- **原生 05.00+ 本机绑定与防重放鉴权**：支持 `0B/87 → 0B/88` 按键绑定与 `0B/8B` 严格递增时间戳鉴权，密钥以 `0600` 权限保存在本机 `~/Library/Application Support/BeanMic/binding.json`。

### 固件与系统兼容表

| 项目 | 支持情况 | 说明 |
|---|---|---|
| macOS | Apple Silicon（M 芯片）macOS 15.0+ | Releases 提供二合一 `BeanMic.pkg`（内置驱动，Apple Silicon 专用）；macOS 14.2+ 可源码编译 |
| 固件 `04.92` | ✅ 已真机验证 | 无需解绑飞书或本机绑定，直接可用 |
| 固件 `05.00` | ✅ 已真机验证 | 需先解绑手机飞书并绑定本机 Mac；全功能支持（实时收音、热待命、Wi-Fi 快传、实时电量） |
| 其他 D3200 固件 | 🧪 实验性支持 | 可在「设置与更多」开启「允许未经实测的固件版本（实验）」，欢迎提 Issue 反馈 |

---

## 常见问题（FAQ）

- **Q：为什么装完在豆包输入法 / Typeless 里看不到 `Recording Bean Audio 2ch`？**
  A：请先确认是通过 `v0.5.5+` 的二合一 **`BeanMic.pkg`** 安装（便携 `.zip` 不含驱动）。首次绑定录音豆前，虚拟声卡会一直保持可见；绑定过录音豆后，未连接或未待命时豆麦会自动隐藏虚拟声卡让输入法退回电脑麦。如需在不连录音豆时重新去输入法选麦，点菜单里的 **「临时显示虚拟声卡（去输入法选麦）」** 即可；极少数情况下若刚装完尚未加载，重启一次 Mac 即可生效。
- **Q：为什么电量总是按 10% 跳（比如一直在「约 80%」）？**
  A：D3200 固件本身按 10 档（10% 一档）上报电量，71%–80% 均显示「约 80%」。BeanMic 会在空闲时定期刷新，打开菜单时也会主动拉取最新电量与充电状态。
- **Q：为什么第一句话刚开口会吞掉前两个字？**
  A：设备空闲数秒后闪存会休眠，冷启动首次唤醒硬件需要约 1 秒。开启默认的 **「说完首句自动保持热待命」** 后，从第二轮对话起约 **0.06 秒** 即可响应、不再吞字；若第一句也想秒开，可在菜单点「⚡ 立即预热极速模式」，或在设置里打开「收音就绪时轻声提示」。
- **Q：收音时不小心碰到了录音头、震动了一下会怎样？**
  A：录音期间双击录音头是固件原生的「重点标注」功能（震动 100 ms），仅在音频帧内打标记，**不会生成额外文件**；日常听写结束时会随临时文件一并清理，离线会议导出时还会自动统计标注次数。
- **Q：更新软件后提示「需要蓝牙权限」但系统设置里已经勾着怎么办？**
  A：临时签名（ad-hoc）在版本变化后签名哈希会改变，macOS 会拦截旧授权。到「系统设置 → 隐私与安全性 → 蓝牙」把旧的 BeanMic 条目点 `-` 删掉再重新打开即可；源码编译用户运行一次 `./scripts/setup-local-signing.sh` 可永久避免。

---

## 隐私、安全与代码结构

- **100% 本地运行**：无遥测、无埋点、无云端账号服务；实时听写音频全程仅驻留内存，不落本地磁盘。
- **静态安全审计**：`./scripts/verify.sh` 内置静态检查，强制校验整个工程仅允许 `Audio.swift` 中唯一一处针对专用虚拟声卡盒子的 `kAudioBoxPropertyAcquired` 显隐开关，绝不修改系统默认音频路由或模拟键盘事件。

<details>
<summary><strong>展开查看项目目录结构</strong></summary>

```text
Sources/
├── Protocol/        # Wire.swift, Binding.swift, Recorder.swift（BLE 帧协议、ECDH/AES-CTR、Opus 实时解码、绑定与目录管理）
├── Audio/           # Audio.swift, Control.swift（CoreAudio 进程检测、AudioBox 自动显隐、内存缓冲、安全停录清理状态机）
├── Export/          # Export.swift, WifiExport.swift（Ogg Opus 无损封装、Wi-Fi SoftAP WSS 快传、可选 lark-cli 飞书上传）
└── App/             # main.swift, Prefs.swift, HintPanel.swift, Menu.swift（菜单栏应用入口、偏好与交互编排）
Resources/           # Info.plist, AppIcon.icns, AppIcon.svg, GUIDE.txt
Tests/               # 离线协议、状态机、加密、显隐与固件策略单测（216 项断言）
scripts/             # build.sh, verify.sh, prepare-driver.sh, setup-local-signing.sh, pkg/, render_media.py
```

</details>

---

## 开源许可与致谢

- BeanMic 主程序采用 [MIT License](LICENSE) 开源。
- 第三方组件（`libopus` BSD-3-Clause、`RecordingBeanAudio2ch` GPL-3.0 独立驱动）及社区协议研究致谢详见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。
