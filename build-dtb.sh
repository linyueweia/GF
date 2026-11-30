#!/usr/bin/env bash
#==========================================================================
# DC-A588(fnOS) DTB 云编译 —— 在【官方飞牛内核树】里编板级 DTS
#
# 为什么必须在飞牛内核树里编（lyw-hk 定案，方法论原样移植）：
#   板级 DTS #include 的 SoC 级定义（iommu/时钟/电源域/pinctrl 组）取自内核树，
#   DTB 必须与镜像内核同树 —— 拿厂商 DTB 配飞牛内核，绑定不上。
#
# 树的选择（2026-11-30 用户裁定）：
#   厂商魔改飞牛固件（GB-FNNAS-A588）的内核 = vendor 6.1，不是官方飞牛内核，
#   不能在线更新、GPU 驱动装不上 ⇒ 本仓目标 = 移植到官方飞牛内核体系，
#   即 unifreq/linux-6.18.y（6.18.18.cXXX-trim 的来源树，与 H88K 同一条线）。
#   板级 DTS 已按同厂兄弟板 rk3588-lz-d3588.dts（已上游进本树）的骨架重写：
#   include rk3588-vngpu.dtsi（厂商媒体全家桶）+ rk3588-vgnpu-supply.dtsi，
#   GPU = rockchip,rk3588-mali-csf + arm,mali-valhall、NPU = rockchip,rk3588-rknpu。
#   （vendor 6.1 版 DTS 见 refs/vendor-baseline/，仅留档对照。）
#
# 用法：
#   bash build-dtb.sh                    # clone 树 + 编译 + 输出 dist/*.dtb
#   KERNEL_DIR=/path/to/tree bash build-dtb.sh   # 复用已 clone 的树
#==========================================================================
set -euo pipefail

KERNEL_REPO="${KERNEL_REPO:-https://github.com/unifreq/linux-6.18.y.git}"
KERNEL_BRANCH="${KERNEL_BRANCH:-main}"
KERNEL_DIR="${KERNEL_DIR:-kernel}"
DTS_SRC="${DTS_SRC:-dts/rk3588-dc-a588.dts}"
DTS_NAME="rk3588-dc-a588.dts"
OUT="${OUT:-dist/rk3588-dc-a588.dtb}"

[[ -f "$DTS_SRC" ]] || { echo "✗ 缺 $DTS_SRC"; exit 1; }

echo "==== 1) 准备官方飞牛内核树（unifreq/linux-6.18.y）===="
if [[ ! -d "$KERNEL_DIR/.git" ]]; then
    git clone --depth 1 -b "$KERNEL_BRANCH" "$KERNEL_REPO" "$KERNEL_DIR"
else
    echo "  复用已有树: $KERNEL_DIR"
fi

echo
echo "==== 2) 放入板级 DTS 并登记到 Makefile ===="
DTS_DIR="$KERNEL_DIR/arch/arm64/boot/dts/rockchip"
cp "$DTS_SRC" "$DTS_DIR/$DTS_NAME"
# 板级额外 dtsi（若有）一并带入
for extra_dtsi in dts/*.dtsi; do
    [ -f "$extra_dtsi" ] || continue
    cp -f "$extra_dtsi" "$DTS_DIR/$(basename "$extra_dtsi")"
done
MK="$DTS_DIR/Makefile"
DTB_NAME="${DTS_NAME%.dts}.dtb"          # Makefile 里必须是 .dtb，写成 .dts 会静默不编（踩过）
if grep -q "$DTB_NAME" "$MK"; then
    echo "  Makefile 已有 $DTB_NAME"
else
    echo "dtb-\$(CONFIG_ARCH_ROCKCHIP) += $DTB_NAME" >> "$MK"
    echo "  已追加 Makefile 条目: dtb-\$(CONFIG_ARCH_ROCKCHIP) += $DTB_NAME"
fi

echo
echo "==== 3) 编译 DTB（不需要交叉工具链）===="
MAKE_LOG="$(mktemp)"
( cd "$KERNEL_DIR" && make ARCH=arm64 defconfig >/dev/null && make ARCH=arm64 dtbs -j"$(nproc)" ) 2>&1 | tee "$MAKE_LOG"
echo
echo "---- 本板 DTS 相关的编译告警/错误（若有）----"
grep -nE "dc-a588|dcztl" "$MAKE_LOG" | tail -30 || true
echo "-------------------------------------------------------------"

echo
echo "==== 4) 取出产物 ===="
mkdir -p "$(dirname "$OUT")"
if [[ ! -f "$DTS_DIR/${DTS_NAME%.dts}.dtb" ]]; then
    echo "✗ 没有生成 ${DTS_NAME%.dts}.dtb —— 见上面本板 DTS 的告警/错误"
    grep -nE "Error|error:" "$MAKE_LOG" | head -40 || true
    exit 1
fi
cp "$DTS_DIR/${DTS_NAME%.dts}.dtb" "$OUT"
ls -la "$OUT"
sha256sum "$OUT" | tee "$(dirname "$OUT")/SHA256SUMS"
echo "  ✓ DTB 由官方飞牛内核树编译，SoC 级绑定与内核同源"
echo "  ---- 产物摘要 ----"
dtc -I dtb -O dts "$OUT" 2>/dev/null | grep -o 'rockchip,rk3588-mali-csf\|arm,mali-valhall\|rockchip,rk3588-rknpu\|rockchip,rkv-decoder-v2\|rockchip,rkv-encoder-v2-core\|rockchip,mpp-service' | sort | uniq -c | sed 's/^/    /'
