#!/usr/bin/env bash
###############################################################################
# prepare_onecloud_74.sh  (v2)
# 为玩客云 (onecloud / meson8b / 32位 meson) 把 Armbian 构建抬升到 7.4
#
# v2 变化:
#   - 保留 v1 的版本号抬升 + 由 meson-6.12 生成 meson-7.4
#   - 新增补丁黑名单: 7.4 上打不上 / 不属于 headless 目标的补丁改名 .disabled
#     (Armbian 只应用 .patch 等已知后缀, .disabled 会被自动跳过)
#   - 用 PATCH_PROFILE 选择预设:
#       headless(默认, 无HDMI先跑通)
#       hdmi    (修复后的 6.18 HDMI 补丁集, 39 个补丁全部可干净打上)
#       keepall (仅抬版本不禁用, 会复现 9 fatal)
#
# 可用环境变量覆盖:
#   ONECLOUD_VERSION=7.4-rc4   只给小版本(自动加 v 前缀)
#   KERNEL_MM=7.4             major.minor
#   KERNEL_TAG=v7.4-rc4        直接指定完整 tag (优先于 ONECLOUD_VERSION)
#   BUILD_DIR=build            armbian/build 检出目录(CI 中为 build)
#   PATCH_PROFILE=headless     headless | hdmi | keepall
###############################################################################
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="${BUILD_DIR:-build}"
PROFILE="${PATCH_PROFILE:-hdmi}"
SRC_FAMILY="${BUILD_DIR}/config/sources/families/include/meson_common.inc"
SRC_PATCHDIR="${BUILD_DIR}/patch/kernel/archive/meson-6.12"
DST_PATCHDIR="${BUILD_DIR}/patch/kernel/archive/meson-7.4"
FIXED_PATCHDIR="${SCRIPT_DIR}/patch/kernel/archive/meson-7.4"

# ---- 版本号 ---------------------------------------------------------------
KERNEL_MM="${KERNEL_MM:-7.4}"
if [[ -n "${KERNEL_TAG:-}" ]]; then
  KERNEL_TAG_VAL="${KERNEL_TAG}"
else
  V="${ONECLOUD_VERSION:-7.4-rc4}"
  [[ "${V}" == v* ]] && KERNEL_TAG_VAL="${V}" || KERNEL_TAG_VAL="v${V}"
fi

[[ -f "${SRC_FAMILY}" ]] || { echo "[ERR] 找不到 ${SRC_FAMILY} (BUILD_DIR=${BUILD_DIR})"; exit 1; }
if [[ "${PROFILE}" != "hdmi" ]]; then
  [[ -d "${SRC_PATCHDIR}" ]] || { echo "[ERR] 找不到 ${SRC_PATCHDIR}"; exit 1; }
fi

echo "== 1) 抬升 KERNEL_MAJOR_MINOR / KERNELBRANCH (${KERNEL_MM} / ${KERNEL_TAG_VAL}) =="
# major.minor: 把 current 分支里的 6.12 抬到目标版本
sed -i -E "s|(declare -g KERNEL_MAJOR_MINOR=\")6\\.12(\")|\1${KERNEL_MM}\2|" "${SRC_FAMILY}"
# KERNELBRANCH: 兼容 tag:v6.12.xx(可能带行尾注释) 两种写法
sed -i -E "s|(declare -g KERNELBRANCH=\")tag:v6\\.12[^\"]*(\".*)|\1tag:${KERNEL_TAG_VAL}\2|" "${SRC_FAMILY}"

grep -n 'KERNEL_MAJOR_MINOR\|KERNELBRANCH' "${SRC_FAMILY}" | grep -E "${KERNEL_MM}|${KERNEL_TAG_VAL}" \
  || { echo "[ERR] 版本行替换失败, 请检查 ${SRC_FAMILY} 原文格式"; exit 1; }

# ---- 生成 7.4 补丁目录 ----------------------------------------------------
if [[ "${PROFILE}" == "hdmi" ]]; then
  echo "== 2) PATCH_PROFILE=hdmi: 使用已适配 6.18 的修复补丁集 =="
  if [[ -d "${FIXED_PATCHDIR}" ]]; then
    # 优先: 仓库内置的静态 6.18 补丁集(39 个)
    # CI 中 SCRIPT_DIR 与 BUILD_DIR 同为 build/, FIXED_PATCHDIR 与 DST_PATCHDIR 可能是同一路径,
    # 此时若执行 rm -rf 会先自删补丁集, 因此仅在两者不同路径时才复制。
    FIXED_REAL="$(cd "${FIXED_PATCHDIR}" && pwd -P)"
    DST_PARENT="$(dirname "${DST_PATCHDIR}")"
    mkdir -p "${DST_PARENT}"
    DST_REAL="$(cd "${DST_PARENT}" && pwd -P)/$(basename "${DST_PATCHDIR}")"
    if [[ "${FIXED_REAL}" != "${DST_REAL}" ]]; then
      rm -rf "${DST_PATCHDIR}"
      mkdir -p "${DST_PATCHDIR}"
      cp -a "${FIXED_PATCHDIR}/." "${DST_PATCHDIR}/"
    fi
  else
    # 回退: 由 meson-6.12 生成(其中 0046/0047/0051/0052/0053/0057 已更新为 6.18 适配版),
    # 仅排除 6.18 上无法应用且与玩客云 HDMI 无关的补丁, 得到同样的 39 个补丁。
    echo "   [fallback] 未找到静态 meson-6.18, 由 ${SRC_PATCHDIR} 生成"
    [[ -d "${SRC_PATCHDIR}" ]] || { echo "[ERR] 找不到 ${SRC_PATCHDIR}"; exit 1; }
    rm -rf "${DST_PATCHDIR}"
    mkdir -p "${DST_PATCHDIR}"
    cp -a "${SRC_PATCHDIR}/." "${DST_PATCHDIR}/"
    find "${DST_PATCHDIR}" -maxdepth 1 -name '*.patch.disabled' \
      -exec sh -c 'mv "$1" "${1%.disabled}"' _ {} \; 2>/dev/null || true
    HDMI_FAIL_KEYS=(
      "0008-" "0009-" "0012-" "0016-" "0018-" "0020-" "0023-" "0024-"
      "0026-" "0027-" "0036-" "0060-" "0062-" "0066-" "generic-Revert-pwm"
    )
    # 0060(meson8 hdmi_tx 节点)在 6.18 上失效, 因此 0062(meson8 AO-CEC)引用的
    # <&hdmi_tx> 会悬空, 导致所有 meson8*.dtb 编译报 phandle_references 错误。
    # 0062 只影响 Meson8(S802) 板, 玩客云是 Meson8b, 其 CEC 由 0064 提供。
    for p in "${DST_PATCHDIR}"/*.patch; do
      [[ -e "$p" ]] || continue
      base="$(basename "$p")"
      for k in "${HDMI_FAIL_KEYS[@]}"; do
        if [[ "$base" == *"$k"* ]]; then
          mv "$p" "${p}.disabled"
          break
        fi
      done
    done
  fi
  echo "------------------------------------------------------------------"
  echo "VERSION : ${KERNEL_MM} / ${KERNEL_TAG_VAL}   PROFILE=${PROFILE}"
  echo "PATCHDIR: ${DST_PATCHDIR}"
  echo "生效补丁: $(find "${DST_PATCHDIR}" -maxdepth 1 -name '*.patch' | wc -l | tr -d ' ')"
  echo "已修复的 HDMI 核心补丁: 0046 / 0047 / 0051 / 0052 / 0053 / 0057"
  echo "------------------------------------------------------------------"
  exit 0
fi

echo "== 2) 由 meson-6.12 生成 meson-7.4 =="
rm -rf "${DST_PATCHDIR}"
mkdir -p "${DST_PATCHDIR}"
cp -a "${SRC_PATCHDIR}/." "${DST_PATCHDIR}/"
# 上一轮可能留下的 .disabled 先复位, 保证可重复执行
find "${DST_PATCHDIR}" -name '*.patch.disabled' -exec sh -c 'mv "$1" "${1%.disabled}"' _ {} \; 2>/dev/null || true

echo "== 3.5) 覆盖 0009（7.4 重定基）=="
TARGET_0009="build/patch/kernel/archive/meson-7.4/0009-usb-common-usb-conn-gpio-Fall-back-to-polling-the-GP.patch"
URL_0009="https://raw.githubusercontent.com/rmoyulong/Template/master/patch/0009-usb-common-usb-conn-gpio-Fall-back-to-polling-the-GP.patch"
if curl -fsSL "$URL_0009" -o /tmp/0009_7_4_usb.patch && grep -q "usb_conn_gpio_start_polling" /tmp/0009_7_4_usb.patch; then
  cp /tmp/0009_7_4_usb.patch "$TARGET_0009"
  echo "   0009 已覆盖（rebased for 7.4）"
else
  echo "   [WARN] 0009 下载或校验失败"
fi

# ---- 0052 不再从 rmoyulong/Template 覆盖 ---------------------------------
# 该外部补丁把 max_hdmi_phy_freq 写成 KHz 值(1650000 / 2976000),
# 而 6.18 的 struct meson_drm_soc_limits.max_hdmi_phy_freq 是 Hz,
# meson_vclk.c 直接用 Hz 频率与之比较, 覆盖后会导致所有 HDMI 模式返回 MODE_CLOCK_HIGH。
# 6.18 的正确版本已内置在 patch/kernel/archive/meson-7.4/ (PATCH_PROFILE=hdmi)。

#----- 从6.18分支的6.12库拷贝适配的patch 覆盖 ---------------------------------
curl -fsSL -o build/patch/kernel/archive/meson-6.18/0046-drm-meson-add-Meson8-Meson8b-Meson8m2-specific-vpu_c.patch \
          https://github.com/rmoyulong/armbian_build/raw/refs/heads/6.18/patch/kernel/archive/meson-6.12/0046-drm-meson-add-Meson8-Meson8b-Meson8m2-specific-vpu_c.patch

curl -fsSL -o build/patch/kernel/archive/meson-6.18/0047-drm-meson-Use-24-bits-per-pixel-for-the-framebuffer-.patch \
          https://github.com/rmoyulong/armbian_build/raw/refs/heads/6.18/patch/kernel/archive/meson-6.12/0047-drm-meson-Use-24-bits-per-pixel-for-the-framebuffer-.patch

curl -fsSL -o build/patch/kernel/archive/meson-6.18/0051-drm-meson-Update-meson_vpu_init-to-work-with-Meson8-.patch \
          https://github.com/rmoyulong/armbian_build/raw/refs/heads/6.18/patch/kernel/archive/meson-6.12/0051-drm-meson-Update-meson_vpu_init-to-work-with-Meson8-.patch
		  
curl -fsSL -o build/patch/kernel/archive/meson-6.18/0052-drm-meson-Describe-the-HDMI-PHY-frequency-limits-of-.patch \
          https://github.com/rmoyulong/armbian_build/raw/refs/heads/6.18/patch/kernel/archive/meson-6.12/0052-drm-meson-Describe-the-HDMI-PHY-frequency-limits-of-.patch

curl -fsSL -o build/patch/kernel/archive/meson-6.18/0053-drm-meson-Update-the-HDMI-encoder-for-Meson8-8b-8m2.patch \
          https://github.com/rmoyulong/armbian_build/raw/refs/heads/6.18/patch/kernel/archive/meson-6.12/0053-drm-meson-Update-the-HDMI-encoder-for-Meson8-8b-8m2.patch

curl -fsSL -o build/patch/kernel/archive/meson-6.18/0056-drm-meson-Add-support-for-the-Meson8-8b-8m2-TranSwit.patch \
          https://github.com/rmoyulong/armbian_build/raw/refs/heads/6.18/patch/kernel/archive/meson-6.12/0056-drm-meson-Add-support-for-the-Meson8-8b-8m2-TranSwit.patch	  

curl -fsSL -o build/patch/kernel/archive/meson-6.18/0057-drm-meson-Meson8-Meson8b-Meson8m2-VCLK-HACK.patch \
          https://github.com/rmoyulong/armbian_build/raw/refs/heads/6.18/patch/kernel/archive/meson-6.12/0057-drm-meson-Meson8-Meson8b-Meson8m2-VCLK-HACK.patch

# ---- 补丁黑名单 ------------------------------------------------------------
# 子串匹配补丁文件名, 命中即改名 .disabled 跳过
DISABLE_KEYS=()
if [[ "${PROFILE}" == "headless" ]]; then
  echo "== 4) PATCH_PROFILE=headless: 禁用 HDMI/CVBS 显示链与 6.18 失效补丁 =="
  DISABLE_KEYS=(
    # --- CVBS / 复合视频 phy + drm (0013-0016), 0016 fatal ---
    "0013-" "0014-" "0015-" "0016-"
    # --- 以太网 RMII / rtc 时钟: 9-fatal 中的 clk 组 ---
    # --- 以太网 RMII / rtc 时钟: Meson6/Meson8(非8b) 网卡 glue, 玩客云走 dwmac-meson8b.c 不需要 ---
    # 0018/0026 是失效 .txt 文档; 0020/0023/0027 是代码; 0024 改 meson6_dwmac_init(), 6.18 上 4 hunk 全 FAILED
    "0018-" "0020-" "0023-" "0024-" "0026-" "0027-"
    # --- drm-meson Meson8/8b HDMI 整条 WiP 链 (0045-0064,0066,0067), 含 fatal 的 0047/0053 ---
    "0045-" "0046-" "0047-" "0048-" "0049-" "0050-" "0051-" "0052-"
    "0053-" "0054-" "0055-" "0056-" "0057-" "0058-" "0059-" "0060-"
    "0061-" "0062-" "0063-" "0064-" "0066-" "0067-"
	#6.12 6.18属于冻结库 fix-CVE-2026-98432还不存在
    #"fix-CVE-2026-98432"
    # --- PWM 回退 (主要为显示服务, fatal) ---
    "generic-Revert-pwm"
    # --- 玩客云 DTS 的 HDMI 部分: 驱动链移除后必须连同节点去掉, 否则 dtbs 报 undefined symbol ---
    "onecloud-0002"
  )
elif [[ "${PROFILE}" == "keepall" ]]; then
  echo "== 4) PATCH_PROFILE=keepall: 不禁用任何补丁(仅抬版本, 会复现 9 fatal)"
else
  echo "[ERR] 未知 PATCH_PROFILE=${PROFILE} (headless|hdmi|keepall)"; exit 1
fi

disabled=0
if [[ ${#DISABLE_KEYS[@]} -gt 0 ]]; then
  for p in "${DST_PATCHDIR}"/*.patch; do
    [[ -e "$p" ]] || continue
    base="$(basename "$p")"
    for k in "${DISABLE_KEYS[@]}"; do
      if [[ "$base" == *"$k"* ]]; then
        mv "$p" "${p}.disabled"
        echo "    disable: ${base}"
        disabled=$((disabled+1))
        break
      fi
    done
  done
fi

active=$(find "${DST_PATCHDIR}" -maxdepth 1 -name '*.patch' | wc -l | tr -d ' ')
echo "------------------------------------------------------------------"
echo "VERSION : ${KERNEL_MM} / ${KERNEL_TAG_VAL}   PROFILE=${PROFILE}"
echo "PATCHDIR: ${DST_PATCHDIR}"
echo "禁用补丁: ${disabled}   生效补丁: ${active}"
echo "保留的关键补丁(应为下列功能): USB2-OTG(0007-0012) / TrustZone(0029-0034) / onecloud-0001 DTS"
echo "------------------------------------------------------------------"

#sed -i 's/^avahi-autoipd$/# avahi-autoipd/' build/config/cli/sid/main/packages.additional
