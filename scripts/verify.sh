#!/bin/zsh
# 离线验收：运行全部单元测试、编译签名、冷启动冒烟检查、静态写入接口审计以及环境快照比对。
# 不触发蓝牙连接、全局按键监听、系统默认音频路由变更或真实录音。
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build
bin='build/BeanMic.app/Contents/MacOS/BeanMic'

snapshot() {
  python3 - <<'PY'
from pathlib import Path
import subprocess, json

p = Path.home() / 'Library/Application Support/Typeless/app-settings.json'
if p.exists():
    d = json.loads(p.read_text())
    print("听写快捷键", d.get('featureShortcutBindings', {}).get('dictationMode'))
    mic = d.get('selectedMicrophoneDevice') or {}
    print('Typeless 麦克风', '自动检测' if mic.get('deviceId') == 'default' else mic.get('label'))

try:
    raw = subprocess.check_output(['system_profiler', 'SPAudioDataType', '-json'], stderr=subprocess.DEVNULL)
    devices = json.loads(raw).get('SPAudioDataType', [])
    for row in devices:
        for device in row.get('_items', []):
            for k in sorted(device):
                if k.startswith('coreaudio_default_audio') and device[k] == 'spaudio_yes':
                    print(k, device.get('_name', ''))
except Exception:
    pass

hal = Path('/Library/Audio/Plug-Ins/HAL')
if hal.exists():
    print('系统声卡目录', sorted(x.name for x in hal.glob('*.driver')))
PY
}

snapshot > build/before.txt
./scripts/build.sh test
./scripts/build.sh app
"$bin" --check
"$bin" --smoke

python3 - "$bin" <<'PYCODE'
from pathlib import Path
import subprocess, sys

for path in sorted(Path("Sources").rglob("*.swift")):
    code = path.read_text()
    for marker in ("CGEventPost", ".post(", "UserDefaults", "FileHandle", "URLSession", "NSAppleScript"):
        if marker in code:
            raise SystemExit(f"发现需人工复核的接口   {path}  {marker}")
    if "AudioObjectSetPropertyData" in code:
        if path.name != "Audio.swift":
            raise SystemExit(f"发现未授权的音频写入接口   {path}")
        if code.count("AudioObjectSetPropertyData") != 1:
            raise SystemExit("Audio.swift 中 AudioObjectSetPropertyData 出现次数异常")
        if "AudioObjectSetPropertyData(box, &a, 0, nil, 4, &value)" not in code or "address(kAudioBoxPropertyAcquired)" not in code:
            raise SystemExit("Audio.swift 仅允许写入专用声卡盒子的 kAudioBoxPropertyAcquired")

symbols = subprocess.check_output(["nm", sys.argv[1]], text=True)
if "mockSend" in symbols or "mockNotification" in symbols:
    raise SystemExit("应用包中出现了测试入口")
print("通过    全局写入接口和测试入口检查")
PYCODE

snapshot > build/after.txt
if diff -u build/{before,after}.txt; then
    echo "通过    运行前后系统默认输入输出、声卡目录与输入法配置相同"
else
    echo "本轮设备环境存在变化，请查看对照记录"
    exit 1
fi
echo "通过    所有检查未请求录音豆连接、监听快捷键、使用系统麦克风或安装声卡"
