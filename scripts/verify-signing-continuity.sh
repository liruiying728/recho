#!/bin/bash
set -euo pipefail
recho_script_dir="$(cd "$(dirname "$0")" && pwd)"
source "$recho_script_dir/local-signing.sh"
[[ "$#" == "2" ]] || { echo "用法：bash scripts/verify-signing-continuity.sh FIRST.app SECOND.app" >&2; exit 2; }
recho_identity="$(recho_resolve_signing_identity)"
recho_requirement="$(recho_designated_requirement "$recho_identity")"
recho_expression="${recho_requirement#designated => }"

for recho_app in "$1" "$2"; do
  [[ -d "$recho_app/Contents" ]] || { echo "不是应用包：$recho_app" >&2; exit 1; }
  /usr/bin/codesign --verify --strict -R="${recho_expression}" "$recho_app"
  recho_actual="$(/usr/bin/codesign -d -r- "$recho_app" 2>&1 | /usr/bin/sed -n 's/^[# ]*designated => /designated => /p')"
  [[ "$recho_actual" == "$recho_requirement" ]] || {
    echo "签名规则与固定证书不一致：$recho_app" >&2; exit 1;
  }
done
recho_first_hash="$(/usr/bin/shasum -a 256 "$1/Contents/MacOS/Recho" | /usr/bin/awk '{print $1}')"
recho_second_hash="$(/usr/bin/shasum -a 256 "$2/Contents/MacOS/Recho" | /usr/bin/awk '{print $1}')"
[[ "$recho_first_hash" != "$recho_second_hash" ]] || {
  echo "两份可执行文件完全相同，不能证明跨构建连续性；请使用不同构建。" >&2; exit 1;
}
echo "通过：两份不同可执行文件均匹配同一固定证书、Bundle ID 和签名规则。"
printf '固定证书指纹：%s\n' "$recho_identity"
echo "此检查只证明代码签名身份连续；麦克风、屏幕录制和辅助功能授权是否保留仍需实际升级验证。"
