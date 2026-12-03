#!/bin/bash
# Shared signing policy for this private, locally maintained app.
# Public certificate fingerprints may be printed; private key material must not be.
RECHO_LOCAL_SIGNING_NAME="Recho Local Code Signing"
RECHO_BUNDLE_ID="com.lry.recho"
RECHO_SIGNING_CONFIG="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/SIGNING_IDENTITY"

recho_signing_keychain() {
  printf '%s\n' "${ECHO_SIGN_KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}"
}

recho_resolve_signing_identity() {
  local requested
  local keychain identities matches count
  if [[ "$#" -gt 0 ]]; then
    requested="$1"
  elif [[ -n "${ECHO_SIGN_IDENTITY:-}" ]]; then
    requested="$ECHO_SIGN_IDENTITY"
  elif [[ -f "$RECHO_SIGNING_CONFIG" ]]; then
    requested="$(/usr/bin/tr -d '[:space:]' < "$RECHO_SIGNING_CONFIG")"
    if [[ ! "$requested" =~ ^[[:xdigit:]]{40}$ ]]; then
      echo "SIGNING_IDENTITY 必须只包含一条公开的 40 位证书指纹。" >&2
      return 1
    fi
  else
    requested="$RECHO_LOCAL_SIGNING_NAME"
  fi
  keychain="$(recho_signing_keychain)"
  if [[ "$requested" == "-" ]]; then
    echo "拒绝临时签名：请先运行 bash scripts/setup-local-signing.sh。" >&2
    return 1
  fi
  if [[ ! -f "$keychain" ]]; then
    echo "未找到签名钥匙串：$keychain" >&2
    return 1
  fi
  identities="$(/usr/bin/security find-identity -v -p codesigning "$keychain")" || return 1
  matches="$(printf '%s\n' "$identities" | /usr/bin/awk -v requested="$requested" '
    length($2) == 40 && $2 !~ /[^[:xdigit:]]/ {
      label = $0
      sub(/^[^"]*"/, "", label)
      sub(/"[[:space:]]*$/, "", label)
      if (label == requested || toupper($2) == toupper(requested)) print toupper($2)
    }')"
  count="$(printf '%s\n' "$matches" | /usr/bin/awk 'NF { count++ } END { print count+0 }')"
  if [[ "$count" != "1" ]]; then
    echo "需要唯一有效的签名身份“${requested}”，当前匹配 ${count} 个。" >&2
    echo "初次配置请运行 bash scripts/setup-local-signing.sh；不会自动改用临时签名。" >&2
    return 1
  fi
  printf '%s\n' "$matches"
}

recho_designated_requirement() {
  local fingerprint="$1"
  local expression canonical
  [[ "$fingerprint" =~ ^[[:xdigit:]]{40}$ ]] || return 1
  expression="identifier \"$RECHO_BUNDLE_ID\" and certificate leaf = H\"$fingerprint\""
  canonical="$(/usr/bin/csreq -r="${expression}" -t)" || return 1
  printf 'designated => %s\n' "$canonical"
}
