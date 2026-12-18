# BeanMic — Real-Time Mac Microphone Bridge for Anker soundcore Work (D3200)

[![macOS CI](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml/badge.svg)](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[中文文档](README.md)

Turn your **Anker AI Voice Recorder / soundcore Work (D3200, including China Feishu-edition stock `04.92` / `05.00` firmware, no flashing)** into a dual-purpose macOS companion:
1. **Real-Time Voice Dictation with Typeless & Any Mac Dictation App**: Use the recorder as a live wireless microphone for rapid hands-free voice typing (Typeless, Doubao IME, Superwhisper, etc.) with your existing hotkeys and automatic temp-clip cleanup;
2. **Keep Full Offline Meeting Recording & Fast Export**: Continue recording offline meetings with the physical button, then pull lossless Ogg Opus files to your Mac over **Wi-Fi SoftAP fast transfer** or BLE, with optional one-click Feishu Minutes upload via `lark-cli`.

> **Disclaimer**: BeanMic is a personal, non-commercial open-source utility. Product names such as Anker, soundcore Work, Typeless, Feishu/Lark, and Doubao IME are referenced solely to describe hardware and software compatibility. This project is not affiliated with or endorsed by any vendor.

---

## Highlights

- **Real-Time BLE Microphone (No Firmware Flashing)**: Streams encrypted real-time audio over BLE → in-memory AES-CTR decryption → 48 kHz Opus decoding → outputs exclusively to a dedicated virtual microphone (`Recording Bean Audio 2ch`). Never touches macOS default input/output devices or wired headsets.
- **No Global Keylogging — Works with Any Dictation App**: Uses CoreAudio process-level audio monitoring to detect when your voice input app opens the virtual mic. Keep your existing hotkeys in **Typeless**, **Doubao IME**, **Superwhisper**, or any app that lets you choose an input device.
- **Automatic Virtual Mic Hot-Plug**: Toggles the dedicated `AudioBox` (`kAudioBoxPropertyAcquired`) automatically:
  - Connected & armed → virtual mic appears and your dictation app switches to the recorder automatically;
  - Disconnected / paused / exporting / quit → virtual mic disappears cleanly and your dictation app falls back to your built-in MacBook or wired headset mic automatically.
- **Smart Hot-Standby (~60 ms Subsequent Response)**: Zero battery drain while idle on connect; after your first utterance, keeps a warm live stream for subsequent turns (configurable 15 / 20 / 30 min idle auto-sleep + 90 min safety cap + sleep auto-cleanup) so opening words are never clipped.
- **Strict Temp-Clip Ownership & Cleanup Verification**: Verifies before/after catalog snapshots, start/close acknowledgments, frame headers, duration tolerance, and post-delete directory readback before cleaning up dictation clips—never touches existing meeting recordings.
- **Native `05.00+` Local Binding & Anti-Replay Auth**: Supports physical case-button binding (`0B/87 → 0B/88`), automatic monotonic-timestamp reconnect auth (`0B/8B`), local `0600` credential storage, and one-click unbind back to the mobile app.
- **Offline Meeting Export (BLE & Wi-Fi SoftAP Fast Transfer)**:
  - Pure Swift lossless **RFC 7845 Ogg Opus** muxing saved locally under `~/Library/Application Support/BeanMic/Exports` (outside iCloud sync);
  - **Wi-Fi SoftAP + WSS fast transfer** (auto-joins hotspot, bypasses system proxy via `NWParameters.preferNoProxies`, auto-recovers Wi-Fi & BLE afterward) plus BLE fallback;
  - Optional `lark-cli` integration for uploading exported meetings to Feishu Minutes.

---

## Compatibility

| Component | Status | Notes |
|---|---|---|
| macOS | macOS 15.0+ (Apple Silicon & Intel) | Matches Homebrew `libopus`; macOS 14.2+ supported via `BEANMIC_MACOS_MIN=14.2` |
| Firmware `04.92` | ✅ Hardware Verified | Works without local binding |
| Firmware `05.00` | ✅ Hardware Verified | Local binding, live mic, hot-standby, Wi-Fi export, live battery |
| Other D3200 Firmware | 🧪 Experimental | Enable **"Allow unverified firmware (Experimental)"** in Settings |

---

## Quick Start

### Prerequisites

- macOS 14.2+
- Xcode Command Line Tools (`xcode-select --install`)
- Homebrew `opus`:
  ```bash
  brew install opus
  ```

### 1. Build & Install the Virtual Audio Driver (One-Time Setup)

The virtual driver `RecordingBeanAudio2ch.driver` is an independent GPL-3.0 component from [maple-space/open-recording-bean](https://github.com/maple-space/open-recording-bean):

```bash
./scripts/prepare-driver.sh
```

This fetches the pinned commit, verifies all files against `scripts/driver.sha256`, and builds a self-contained installer folder under `build/driver-*/` (including full GPL-3.0 license and corresponding source). Run its `install.command` to install the driver.

### 2. (Recommended) Create a Stable Local Signing Certificate

So future rebuilds preserve macOS Bluetooth and Local Network privacy grants:

```bash
./scripts/setup-local-signing.sh
```

### 3. Verify, Build & Install

```bash
./scripts/verify.sh
./scripts/build.sh install
```

Launch **BeanMic** from `/Applications/BeanMic.app`.

---

## Privacy & Security

- **100% Local**: No telemetry, no analytics, no remote servers. Live dictation PCM stays strictly in memory.
- **Audited System Boundaries**: `scripts/verify.sh` statically enforces that no global key-posting, system default audio device switching, or test hooks ship in the app bundle.
- **Local Key Storage**: Device binding credentials are stored locally at `~/Library/Application Support/BeanMic/binding.json` with `0600` permissions.

---

## License & Attributions

- BeanMic is licensed under the [MIT License](LICENSE).
- See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for `libopus` (BSD-3-Clause), `RecordingBeanAudio2ch` (GPL-3.0), and community protocol credits.
