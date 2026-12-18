# Third-Party Notices & Attributions

BeanMic itself is released under the [MIT License](LICENSE). It interacts with or statically links the following third-party open-source components, and benefits from community protocol research:

## 1. libopus (BSD-3-Clause)

- **Project**: Xiph.Org Foundation / Opus Interactive Audio Codec
- **Website**: https://opus-codec.org/
- **Usage**: Statically linked (`libopus.a`) to decode real-time 48 kHz mono Opus frames received over BLE.
- **License**: BSD-3-Clause. The upstream `COPYING` file is copied into `BeanMic.app/Contents/Resources/Opus-LICENSE.txt` at build time.

## 2. RecordingBeanAudio2ch Virtual Audio Driver (GPL-3.0, Separate System Component)

- **Upstream**: [maple-space/open-recording-bean](https://github.com/maple-space/open-recording-bean) (derived from [ExistentialAudio/BlackHole](https://github.com/ExistentialAudio/BlackHole) v0.7.1)
- **License**: **GPL-3.0** (`RecordingBeanAudio.c`) and **GPL-3.0-or-later** (upstream build/test scripts).
- **Separation**: BeanMic does **not** embed or statically link the driver source code. The driver is an independent macOS CoreAudio AudioServerPlugIn installed under `/Library/Audio/Plug-Ins/HAL/RecordingBeanAudio2ch.driver`. `scripts/prepare-driver.sh` fetches a pinned upstream commit, verifies every file against `scripts/driver.sha256`, and builds the driver along with its complete upstream `LICENSE`, `NOTICE.md`, and corresponding source archive.
- **Distribution Note**: If you redistribute prebuilt installers of `RecordingBeanAudio2ch.driver`, you must accompany them with the full GPL-3.0 license text, upstream `NOTICE.md`, and complete corresponding source archive in compliance with GPL-3.0.

## 3. Community Protocol References

- [imraywang/openbean](https://github.com/imraywang/openbean) — BLE protocol documentation and dictation cleanup design reference.
- [noahnan-max/VibeBean](https://github.com/noahnan-max/VibeBean) — Recording state handling and Bluetooth release reference.
- [tacshi/Soundcore](https://github.com/tacshi/Soundcore) — Community Soundcore protocol research.
