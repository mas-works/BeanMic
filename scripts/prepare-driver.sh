#!/bin/zsh
# 拉取并校验固定版本的上游虚拟声卡源码（open-recording-bean / GPL-3.0），仅做离线构建与回环自检。
# 本脚本不执行管理员安装，也不重启系统音频服务；构建完成后会生成独立驱动构建目录（供二合一打包或手动安装使用）。
set -euo pipefail
cd "${0:A:h}/.."
root="$PWD"
ref=24353547d81b0b654abb2db94f1f8f450d177a3d

driver_bundle_valid() {
  local dir="$1"
  [[ -d "$dir" ]] || return 1
  [[ -f "$dir/SHA256SUMS" && -f "$dir/LICENSE" && -f "$dir/RecordingBeanAudio2ch-1.0.1-source.tar.gz" ]] || return 1
  local drv="$dir/build/root/Library/Audio/Plug-Ins/HAL/RecordingBeanAudio2ch.driver"
  [[ -x "$drv/Contents/MacOS/RecordingBeanAudio" && -x "$drv/Contents/Helpers/check-device" ]] || return 1
  (cd "$dir" && /usr/bin/shasum -a 256 -c SHA256SUMS >/dev/null 2>&1) || return 1
  /usr/bin/codesign --verify --deep --strict "$drv" >/dev/null 2>&1 || return 1
}

if [[ -n "${BEANMIC_DRIVER_OUT:-}" ]] && driver_bundle_valid "$BEANMIC_DRIVER_OUT"; then
  if [[ -d build/audio-source ]] && (cd build/audio-source && /usr/bin/shasum -a 256 -c "$root/scripts/driver.sha256" >/dev/null 2>&1); then
    echo "复用已校验的虚拟声卡构建目录：$BEANMIC_DRIVER_OUT"
    exit 0
  fi
fi

mkdir -p build/audio-source
if [[ ! -f build/upstream.zip ]]; then
  curl --http1.1 --retry 3 --retry-delay 2 -fsSL --max-time 90 \
    -o build/source.tmp "https://codeload.github.com/maple-space/open-recording-bean/zip/$ref"
  mv build/source.tmp build/upstream.zip
fi

python3 - "$ref" <<'PY'
import pathlib, sys, zipfile, hashlib
with zipfile.ZipFile("build/upstream.zip") as z:
    for row in pathlib.Path("scripts/driver.sha256").read_text().splitlines():
        digest, path = row.split(None, 1)
        path = path.removeprefix("./")
        data = z.read("open-recording-bean-" + sys.argv[1] + "/" + path)
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(path)
        dest = pathlib.Path("build/audio-source", path)
        dest.parent.mkdir(parents=True, exist_ok=True)
        dest.write_bytes(data)
PY

cd build/audio-source
/usr/bin/shasum -a 256 -c "$root/scripts/driver.sha256"
if [[ -n "${BEANMIC_DRIVER_OUT:-}" ]]; then
  target="$BEANMIC_DRIVER_OUT"
  rm -rf "$target" "${target}-release.zip"
else
  target="$root/build/driver-$(date +%Y%m%d-%H%M%S)"
fi
COPYFILE_DISABLE=1 python3 -I tools/recording-bean-audio/build.py --output "$target"
(cd "$target" && /usr/bin/shasum -a 256 -c SHA256SUMS)
echo ""
echo "虚拟声卡离线构建完成：$target"
echo "如需单独手动安装，请查看该目录下的「安装并启用.command」（随附完整 GPL-3.0 许可证与源码包）。"
