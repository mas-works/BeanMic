# BeanMic — Real-Time Mac Microphone Bridge for Anker soundcore Work (D3200)

[![macOS CI](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml/badge.svg)](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[中文文档](README.md)

Turn your **Anker AI Voice Recorder / soundcore Work (D3200, including China Feishu-edition stock `04.92` / `05.00` firmware, no flashing)** into a dual-purpose macOS companion:
1. **Real-Time Voice Dictation with Typeless & Any Mac Dictation App**: Use the recorder as a live wireless microphone for rapid hands-free voice typing (Typeless, Doubao IME, Superwhisper, etc.) with your existing hotkeys and automatic temp-clip cleanup;
2. **Keep Full Offline Meeting Recording & Fast Export**: Continue recording offline meetings with the physical button, then pull lossless Ogg Opus files to your Mac over **Wi-Fi SoftAP fast transfer** or BLE, with optional one-click Feishu Minutes upload via `lark-cli`.

![14-second BeanMic demo showing automatic mic switching, two dictation turns, Wi-Fi export and return to the Mac microphone](docs/assets/demo.gif)

> **Disclaimer**: BeanMic is a personal, non-commercial open-source utility. Product names such as Anker, soundcore Work, Typeless, Feishu/Lark, and Doubao IME are referenced solely to describe hardware and software compatibility. This project is not affiliated with or endorsed by any vendor.

---

## Highlights

![How BeanMic decodes the live BLE stream locally for dictation and exports offline recordings over Wi-Fi or Bluetooth](docs/assets/hero-overview.png)

- **Real-Time BLE Microphone (No Firmware Flashing)**: Streams encrypted real-time audio over BLE → in-memory AES-CTR decryption → 48 kHz Opus decoding → outputs exclusively to a dedicated virtual microphone (`Recording Bean Audio 2ch`). Never touches macOS default input/output devices or wired headsets.
- **No Global Keylogging — Works with Any Dictation App**: Uses CoreAudio process-level audio monitoring to detect when your voice input app opens the virtual mic. Keep your existing hotkeys in **Typeless**, **Doubao IME**, **Superwhisper**, or any app that lets you choose an input device.
- **Automatic Virtual Mic Hot-Plug**: Toggles the dedicated `AudioBox` (`kAudioBoxPropertyAcquired`) automatically:
  - Connected & armed → virtual mic appears and your dictation app switches to the recorder automatically;
  - Disconnected / paused / exporting / quit → virtual mic disappears cleanly and your dictation app falls back to your built-in MacBook or wired headset mic automatically.
- **Smart Hot-Standby (Subsequent Response in About 0.06 Seconds)**: Zero battery drain while idle on connect; after your first utterance, keeps a warm live stream for subsequent turns (configurable 15 / 20 / 30 min idle auto-sleep + 90 min safety cap + sleep auto-cleanup) so opening words are never clipped.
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
| macOS | macOS 15.0+ (Apple Silicon & Intel) | Prebuilt Apple Silicon zip in Releases; Intel or macOS 14.2+ supported via source build (`BEANMIC_MACOS_MIN=14.2`) |
| Firmware `04.92` | ✅ Hardware Verified | Works without local binding |
| Firmware `05.00` | ✅ Hardware Verified | Requires unbinding mobile app & local case-button binding; full feature support |
| Other D3200 Firmware | 🧪 Experimental | Enable **"Allow unverified firmware (Experimental)"** in Settings |

---

## Installation

### Option 1: Download Prebuilt App (Recommended — No Xcode or Homebrew Needed)

1. **Install the Virtual Audio Driver (One-Time)**:
   Download and run the upstream universal installer (GPL-3.0, Apple Silicon + Intel):
   👉 [RecordingBeanAudio2ch-1.0.1-universal.pkg](https://github.com/maple-space/open-recording-bean/releases/tag/audio-v1.0.1)
2. **Download BeanMic**:
   Grab `BeanMic-vX.Y.Z-macos-arm64.zip` from [Releases](https://github.com/mas-works/BeanMic/releases), unzip, and drag **`BeanMic.app`** into `/Applications`.
3. **Allow Unsigned Open-Source App**:
   ```bash
   xattr -cr /Applications/BeanMic.app
   ```
   Launch **BeanMic** and grant Bluetooth permission.

### Option 2: Build from Source (Developers / Intel Mac / macOS 14.2+)

Requires Xcode Command Line Tools (`xcode-select --install`) and Homebrew `opus` (`brew install opus`):

```bash
./scripts/prepare-driver.sh          # Optional: build verified driver installer locally
./scripts/setup-local-signing.sh     # Recommended: stable local cert so rebuilds keep macOS TCC grants
./scripts/verify.sh                  # Run all 203 offline tests + static audit + build
./scripts/build.sh install           # Install to /Applications/BeanMic.app
```

---

## Setup Guide for Feishu-Edition D3200 (`05.00` Firmware)

![Firmware 05.00 pairing guide showing mobile sync and unbinding, case button confirmation and automatic authentication on reconnect](docs/assets/step-bind.png)

1. **Unbind from the Mobile Feishu App** *(firmware `05.00` has a single binding slot and wipes existing clips when switching accounts — sync important meetings first; skip if on `04.92`)*.
2. **Bind to Your Mac**: Place the recorder coin **inside its charging case** (contacts seated), click **BeanMic → Find & Connect → Bind to This Mac**, then press the physical button on the charging case once within 60 seconds. Subsequent reconnects authenticate automatically.
3. **Select Virtual Mic Once**: While BeanMic is armed, select **`Recording Bean Audio 2ch`** inside **Typeless** (or your preferred dictation app) and close Settings. Leave macOS System Settings default input/output untouched.

   ![Typeless falls back to the built-in or wired microphone when standby is off and selects Recording Bean Audio 2ch when armed](docs/assets/step-autoswitch.png)

4. **Dictate & Auto-Switch**: Use your normal dictation hotkey. When you disconnect Bluetooth, pause standby, or quit BeanMic, the virtual mic hides automatically and Typeless falls back to your built-in or wired headset mic.

   ![BeanMic menu with battery status, standby controls, meeting recordings, Bluetooth disconnect and settings](docs/assets/step-menu-tour.png)

5. **Offline Meetings & Unbinding**: Record meetings offline with the physical button, then turn off **Hot Standby** before exporting via **Meeting Recordings** (Wi-Fi SoftAP fast transfer or BLE; grant macOS Local Network permission on first Wi-Fi transfer). Whenever you want to return the device to the mobile Feishu app, use **Settings & More → Unbind**.

---

## Privacy & Security

- **100% Local**: No telemetry, no analytics, no remote servers. Live dictation PCM stays strictly in memory.
- **Audited System Boundaries**: `scripts/verify.sh` statically enforces that no global key-posting, system default audio device switching, or test hooks ship in the app bundle.
- **Local Key Storage**: Device binding credentials are stored locally at `~/Library/Application Support/BeanMic/binding.json` with `0600` permissions.

---

## License & Attributions

- BeanMic is licensed under the [MIT License](LICENSE).
- See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for `libopus` (BSD-3-Clause), `RecordingBeanAudio2ch` (GPL-3.0), and community protocol credits.
