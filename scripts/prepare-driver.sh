#!/bin/zsh
# 拉取并校验固定版本的上游虚拟声卡源码（open-recording-bean / GPL-3.0），仅做离线构建与回环自检。
# 本脚本不执行管理员安装，也不重启系统音频服务；构建完成后会生成独立安装目录供用户自主安装。
set -euo pipefail
cd "${0:A:h}/.."
root="$PWD"
ref=24353547d81b0b654abb2db94f1f8f450d177a3d

mkdir -p build/audio-source
if [[ ! -f build/upstream.zip ]]; then
  curl -fsSL --max-time 90 -o build/source.tmp "https://codeload.github.com/maple-space/open-recording-bean/zip/$ref"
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
target="$root/build/driver-$(date +%Y%m%d-%H%M%S)"
python3 -I tools/recording-bean-audio/build.py --output "$target"
(cd "$target" && /usr/bin/shasum -a 256 -c SHA256SUMS)
echo ""
echo "虚拟声卡离线构建完成：$target"
echo "如需安装，请查看该目录下的 install.command（会随附完整 GPL-3.0 许可证与源码包）。"
