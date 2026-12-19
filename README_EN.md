# BeanMic — Real-Time Mac Microphone Bridge for Anker soundcore Work (D3200)

[![macOS CI](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml/badge.svg)](https://github.com/mas-works/BeanMic/actions/workflows/ci.yml)
[![Release](https://img.shields.io/github/v/release/mas-works/BeanMic?label=Download)](https://github.com/mas-works/BeanMic/releases/latest)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)

[中文文档](README.md) · [Install in 3 Minutes](#install-in-3-minutes) · [Setup Guide](#setup-guide-for-feishu-edition-d3200-0500-firmware) · [Highlights](#highlights) · [Privacy](#privacy--security)

> **At a Glance**: Turn your **Anker AI Voice Recorder / soundcore Work (D3200, including China Feishu-edition stock `04.92` / `05.00` firmware, no flashing)** into a dual-purpose macOS companion:
> 1. **Real-Time Voice Dictation**: Use the recorder as a live wireless microphone with **Typeless**, **Doubao IME**, **Superwhisper**, or any Mac dictation app—keep your existing hotkeys and clean up temporary clips automatically;
> 2. **Keep Offline Meeting Recording & Fast Export**: Continue recording offline meetings with the physical button, then pull lossless Ogg Opus audio over **Wi-Fi SoftAP fast transfer** or BLE, with optional one-click Feishu Minutes upload via `lark-cli`.

![16.5-second BeanMic demo showing Bluetooth connection, automatic authentication and mic switching, dictation, Wi-Fi export, the Feishu Minutes web upload option and return to the Mac microphone](docs/assets/demo.gif)

![How BeanMic decodes the live BLE stream locally for dictation and exports offline recordings over Wi-Fi or Bluetooth](docs/assets/hero-overview.png)

> **Disclaimer**: BeanMic is a personal, non-commercial open-source utility for macOS 15.0+ (macOS 14.2+ via source build). Product names such as Anker, soundcore Work, Typeless, Feishu/Lark, and Doubao IME are referenced solely to describe compatibility. This project is not affiliated with or endorsed by any vendor.

---

## Install in 3 Minutes

### Double-Click Installer (Recommended — No Xcode, Homebrew, or Terminal Needed)

![Double-click BeanMic.pkg, click Open Anyway in Privacy and Security, and install automatically into Applications](docs/assets/step-open-app.png)

1. **Install the Virtual Audio Driver (One-Time)**:
   Download and run the upstream universal installer (GPL-3.0, Apple Silicon + Intel):
   👉 **[RecordingBeanAudio2ch-1.0.1-universal.pkg](https://github.com/maple-space/open-recording-bean/releases/tag/audio-v1.0.1)**
2. **Double-Click `BeanMic.pkg` & Allow in System Settings**:
   Download **`BeanMic.pkg`** from **[Releases](https://github.com/mas-works/BeanMic/releases/latest)** and double-click it:
   - Click **Done** on the unsigned installer warning → open **System Settings → Privacy & Security** → scroll to the bottom and click **Open Anyway** → confirm **Open Anyway**;
   - Follow **Continue → Install** to install automatically into `/Applications` (displays as **BeanMic** in English macOS, **豆麦** in Simplified Chinese macOS).
3. **Launch & Grant Bluetooth**:
   Open **BeanMic** from Applications or Spotlight (no second Gatekeeper prompt needed) and allow Bluetooth permission.

<details>
<summary><strong>Fallback if using the portable .zip archive</strong></summary>

```bash
xattr -cr /Applications/BeanMic.app
```

</details>

<details>
<summary><strong>Developers / Intel Mac / macOS 14.2+: Build from Source</strong></summary>

Requires Xcode Command Line Tools (`xcode-select --install`) and Homebrew `opus` (`brew install opus`):

```bash
./scripts/prepare-driver.sh          # Optional: build verified driver installer locally
./scripts/setup-local-signing.sh     # Recommended: stable local cert so rebuilds keep macOS TCC grants
./scripts/verify.sh                  # Run all 207 offline tests + static audit + build
./scripts/build.sh install           # Install to /Applications/BeanMic.app
```

*(For macOS 14.2–14.x, prefix build commands with `BEANMIC_MACOS_MIN=14.2`.)*

</details>

---

## Setup Guide for Feishu-Edition D3200 (`05.00` Firmware)

![Firmware 05.00 pairing guide showing mobile sync and unbinding, case button confirmation and automatic authentication on reconnect](docs/assets/step-bind.png)

1. **Unbind from the Mobile Feishu App** *(firmware `05.00` has a single binding slot and wipes existing clips when switching accounts — sync important meetings first; skip if on `04.92`)*.
2. **Bind to Your Mac**: Place the recorder coin **inside its charging case** (contacts seated), click **BeanMic → Find & Connect → Bind to This Mac**, then press the physical button on the charging case once within 60 seconds. Subsequent reconnects authenticate automatically.
3. **Select Virtual Mic Once**: While BeanMic is armed, select **`Recording Bean Audio 2ch`** inside **Typeless** (or your preferred dictation app) and close Settings. Leave macOS System Settings default input/output untouched.

   ![Typeless falls back to the built-in or wired microphone when standby is off and selects Recording Bean Audio 2ch when armed](docs/assets/step-autoswitch.png)

4. **Dictate & Auto-Switch**: Use your normal dictation hotkey. After your first utterance, Smart Hot-Standby kicks in (~0.06 s response on subsequent turns). When you disconnect Bluetooth, pause standby, or quit BeanMic, the virtual mic hides automatically and Typeless falls back to your built-in or wired headset mic.

   ![BeanMic menu with battery status, standby controls, meeting recordings, Bluetooth disconnect and settings](docs/assets/step-menu-tour.png)

5. **Offline Meetings, Feishu Minutes & Unbinding**: Record meetings offline with the physical button, then turn off **Hot Standby** before exporting via **Meeting Recordings** (Wi-Fi SoftAP fast transfer or BLE; grant macOS Local Network permission on first Wi-Fi transfer). After exporting to local `.ogg`, click **Open Feishu Minutes Web Upload** to open Feishu Minutes and reveal the exported file in Finder for drag-and-drop upload (works for every account with zero setup; advanced users with `lark-cli` logged in can also auto-upload). Whenever you want to return the device to the mobile Feishu app, use **Settings & More → Unbind**.

---

## Highlights

- **Real-Time BLE Microphone (No Firmware Flashing)**: Streams encrypted real-time audio over BLE → in-memory AES-CTR decryption → 48 kHz Opus decoding → outputs exclusively to `Recording Bean Audio 2ch`. Never touches macOS default input/output devices or wired headsets.
- **No Global Keylogging — Works with Any Dictation App**: Uses CoreAudio process-level audio monitoring to detect when your dictation app opens the virtual mic.
- **Automatic Virtual Mic Hot-Plug**: Toggles the dedicated `AudioBox` (`kAudioBoxPropertyAcquired`) automatically so you never have to switch microphones manually.
- **Smart Hot-Standby (~0.06 s Subsequent Response)**: Zero idle battery draw on connect; after your first utterance, keeps a warm stream with configurable idle auto-sleep (15 / 20 / 30 min / off), 90 min safety cap, and sleep auto-cleanup.
- **Strict Temp-Clip Ownership & Cleanup Verification**: Verifies before/after catalog snapshots, acknowledgments, frame headers, duration tolerance, and post-delete directory readback—never touches existing meeting recordings.
- **Native `05.00+` Local Binding & Offline Wi-Fi SoftAP Export**: Physical case-button binding (`0B/87 → 0B/88`), monotonic-timestamp reconnect auth (`0B/8B`), pure Swift RFC 7845 Ogg Opus muxing (`~/Library/Application Support/BeanMic/Exports`), Wi-Fi SoftAP + WSS fast transfer, and optional `lark-cli` Feishu Minutes upload.

### Compatibility

| Component | Status | Notes |
|---|---|---|
| macOS | macOS 15.0+ (Apple Silicon & Intel) | Prebuilt Apple Silicon zip in Releases; Intel or macOS 14.2+ supported via source build |
| Firmware `04.92` | ✅ Hardware Verified | Works without local binding |
| Firmware `05.00` | ✅ Hardware Verified | Requires unbinding mobile app & local case-button binding; full feature support |
| Other D3200 Firmware | 🧪 Experimental | Enable **"Allow unverified firmware (Experimental)"** in Settings |

---

## Privacy & Security

- **100% Local**: No telemetry, no analytics, no remote servers. Live dictation PCM stays strictly in memory.
- **Audited System Boundaries**: `scripts/verify.sh` statically enforces that no global key-posting, system default audio device switching, or test hooks ship in the app bundle.
- **Local Key Storage**: Device binding credentials are stored locally at `~/Library/Application Support/BeanMic/binding.json` with `0600` permissions.

---

## License & Attributions

- BeanMic is licensed under the [MIT License](LICENSE).
- See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for `libopus` (BSD-3-Clause), `RecordingBeanAudio2ch` (GPL-3.0), and community protocol credits.
