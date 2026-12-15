#!/usr/bin/env bash
# =============================================================
# stamp-firmware.sh —— 给 sysupgrade 主固件加构建时间戳
#
#   ZWRT 产物通常是 *-squashfs-sysupgrade.bin（原厂包格式）与
#   *-initramfs.itb（内存引导）。只给 sysupgrade 改名，initramfs /
#   factory / manifest 保持原名，刷机文档引用的名字不用动。
#   改名后必须同步 profiles.json 的 name + sha256 并重算 sha256sums，
#   否则 owut / ASU 会指向不存在的旧文件名。
#
#   用法: bash scripts/stamp-firmware.sh <firmware_dir>
#   输出: FW_TS=<时间戳> 写入 GITHUB_ENV（有则写）
# =============================================================

set -uo pipefail

FW="${1:-}"
[ -n "$FW" ] && [ -d "$FW" ] || { echo "::error::用法: $0 <firmware_dir>"; exit 1; }
cd "$FW" || exit 1

# 2026-12-15 14:32:26 → 2026-12-15_143226(Shanghai)
NOW=$(date '+%Y-%m-%d %H:%M:%S')
DATE_PART=${NOW%% *}
TIME_PART=${NOW#* }
TS="${DATE_PART}_${TIME_PART//:/}(Shanghai)"
echo "本次文件名时间戳: ${TS}"
[ -n "${GITHUB_ENV:-}" ] && echo "FW_TS=${TS}" >> "$GITHUB_ENV"

RENAMED=0
ALREADY=0
declare -a PAIRS=()

for f in *-squashfs-sysupgrade*.bin *-squashfs-sysupgrade*.itb; do
  [ -f "$f" ] || continue
  case "$f" in
    *-[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]_[0-9][0-9][0-9][0-9][0-9][0-9]*)
      ALREADY=$((ALREADY + 1)); continue ;;
  esac
  ext="${f##*.}"
  NEW="${f%.${ext}}-${TS}.${ext}"
  if [ -e "$NEW" ]; then
    echo "::warning::${NEW} 已存在，跳过改名"
    continue
  fi
  mv -f -- "$f" "$NEW"
  echo "  $f -> $NEW"
  PAIRS+=("$f" "$NEW")
  RENAMED=$((RENAMED + 1))
done

if [ "$RENAMED" -eq 0 ]; then
  if [ "$ALREADY" -gt 0 ]; then
    echo "文件名已带时间戳（${ALREADY} 个），跳过改名"
  else
    echo "::warning::目录里没有 *-squashfs-sysupgrade*.bin / .itb，本次不改任何文件名"
    echo "目录内容: $(ls | tr '\n' ' ')"
  fi
  exit 0
fi

# profiles.json：递归把 old name 换成 new name 并更新 sha256
if [ -f profiles.json ]; then
  python3 - "${PAIRS[@]}" <<'PY' || echo "::warning::profiles.json 未更新，owut/ASU 可能取不到新固件"
import hashlib, json, sys

args = sys.argv[1:]
pairs = [(args[i], args[i + 1]) for i in range(0, len(args), 2)]
sha = {new: hashlib.sha256(open(new, 'rb').read()).hexdigest() for _, new in pairs}
rename = dict(pairs)

with open('profiles.json', encoding='utf-8') as fp:
    data = json.load(fp)

def walk(node):
    if isinstance(node, dict):
        if node.get('name') in rename:
            new = rename[node['name']]
            node['name'] = new
            if 'sha256' in node:
                node['sha256'] = sha[new]
        for v in node.values():
            walk(v)
    elif isinstance(node, list):
        for v in node:
            walk(v)

walk(data)
with open('profiles.json', 'w', encoding='utf-8') as fp:
    json.dump(data, fp, ensure_ascii=False, indent=2)
PY
fi

# 校验和最后再算：profiles.json 刚改过，先算会自相矛盾
rm -f sha256sums
sha256sum * > sha256sums 2>/dev/null || true

echo "✅ 已给 ${RENAMED} 个 sysupgrade 固件加时间戳 ${TS}，并同步 profiles.json / sha256sums"
exit 0
