#!/usr/bin/env bash
#==========================================================================
# DC-A588(fnOS) DTB 编译 —— 在【飞牛内核树同族的 vendor 6.1 树】里编板级 DTS
#
# 移植自 lyw-hk（H88K 飞牛适配仓）的 build-dtb.sh，方法论完全一致：
#   板级 DTS 必须在【与镜像内核配套的树】里编译。SoC 级定义（iommu 命名、
#   pinctrl 组、时钟/电源域）与哪个树配套，DTB 就必须用哪个树编 ——
#   直接拿厂商 DTB 配飞牛内核 → iommu/时钟/电源域绑定不上
#   （H88K 线实录："DTB 与内核不配套"）。
#
# 树的选择（2026-11-30 指纹鉴定，与 lyw-hk 选 unifreq/linux-6.18.y 同理）：
#   · H88K 的飞牛内核 = unifreq/linux-6.18.y（6.18.18.cXXX-trim）
#     —— 所以 lyw-hk 在 unifreq 树里编。
#   · DC-A588 的飞牛官方固件（GB-FNNAS-A588-EMMC 系列）内核指纹：
#       rockchip,iommu-v2 = 21 处、rockchip,rk3588-iommu = 0 处
#     —— 是 vendor 6.1（RK SDK）家族，不是 unifreq 6.18。
#     对应树 = armbian/linux-rockchip @ rk-6.1-rkr5.1（GG 仓 CI 同款，
#     产物已随 dc-a588-20261130-r35 固件实机启动验证）。
#
# 用法：
#   bash build-dtb.sh                    # clone 树 + 编译 + 输出 dist/*.dtb
#   KERNEL_DIR=/path/to/tree bash build-dtb.sh   # 复用已 clone 的树
#==========================================================================
set -euo pipefail

KERNEL_REPO="${KERNEL_REPO:-https://github.com/armbian/linux-rockchip.git}"
KERNEL_BRANCH="${KERNEL_BRANCH:-rk-6.1-rkr5.1}"
KERNEL_DIR="${KERNEL_DIR:-kernel}"
DTS_SRC="${DTS_SRC:-dts/rk3588-dc-a588.dts}"
DTS_NAME="rk3588-dc-a588.dts"
OUT="${OUT:-dist/rk3588-dc-a588.dtb}"

[[ -f "$DTS_SRC" ]] || { echo "✗ 缺 $DTS_SRC"; exit 1; }

echo "==== 1) 准备内核树（vendor 6.1 = DC-A588 飞牛内核同族）===="
if [[ ! -d "$KERNEL_DIR/.git" ]]; then
    git clone --depth 1 -b "$KERNEL_BRANCH" "$KERNEL_REPO" "$KERNEL_DIR"
else
    echo "  复用已有树: $KERNEL_DIR"
fi

echo
echo "==== 2) 放入板级 DTS 并登记到 Makefile ===="
DTS_DIR="$KERNEL_DIR/arch/arm64/boot/dts/rockchip"
# 板级 dts + dtsi 一并带入（dtsi 含 PMIC 断电属性等板级改造）
for f in dts/*.dts dts/*.dtsi; do
    [[ -f "$f" ]] || continue
    cp -f "$f" "$DTS_DIR/$(basename "$f")"
    echo "  已放入 $(basename "$f")"
done
MK="$DTS_DIR/Makefile"
DTB_NAME="${DTS_NAME%.dts}.dtb"          # Makefile 里必须是 .dtb，写成 .dts 会静默不编（lyw-hk 踩过）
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
echo "  ✓ DTB 由 vendor 6.1 树编译，SoC 级绑定与飞牛内核（vendor 6.1 家族）同源"
echo "  ---- 产物摘要 ----"
dtc -I dtb -O dts "$OUT" 2>/dev/null | grep -c 'iommu@' | sed 's/^/    iommu 节点数: /' || true
dtc -I dtb -O dts "$OUT" 2>/dev/null | grep -c 'rockchip,iommu-v2' | sed 's/^/    iommu-v2 出现: /' || true
