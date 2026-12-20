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
- **Separation & Aggregate Packaging**: BeanMic does **not** embed or statically link the driver source code into `BeanMic.app`. The driver is an independent macOS CoreAudio AudioServerPlugIn installed under `/Library/Audio/Plug-Ins/HAL/RecordingBeanAudio2ch.driver`, communicating with `BeanMic.app` solely through public macOS CoreAudio HAL APIs. For installation convenience, `scripts/build.sh pkg` builds an aggregate `productbuild` installer (`BeanMic.pkg`) containing two separate component packages (`io.github.mas-works.beanmic.pkg` under MIT and `io.github.maple-space.RecordingBeanAudio2ch` under GPL-3.0). `scripts/prepare-driver.sh` fetches a pinned upstream commit, verifies every file against `scripts/driver.sha256`, and builds the driver along with its complete upstream `LICENSE`, `NOTICE.md`, and corresponding source archive.
- **GPL-3.0 Distribution Compliance**: Every release distributing the aggregate `BeanMic.pkg` installer includes the full GPL-3.0 `LICENSE` text and upstream `NOTICE.md` inside both the driver bundle and the installer license panel, and publishes the matching complete corresponding source archive (`RecordingBeanAudio2ch-1.0.1-source.tar.gz`) alongside `BeanMic.pkg` on the same GitHub Release page.

## 3. Community Protocol References

- [imraywang/openbean](https://github.com/imraywang/openbean) — BLE protocol documentation and dictation cleanup design reference.
- [noahnan-max/VibeBean](https://github.com/noahnan-max/VibeBean) — Recording state handling and Bluetooth release reference.
- [tacshi/Soundcore](https://github.com/tacshi/Soundcore) — Community Soundcore protocol research.
