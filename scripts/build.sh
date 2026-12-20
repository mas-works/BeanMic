#!/bin/zsh
set -euo pipefail
cd "${0:A:h}/.."

detect_opus() {
    if [[ -n "${BEANMIC_OPUS_PREFIX:-}" && -f "${BEANMIC_OPUS_PREFIX}/lib/libopus.a" ]]; then
        echo "$BEANMIC_OPUS_PREFIX"
        return
    fi
    if command -v brew >/dev/null 2>&1; then
        local p
        p="$(brew --prefix opus 2>/dev/null || true)"
        if [[ -n "$p" && -f "$p/lib/libopus.a" ]]; then
            echo "$p"
            return
        fi
    fi
    for p in /opt/homebrew/opt/opus /usr/local/opt/opus; do
        if [[ -f "$p/lib/libopus.a" ]]; then
            echo "$p"
            return
        fi
    done
    echo "错误：未找到静态 libopus.a，请先执行 brew install opus（或设置 BEANMIC_OPUS_PREFIX）。" >&2
    exit 1
}

opus="$(detect_opus)"
arch="${BEANMIC_ARCH:-$(uname -m)}"
macos_min="${BEANMIC_MACOS_MIN:-15.0}"
mkdir -p build/modules
flags=(-target "${arch}-apple-macos${macos_min}" -module-cache-path "$PWD/build/modules")

all_sources=(
    Sources/Protocol/*.swift
    Sources/Audio/*.swift
    Sources/Export/*.swift
    Sources/App/*.swift
)
test_sources=(
    Sources/Protocol/*.swift
    Sources/Audio/*.swift
    Sources/Export/*.swift
    Sources/App/Prefs.swift
    Sources/App/HintPanel.swift
    Sources/App/Menu.swift
    Tests/main.swift
)

build_app() {
    local app="build/BeanMic.app"
    mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
    plutil -lint Resources/Info.plist
    plutil -lint Resources/en.lproj/InfoPlist.strings
    plutil -lint Resources/zh-Hans.lproj/InfoPlist.strings
    xcrun swiftc "${flags[@]}" -O "${all_sources[@]}" "$opus/lib/libopus.a" -o build/BeanMicCandidate
    cp Resources/Info.plist "$app/Contents/"
    cp Resources/AppIcon.icns "$app/Contents/Resources/"
    cp Resources/GUIDE.txt "$app/Contents/Resources/"
    rm -rf "$app/Contents/Resources/en.lproj" "$app/Contents/Resources/zh-Hans.lproj"
    cp -R Resources/en.lproj "$app/Contents/Resources/"
    cp -R Resources/zh-Hans.lproj "$app/Contents/Resources/"
    if [[ -f "$opus/COPYING" ]]; then
        cp "$opus/COPYING" "$app/Contents/Resources/Opus-LICENSE.txt"
    fi
    mv build/BeanMicCandidate "$app/Contents/MacOS/BeanMic"
    touch "$app"

    local sign_identity="${BEANMIC_SIGN_IDENTITY:-}"
    if [[ -z "$sign_identity" ]]; then
        if security find-identity -p codesigning 2>/dev/null | grep -Fq '"BeanMic Local Signing"'; then
            sign_identity="BeanMic Local Signing"
        else
            sign_identity="-"
        fi
    fi
    /usr/bin/codesign --force --timestamp=none --sign "$sign_identity" "$app"
    /usr/bin/codesign --verify --deep --strict "$app"
    echo "构建完成    $app（架构：$arch，签名：$sign_identity）"
}

ensure_driver_bundle() {
    local driver_dir="${BEANMIC_DRIVER_DIR:-$PWD/build/driver-bundle}"
    local drv="$driver_dir/build/root/Library/Audio/Plug-Ins/HAL/RecordingBeanAudio2ch.driver"
    if [[ ! -x "$drv/Contents/MacOS/RecordingBeanAudio" ]] \
        || [[ ! -f "$driver_dir/RecordingBeanAudio2ch-1.0.1-source.tar.gz" ]] \
        || [[ ! -f "$driver_dir/LICENSE" ]] \
        || ! (cd "$driver_dir" && /usr/bin/shasum -a 256 -c SHA256SUMS >/dev/null 2>&1) \
        || ! /usr/bin/codesign --verify --deep --strict "$drv" >/dev/null 2>&1
    then
        BEANMIC_DRIVER_OUT="$driver_dir" ./scripts/prepare-driver.sh >&2
    fi
    echo "$driver_dir"
}

build_pkg() {
    build_app
    local version="${BEANMIC_PKG_VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)}"
    local out="${BEANMIC_PKG_OUT:-build/BeanMic.pkg}"
    local driver_dir
    driver_dir="$(ensure_driver_bundle)"
    local driver_src="$driver_dir/build/root/Library/Audio/Plug-Ins/HAL/RecordingBeanAudio2ch.driver"
    local driver_version
    driver_version="$(tr -d '[:space:]' < "$driver_src/Contents/Resources/VERSION")"
    local driver_tarball="$driver_dir/RecordingBeanAudio2ch-${driver_version}-source.tar.gz"
    if [[ ! -f "$driver_tarball" ]]; then
        echo "错误：未找到虚拟声卡对应源码包：$driver_tarball" >&2
        exit 1
    fi

    local app_stage="build/pkg-app-root"
    local app_scripts="build/pkg-app-scripts"
    local app_plist="build/pkg-app-components.plist"
    local app_comp="build/BeanMic-component.pkg"

    local drv_stage="build/pkg-driver-root"
    local drv_scripts="build/pkg-driver-scripts"
    local drv_plist="build/pkg-driver-components.plist"
    local drv_comp="build/RecordingBeanAudio2ch-component.pkg"

    local res_dir="build/pkg-resources"
    local dist="build/distribution.xml"

    rm -rf "$app_stage" "$app_scripts" "$app_plist" "$app_comp" \
        "$drv_stage" "$drv_scripts" "$drv_plist" "$drv_comp" \
        "$res_dir" "$dist" "$out"

    # 1. 构建主程序子包（MIT）
    mkdir -p "$app_stage" "$app_scripts"
    COPYFILE_DISABLE=1 ditto --norsrc "build/BeanMic.app" "$app_stage/BeanMic.app"
    find "$app_stage" -name '._*' -delete
    /usr/bin/xattr -cr "$app_stage" 2>/dev/null || true
    /usr/bin/codesign --verify --deep --strict "$app_stage/BeanMic.app"
    cp "scripts/pkg/app-postinstall" "$app_scripts/postinstall"
    chmod 755 "$app_scripts/postinstall"
    /usr/bin/pkgbuild --analyze --root "$app_stage" "$app_plist" >/dev/null
    # 禁止安装器重定位到 ~/Downloads 里的旧副本，强制固定安装进 /Applications/BeanMic.app。
    /usr/bin/plutil -replace 0.BundleIsRelocatable -bool NO "$app_plist"
    COPYFILE_DISABLE=1 /usr/bin/pkgbuild \
        --root "$app_stage" \
        --scripts "$app_scripts" \
        --component-plist "$app_plist" \
        --identifier "io.github.mas-works.beanmic.pkg" \
        --version "$version" \
        --install-location "/Applications" \
        "$app_comp" >/dev/null

    # 2. 构建虚拟声卡独立驱动子包（GPL-3.0，含 preinstall/postinstall 自动清隔离与按需重载音频服务）
    mkdir -p "$drv_stage/Library/Audio/Plug-Ins/HAL" "$drv_scripts"
    COPYFILE_DISABLE=1 ditto --norsrc "$driver_src" "$drv_stage/Library/Audio/Plug-Ins/HAL/RecordingBeanAudio2ch.driver"
    local staged_drv="$drv_stage/Library/Audio/Plug-Ins/HAL/RecordingBeanAudio2ch.driver"
    find "$drv_stage" -name '._*' -delete
    /usr/bin/xattr -cr "$drv_stage" 2>/dev/null || true
    find "$staged_drv" -type d -exec chmod 755 {} +
    find "$staged_drv" -type f -exec chmod 644 {} +
    chmod 755 "$staged_drv/Contents/MacOS/RecordingBeanAudio" "$staged_drv/Contents/Helpers/check-device"
    if [[ -n "${BEANMIC_DRIVER_SIGN_IDENTITY:-}" ]]; then
        /usr/bin/codesign --force --options runtime --timestamp --sign "$BEANMIC_DRIVER_SIGN_IDENTITY" \
            "$staged_drv/Contents/Helpers/check-device"
        /usr/bin/codesign --force --options runtime --timestamp --sign "$BEANMIC_DRIVER_SIGN_IDENTITY" \
            "$staged_drv"
    fi
    /usr/bin/codesign --verify --deep --strict "$staged_drv"

    cp "scripts/pkg/driver-preinstall" "$drv_scripts/preinstall"
    cp "scripts/pkg/driver-postinstall" "$drv_scripts/postinstall"
    chmod 755 "$drv_scripts/preinstall" "$drv_scripts/postinstall"

    cat > "$drv_plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<array>
	<dict>
		<key>BundleHasStrictIdentifier</key>
		<true/>
		<key>BundleIsRelocatable</key>
		<false/>
		<key>BundleIsVersionChecked</key>
		<true/>
		<key>BundleOverwriteAction</key>
		<string>upgrade</string>
		<key>RootRelativeBundlePath</key>
		<string>Library/Audio/Plug-Ins/HAL/RecordingBeanAudio2ch.driver</string>
	</dict>
</array>
</plist>
EOF

    COPYFILE_DISABLE=1 /usr/bin/pkgbuild \
        --root "$drv_stage" \
        --scripts "$drv_scripts" \
        --component-plist "$drv_plist" \
        --ownership recommended \
        --identifier "io.github.maple-space.RecordingBeanAudio2ch" \
        --version "$driver_version" \
        --install-location "/" \
        "$drv_comp" >/dev/null

    # 3. 准备安装器展示资源与完整组合许可说明（MIT + GPL-3.0 独立聚合分发）
    mkdir -p "$res_dir"
    cp "scripts/pkg/welcome.html" "$res_dir/welcome.html"
    cp "scripts/pkg/conclusion.html" "$res_dir/conclusion.html"
    {
        cat <<'EOF'
豆麦（BeanMic）安装包许可说明
====================================================================

本安装包包含两个独立软件组件，遵循各自开源许可（聚合分发，互不影响许可范围）：

1. 豆麦（BeanMic）主程序（/Applications/BeanMic.app）
   - 开源许可：MIT License（下方第一节）
   - 内嵌第三方库 libopus：BSD-3-Clause

2. Recording Bean Audio 2ch 虚拟声卡驱动（/Library/Audio/Plug-Ins/HAL/RecordingBeanAudio2ch.driver）
   - 开源许可：GNU General Public License v3.0（GPL-3.0，下方第二节）
   - 上游来源：maple-space/open-recording-bean（衍生自 ExistentialAudio/BlackHole）
   - 对应源码：同版本 GitHub Release 随附 RecordingBeanAudio2ch-1.0.1-source.tar.gz

====================================================================
第一节：BeanMic（豆麦）主程序 — MIT License
====================================================================

EOF
        cat "LICENSE"
        cat <<'EOF'

====================================================================
第二节：Recording Bean Audio 2ch 虚拟声卡驱动 — GPL-3.0 License
====================================================================

EOF
        cat "$driver_dir/LICENSE"
    } > "$res_dir/LICENSE.txt"

    # 4. 组装二合一产品安装包（先装主程序，再装并激活虚拟声卡驱动）
    cat > "$dist" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>豆麦（BeanMic）</title>
    <welcome file="welcome.html"/>
    <license file="LICENSE.txt"/>
    <conclusion file="conclusion.html"/>
    <options customize="allow" require-scripts="false" hostArchitectures="${arch}"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <volume-check>
        <allowed-os-versions>
            <os-version min="${macos_min}"/>
        </allowed-os-versions>
    </volume-check>
    <choices-outline>
        <line choice="beanmic"/>
        <line choice="driver"/>
    </choices-outline>
    <choice id="beanmic" title="豆麦（BeanMic）主程序（MIT）" description="将豆麦（BeanMic.app）安装到「应用程序」，支持实时语音输入与离线会议录音导出。" selected="true" enabled="false">
        <pkg-ref id="io.github.mas-works.beanmic.pkg"/>
    </choice>
    <choice id="driver" title="Recording Bean Audio 2ch 虚拟声卡驱动（GPL-3.0）" description="安装专用虚拟麦克风驱动并自动重载系统音频服务，使豆包输入法、Typeless 等应用可立即识别。" selected="true">
        <pkg-ref id="io.github.maple-space.RecordingBeanAudio2ch"/>
    </choice>
    <pkg-ref id="io.github.mas-works.beanmic.pkg" version="${version}">BeanMic-component.pkg</pkg-ref>
    <pkg-ref id="io.github.maple-space.RecordingBeanAudio2ch" version="${driver_version}">RecordingBeanAudio2ch-component.pkg</pkg-ref>
</installer-gui-script>
EOF

    local product_args=(
        --distribution "$dist"
        --resources "$res_dir"
        --package-path "build"
    )
    if [[ -n "${BEANMIC_INSTALLER_SIGN_IDENTITY:-}" ]]; then
        product_args+=(--sign "$BEANMIC_INSTALLER_SIGN_IDENTITY" --timestamp)
    fi
    mkdir -p "$(dirname "$out")"
    COPYFILE_DISABLE=1 /usr/bin/productbuild "${product_args[@]}" "$out" >/dev/null

    if [[ -n "${BEANMIC_DRIVER_SOURCE_OUT:-}" ]]; then
        mkdir -p "$(dirname "$BEANMIC_DRIVER_SOURCE_OUT")"
        cp "$driver_tarball" "$BEANMIC_DRIVER_SOURCE_OUT"
    fi

    rm -rf "$app_stage" "$app_scripts" "$app_plist" "$app_comp" \
        "$drv_stage" "$drv_scripts" "$drv_plist" "$drv_comp" \
        "$res_dir" "$dist"
    echo "打包完成    $out（已内置 Recording Bean Audio 2ch ${driver_version} 驱动与自动激活脚本）"
    echo "对应源码    $driver_tarball"
}

case "${1:-app}" in
test)
    xcrun swiftc "${flags[@]}" -D OFFLINE_TEST "${test_sources[@]}" "$opus/lib/libopus.a" -o build/BeanMicTests
    build/BeanMicTests
    ;;
app)
    build_app
    ;;
pkg)
    build_pkg
    ;;
install)
    build_app
    dest="/Applications/BeanMic.app"
    rm -rf "$dest"
    ditto "build/BeanMic.app" "$dest"
    /usr/bin/codesign --verify --deep --strict "$dest"
    /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$dest"
    echo "已安装      $dest"
    ;;
*)
    echo "用法   ./scripts/build.sh [app|pkg|test|install]"
    exit 2
    ;;
esac
