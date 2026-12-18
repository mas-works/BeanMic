#!/bin/zsh
# 在当前登录钥匙串生成本机专用的 10 年期自签名代码签名证书「BeanMic Local Signing」。
# 使用固定证书签名后，后续重新编译升级 BeanMic 不会导致 macOS 蓝牙 / 局域网隐私权限失效。
set -euo pipefail

cert_name="BeanMic Local Signing"

if security find-identity -p codesigning 2>/dev/null | grep -Fq "\"$cert_name\""; then
    echo "已存在本机签名证书：$cert_name"
    security find-identity -p codesigning | grep -F "\"$cert_name\""
    exit 0
fi

tmpdir="$(mktemp -d)"
trap 'rm -rf "$tmpdir"' EXIT

cat > "$tmpdir/ext.cnf" <<EOF
[ req ]
distinguished_name = dn
x509_extensions = v3_codesign
prompt = no

[ dn ]
CN = $cert_name

[ v3_codesign ]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "$tmpdir/key.pem" \
    -out "$tmpdir/cert.pem" \
    -days 3650 \
    -config "$tmpdir/ext.cnf" 2>/dev/null

openssl pkcs12 -export -legacy \
    -inkey "$tmpdir/key.pem" \
    -in "$tmpdir/cert.pem" \
    -out "$tmpdir/cert.p12" \
    -passout pass:beanmic-local-tmp 2>/dev/null || \
openssl pkcs12 -export \
    -inkey "$tmpdir/key.pem" \
    -in "$tmpdir/cert.pem" \
    -out "$tmpdir/cert.p12" \
    -passout pass:beanmic-local-tmp 2>/dev/null

security import "$tmpdir/cert.p12" \
    -k "$HOME/Library/Keychains/login.keychain-db" \
    -P beanmic-local-tmp \
    -T /usr/bin/codesign \
    -T /usr/bin/security

echo "已创建并导入本机代码签名证书：$cert_name"
echo "接下来运行 ./scripts/build.sh install 时将自动使用该证书签名。"
