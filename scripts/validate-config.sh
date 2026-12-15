#!/usr/bin/env bash
# =============================================================
# validate-config.sh —— ZWRT 配置闭环校验（defconfig 之后调用）
#
#   ZWRT 不需要自定义 defconfig：机型包由 target.mk / DEVICE_PACKAGES /
#   target/linux/zte/image/Config.in 自动 select。但 defconfig 会「静默」
#   剔除源码树里不存在的包符号，光靠 make -j 成功不足以说明固件完整。
#   这里在编译前提早点名：
#     1) 机型符号 / .targetinfo 里的 Target-Profile 是否存在
#     2) 全机型必备的 NPU / 加密 / 控制包是否仍被选中
#     3) DEVICE_PACKAGES 闭环（含 -pkg 减项处理）
#     4) WiFi 分组一致性（第 4 参数 wifi6 / wifi7 / nowifi）
#     5) next 分支的 zwrt-ppu-selftest 自检链路提示
#
#   用法: bash scripts/validate-config.sh <openwrt_dir> <profile> <branch> [wifi6|wifi7|nowifi]
# =============================================================

set -uo pipefail

OW="${1:-$PWD}"
PROFILE="${2:-}"
BRANCH="${3:-next}"
WIFI_GROUP="${4:-}"
cd "$OW" || { echo "::error::无法进入 $OW"; exit 1; }

# .config 允许行尾注释，
# 所以不能用 grep -qx 整行匹配，只认「行首符号=值」后接空白或行尾。
has_sym() { grep -qE "^${1}=${2}([[:space:]]|$)" .config; }
has_pkg() { has_sym "CONFIG_PACKAGE_${1}" "$2"; }

if [ -z "$PROFILE" ]; then
  echo "::error::缺 profile 参数"; exit 1
fi
if [ ! -f .config ]; then
  echo "::error::缺 .config —— defconfig 没跑成功，后续校验不可信"; exit 1
fi

FAIL=0

# ---------------------------------------------------------------
# 1) 机型符号
#    README 方式二是单 profile 模式：CONFIG_TARGET_zte_zx279133_DEVICE_<name>=y
#    也兼容 MULTI_PROFILE 模式的 CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_<name>=y
# ---------------------------------------------------------------
echo "===== 机型校验 ====="
if has_sym "CONFIG_TARGET_zte_zx279133_DEVICE_${PROFILE}" y \
   || has_sym "CONFIG_TARGET_DEVICE_zte_zx279133_DEVICE_${PROFILE}" y; then
  echo "✅ 机型符号: ${PROFILE}"
else
  echo "::error::机型 ${PROFILE} 的符号在 defconfig 后被剔除 —— 检查 profile 名称与分支是否匹配"
  grep -E '^CONFIG_TARGET_.*DEVICE_' .config | head -20 || true
  exit 1
fi

if ! has_sym 'CONFIG_TARGET_zte' y || ! has_sym 'CONFIG_TARGET_zte_zx279133' y; then
  echo "::error::目标平台不是 ZTE SoCs / ZX279133 based boards"
  exit 1
fi

TI=tmp/.targetinfo
if [ ! -f "$TI" ]; then
  echo "::error::缺 $TI —— defconfig 没跑成功，后续校验不可信"; exit 1
fi
if ! grep -qx "Target-Profile: DEVICE_${PROFILE}" "$TI"; then
  echo "::error::$TI 里没有 DEVICE_${PROFILE}，机型名或分支不对"
  echo "--- 可用的 Target-Profile（前 30 条）---"
  grep '^Target-Profile: ' "$TI" | head -30
  exit 1
fi
echo "✅ .targetinfo 存在 DEVICE_${PROFILE}"

# ---------------------------------------------------------------
# 2) 全机型必备包（来自 target.mk DEFAULT_PACKAGES 与 image/Config.in 的 select）
# ---------------------------------------------------------------
echo "===== 关键包校验 ====="
MUST="kmod-zte-npu kmod-zte-fnoffload zte-core zx-sec-ctl kmod-npu-tun kmod-nf-flow kmod-nft-offload"
SHOULD="kmod-tls libopenssl-devcrypto autocore luci-app-cpufreq"
MISSING=""
for p in $MUST; do
  if ! has_pkg "$p" y; then
    MISSING="$MISSING $p"
    echo "::error::关键包 ${p} 未启用"
    echo "  1) 元数据记录: $(grep -c "^Package: ${p}\$" tmp/.packageinfo 2>/dev/null || echo 0) 条"
    echo "  2) .config 里: $(grep -E "^(# )?CONFIG_PACKAGE_${p}[= ]" .config 2>/dev/null | head -1 || echo 无)"
  fi
done
if [ -n "$MISSING" ]; then
  echo "::error::缺失:$MISSING —— 多半是 feeds 没装全或 tmp/ 元数据陈旧（rm -rf tmp/ 后重跑 defconfig）"
  FAIL=1
else
  echo "✅ 必备包全部在 .config（${MUST// /, }）"
fi

for p in $SHOULD; do
  has_pkg "$p" y || echo "::warning::${p} 未启用（可选，界面/调优功能可能缺失）"
done

# ---------------------------------------------------------------
# 3) DEVICE_PACKAGES 闭环
#    DEVICE_PACKAGES 经 target-metadata 变成 select DEFAULT_<pkg>；
#    元数据陈旧就指空、包静默消失，直到 image.mk 组装镜像才硬失败。
#    减项处理：-pkg / pkg:variant / ~pkg。
# ---------------------------------------------------------------
echo "===== DEVICE_PACKAGES 闭环 ====="
DEVPKGS=$(awk -v p="DEVICE_${PROFILE}" '
  $0 == "Target-Profile: " p { f = 1; next }
  f && /^Target-Profile:/ { f = 0 }
  f && /^Target-Profile-Packages:/ { sub(/^Target-Profile-Packages:[ \t]*/, ""); print; exit }
' "$TI")

if [ -z "$DEVPKGS" ]; then
  echo "::warning::$TI 里找不到 DEVICE_${PROFILE} 的 Target-Profile-Packages（可能是纯 initramfs 机型）"
else
  REMOVED=" "
  for p in $DEVPKGS; do
    case "$p" in
      -*) rp="${p#-}"; rp="${rp%%:*}"; REMOVED="$REMOVED $rp " ;;
    esac
  done

  MISS_DEV=""; MOD_ONLY=""; SKIP_REMOVED=""; CHK=0
  for p in $DEVPKGS; do
    case "$p" in -*) continue ;; esac
    p=${p%%:*}
    case "$p" in "~"*) p="${p#\~}" ;; esac
    case "$REMOVED" in
      *" $p "*)
        SKIP_REMOVED="$SKIP_REMOVED $p"
        continue
        ;;
    esac
    CHK=$(( CHK + 1 ))
    if has_pkg "$p" y; then
      continue
    elif has_pkg "$p" m; then
      MOD_ONLY="$MOD_ONLY $p"
    else
      MISS_DEV="$MISS_DEV $p"
    fi
  done

  [ -n "$SKIP_REMOVED" ] && echo "ℹ 被 -pkg 减掉、不计入闭环:$SKIP_REMOVED"
  [ -n "$MOD_ONLY" ] && echo "::warning::以下是 =m（只编包不默认安装）:$MOD_ONLY"
  if [ -n "$MISS_DEV" ]; then
    echo "::error::机型 ${PROFILE} 的 DEVICE_PACKAGES 有包没被选中:$MISS_DEV"
    for p in $MISS_DEV; do
      echo "▸ ${p}: 元数据 $(grep -c "^Package: ${p}\$" tmp/.packageinfo 2>/dev/null || true) 条 / 配置符号 $(grep -c "^config PACKAGE_${p}\$" tmp/.config-package.in 2>/dev/null || true) 条"
    done
    echo "::error::根治: rm -rf tmp/ 后重跑 defconfig；临时解: 在 extra.config 补 CONFIG_PACKAGE_<包>=y"
    FAIL=1
  else
    echo "✅ 设备包校验通过（${CHK} 个 DEVICE_PACKAGES 全部能被编出来）"
  fi
fi

# ---------------------------------------------------------------
# 4) WiFi 分组一致性（Wi-Fi 6 / Wi-Fi 7 / 不带 WiFi 三组分开）
#    规则：wifi6 组只走 mt76 栈、wifi7 组只走 ath12k 栈、nowifi 组不引入无线包。
#    Generate .config 已按组无条件补齐各自的 WIFI_FORCE 符号，
#    这里看 defconfig 展开后的存活情况与「串组」痕迹，不硬失败 ——
#    defconfig 是否保留符号由上游源码与机型决定，CI 侧不做机型级裁剪。
#    单一数据源是 configs/profiles-<branch>-{wifi6,wifi7,nowifi}.txt。
# ---------------------------------------------------------------
if [ -n "$WIFI_GROUP" ]; then
  echo "===== WiFi 分组一致性（${WIFI_GROUP}）====="
  WIFI6_STACK="kmod-mt7915e kmod-mt7916-firmware"
  WIFI7_STACK="kmod-ath12k ath12k-firmware-qcn9274"
  COMMON="wpad-openssl zte-wlan-caldata kmod-mac80211 kmod-cfg80211 iw iwinfo"
  WIFI_PKGS="$WIFI6_STACK $WIFI7_STACK $COMMON"
  HIT_WIFI=""
  for p in $WIFI_PKGS; do
    has_pkg "$p" y && HIT_WIFI="$HIT_WIFI $p"
  done

  # 列出某组符号在 .config 里的命中数
  count_hit() {
    local n=0 q
    for q in $1; do has_pkg "$q" y && n=$((n + 1)); done
    echo "$n"
  }
  cross_check() {
    # $1 = 不该出现的栈符号串, $2 = 该栈的名字
    local n
    n="$(count_hit "$1")"
    if [ "$n" -gt 0 ]; then
      echo "::warning::${WIFI_GROUP} 组的 .config 里出现了 ${2} 栈符号（${n} 个），两套无线栈不应混用"
      echo "::warning:: · 多半是用错了 extra-${2}.config 或误勾选；可核对 CONFIG_FILE 与 defconfig 的 WARNING: 汇总"
    else
      echo "✅ ${WIFI_GROUP} 组未混入 ${2} 栈符号"
    fi
  }
  core_check() {
    # $1 = 本组核心符号串, $2 = 栈名字
    local n
    n="$(count_hit "$1")"
    if [ "$n" -eq 0 ]; then
      echo "::warning::defconfig 后未检出 ${2} 核心驱动符号"
      echo "::warning:: · CI 侧已按组强制写入 WIFI_FORCE 符号，被剔除属上游机型/源码行为，不做机型特判"
      echo "::warning:: · 可核对 tmp/.targetinfo 的 Target-Profile-Packages 与 defconfig 的 WARNING: 汇总"
    else
      echo "✅ ${WIFI_GROUP} 组无线栈已装配（命中 ${n} 个核心符号）"
    fi
    [ -n "$HIT_WIFI" ] && echo "  无线包明细:$HIT_WIFI"
  }

  case "$WIFI_GROUP" in
    nowifi)
      if [ -n "$HIT_WIFI" ]; then
        echo "::warning::不带 WiFi 机型的 .config 里出现了无线包:$HIT_WIFI"
        echo "::warning::多半是用错了 extra-wifi6/wifi7.config 或误勾选；这些包会被 defconfig 剔除或徒增镜像体积"
      else
        echo "✅ 不带 WiFi 机型未引入无线包"
      fi
      ;;
    wifi6)
      cross_check "$WIFI7_STACK" "wifi7"
      core_check "kmod-mt7915e wpad-openssl" "mt76"
      ;;
    wifi7)
      cross_check "$WIFI6_STACK" "wifi6"
      core_check "kmod-ath12k wpad-openssl" "ath12k"
      ;;
    *)
      echo "::warning::未知的 WiFi 分组 '$WIFI_GROUP'，跳过一致性检查"
      ;;
  esac
fi

# ---------------------------------------------------------------
# 5) next 分支（ZFP V4.0）自检链路
#    CI 跑不了实机自检，只能静态确认包被选中，并在 Summary 里给出实机命令。
# ---------------------------------------------------------------
if [ "$BRANCH" = "next" ]; then
  echo "===== ZFP V4.0 自检链路 ====="
  if grep -qE '^CONFIG_PACKAGE_(zte-core|zwrt-ppu-selftest)=y' .config; then
    echo "✅ zte-core / zwrt-ppu-selftest 链路在 .config 里"
  else
    echo "::warning::next 分支未检出自检相关包符号，刷机后请确认 /usr/sbin/zwrt-ppu-selftest 是否存在"
  fi
  {
    echo "### 实机自检（刷机后执行，CI 无法替代）"
    echo ""
    echo '```bash'
    echo 'zwrt-ppu-selftest --all'
    echo 'zwrt-ppu-selftest --all --json'
    echo '```'
    echo ""
    echo "> 提 Issue 前请按 README 跑完 9 大测试域并自行脱敏（SN / LOID / PPPoE / 公网 IP / MAC 后三段）。"
  } >> "${GITHUB_STEP_SUMMARY:-/dev/null}" 2>/dev/null || true
fi

echo "CONFIG_TARGET_BOARD=$(grep '^CONFIG_TARGET_BOARD=' .config | cut -d'\"' -f2)"
echo "CONFIG_TARGET_SUBTARGET=$(grep '^CONFIG_TARGET_SUBTARGET=' .config | cut -d'\"' -f2)"

if [ "$FAIL" -ne 0 ]; then
  echo "::error::配置校验未通过，终止构建（避免几小时后报不相干的错）"
  exit 1
fi
echo "✅ 配置校验全部通过"
exit 0
