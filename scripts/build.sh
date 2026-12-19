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

build_pkg() {
    build_app
    local version="${BEANMIC_PKG_VERSION:-$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)}"
    local out="${BEANMIC_PKG_OUT:-build/BeanMic.pkg}"
    local stage="build/pkg-root"
    local plist="build/pkg-components.plist"
    local comp="build/BeanMic-component.pkg"
    local dist="build/distribution.xml"
    rm -rf "$stage" "$plist" "$comp" "$dist" "$out"
    mkdir -p "$stage"
    ditto "build/BeanMic.app" "$stage/BeanMic.app"
    /usr/bin/pkgbuild --analyze --root "$stage" "$plist" >/dev/null
    # 禁止安装器重定位到 ~/Downloads 里的旧副本，强制固定安装进 /Applications/BeanMic.app。
    /usr/bin/plutil -replace 0.BundleIsRelocatable -bool NO "$plist"
    /usr/bin/pkgbuild \
        --root "$stage" \
        --component-plist "$plist" \
        --identifier "io.github.mas-works.beanmic.pkg" \
        --version "$version" \
        --install-location "/Applications" \
        "$comp" >/dev/null
    cat > "$dist" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>豆麦（BeanMic）</title>
    <options customize="never" require-scripts="false" hostArchitectures="${arch}"/>
    <domains enable_localSystem="true"/>
    <choices-outline>
        <line choice="beanmic"/>
    </choices-outline>
    <choice id="beanmic" title="豆麦（BeanMic）">
        <pkg-ref id="io.github.mas-works.beanmic.pkg"/>
    </choice>
    <pkg-ref id="io.github.mas-works.beanmic.pkg" version="${version}">BeanMic-component.pkg</pkg-ref>
</installer-gui-script>
EOF
    /usr/bin/productbuild \
        --distribution "$dist" \
        --package-path "build" \
        "$out" >/dev/null
    rm -rf "$stage" "$plist" "$comp" "$dist"
    echo "打包完成    $out"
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
