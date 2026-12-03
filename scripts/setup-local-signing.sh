#!/bin/bash
set -euo pipefail
umask 077
recho_script_dir="$(cd "$(dirname "$0")" && pwd)"
source "$recho_script_dir/local-signing.sh"
recho_keychain="$(recho_signing_keychain)"
[[ -f "$recho_keychain" ]] || { echo "未找到登录钥匙串：$recho_keychain" >&2; exit 1; }

# A configured signing identity is the single source of truth. Do not create a
# second local certificate merely because a configured identity is unavailable.
if [[ -f "$RECHO_SIGNING_CONFIG" || -n "${ECHO_SIGN_IDENTITY:-}" ]]; then
  recho_existing="$(recho_resolve_signing_identity)"
  printf '已复用项目固定签名身份：%s\n未创建或修改证书。\n' "$recho_existing"
  exit 0
fi

# Never rotate or overwrite an existing certificate automatically. Its private
# key and fingerprint are the continuity boundary for subsequent app updates.
if /usr/bin/security find-certificate -c "$RECHO_LOCAL_SIGNING_NAME" "$recho_keychain" >/dev/null 2>&1; then
  recho_existing="$(recho_resolve_signing_identity "$RECHO_LOCAL_SIGNING_NAME")"
  printf '已复用本地签名身份：%s\n证书指纹：%s\n' "$RECHO_LOCAL_SIGNING_NAME" "$recho_existing"
  exit 0
fi

recho_material="$(mktemp -d /private/tmp/recho-local-signing.XXXXXX)"
trap 'rm -rf "$recho_material"' EXIT
chmod 700 "$recho_material"
cat > "$recho_material/certificate.cnf" <<'CONFIG'
[req]
prompt = no
distinguished_name = subject
x509_extensions = signing
[subject]
CN = Recho Local Code Signing
[signing]
basicConstraints = critical, CA:FALSE
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
CONFIG

# Temporary private materials are inside a mode-700 directory, created under
# umask 077 and removed on all normal/error exits. No private key enters the repo.
/usr/bin/openssl req -new -x509 -newkey rsa:3072 -nodes -sha256 -days 3650 \
  -config "$recho_material/certificate.cnf" \
  -keyout "$recho_material/private.pem" -out "$recho_material/certificate.pem" \
  2>"$recho_material/openssl.log"
# LibreSSL otherwise uses RC2-40 for the certificate bag, and empty PKCS#12
# passwords can be rejected by Security.framework. Use explicit compatible PBE
# and a nonempty ephemeral wrapping password; it is not a macOS login password.
/usr/bin/openssl rand -hex 24 > "$recho_material/wrapping-password"
/usr/bin/openssl pkcs12 -export -name "$RECHO_LOCAL_SIGNING_NAME" \
  -inkey "$recho_material/private.pem" -in "$recho_material/certificate.pem" \
  -certpbe PBE-SHA1-3DES -keypbe PBE-SHA1-3DES -macalg sha1 \
  -out "$recho_material/identity.p12" -passout "file:$recho_material/wrapping-password"
/usr/bin/openssl pkcs12 -in "$recho_material/identity.p12" \
  -passin "file:$recho_material/wrapping-password" -noout

echo "正在建立专用本地签名身份；macOS 可能要求确认登录钥匙串。"
# Only this short-lived container password is passed to security's import API;
# it is never printed or stored in the project. The private key is imported as
# non-extractable and accessible to codesign rather than every app (no -A).
/usr/bin/security import "$recho_material/identity.p12" -k "$recho_keychain" \
  -f pkcs12 -P "$(< "$recho_material/wrapping-password")" -x -T /usr/bin/codesign
# User-domain trust, for this certificate and code-signing policy only. No -d:
# this does not modify the system/admin trust store or any TCC database.
/usr/bin/security add-trusted-cert -r trustRoot -p codeSign \
  -k "$recho_keychain" "$recho_material/certificate.pem"
recho_fingerprint="$(recho_resolve_signing_identity "$RECHO_LOCAL_SIGNING_NAME")"
printf '已建立本地签名身份：%s\n证书指纹：%s\n' "$RECHO_LOCAL_SIGNING_NAME" "$recho_fingerprint"
echo "后续构建会复用此证书。请保留登录钥匙串中的证书和私钥；本脚本不会自动重建已有证书。"
echo "此身份仅用于本机自用/内部测试，不是 Developer ID 或公证分发签名。"
