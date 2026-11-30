#!/usr/bin/env bash
#==========================================================================
# DC-A588(fnOS/官方飞牛内核树) DTB 硬门禁 —— 板级判据逐条断言，红一条即 fail
#
# 判据来源（全部有出处，见 docs/DC-A588-fnOS-配方.md）：
#   · 2026-11-30 实机事故：/chosen 继承 bootargs 硬编码 root=PARTUUID
#     ⇒ 刷机后挂根失败进 initramfs 急救 shell（GG 仓 /delete-property/ 修复）
#   · 官方飞牛内核（unifreq 6.18 trim）口径：无 fiq-debugger、无 /memory
#     （u-boot fdt_fixup_memory 注入）、GPU = arm,mali-valhall-csf、
#     厂商媒体模块 of_match = mpp-service / rkv-decoder-v2 / rknpu 等
#   · WiFi AP6275P 走 PCIe（pcie2x1l0@fe170000 + PERST#=GPIO1_B4
#     + rockchip,skip-scan-in-resume）
#   · PMIC rk806 + system-power-controller（poweroff 真断电）
#   · 千兆口 EEE：eee-broken-1000t（RTL8211F + stmmac 静默丢包，H88K 实机踩过）
#==========================================================================
set -euo pipefail

DTB="${1:?用法: verify-a588-dts.sh <dtb 路径>}"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

fail() { echo "✗ $*" >&2; FAILS=$((FAILS+1)); }
ok()   { echo "  ✓ $*"; }
FAILS=0

dtc -I dtb -O dts "$DTB" -o "$WORK/board.dts" 2>/dev/null
DTS="$WORK/board.dts"
have() { grep -q "$1" "$DTS"; }
node() { sed -n "/$1 {/,/^\t};/p" "$DTS"; }

echo "==== DC-A588 DTB 硬门禁（官方飞牛内核树版）：$DTB ===="

# ---------- ① 身份 ----------
grep -q 'model = "DCZTL DC A588"' "$DTS" && ok "model = DCZTL DC A588" || fail "model 不符"
grep -q 'dcztl,dc-a588' "$DTS" && ok "compatible = dcztl,dc-a588" || fail "缺 compatible dcztl,dc-a588"

# ---------- ② /chosen：无 bootargs + stdout-path 指向 uart2 ----------
CH="$(node '^\tchosen')"
if echo "$CH" | grep -q 'bootargs'; then
    fail "/chosen 仍带 bootargs（挂根事故根因）"
else
    ok "/chosen 无 bootargs（root 交给引导器现场取 UUID）"
fi
echo "$CH" | grep -q 'stdout-path' && ok "stdout-path 在位" || fail "缺 stdout-path"

# ---------- ③ 控制台链：uart2 okay，无 fiq-debugger ----------
if node 'serial@feb50000' | grep -q 'status = "okay"'; then
    ok "uart2@feb50000 okay（串口 console 在位）"
else
    fail "uart2 未 okay（/dev/ttyS2 不出现）"
fi
if grep -q 'fiq-debugger' "$DTS"; then
    fail "出现 fiq-debugger（官方飞牛链路不应有；vendor 遗留）"
else
    ok "无 fiq-debugger（官方飞牛树口径）"
fi

# ---------- ④ WiFi AP6275P（PCIe 链路）----------
PCIE_WIFI="$(node 'pcie@fe170000')"
if [[ -n "$PCIE_WIFI" ]]; then
    echo "$PCIE_WIFI" | grep -q 'status = "okay"' && ok "pcie2x1l0@fe170000 okay（WiFi PCIe 宿主）" \
        || fail "pcie2x1l0@fe170000 未 okay（WiFi 网卡不会出现）"
    echo "$PCIE_WIFI" | grep -q 'skip-scan-in-resume' && ok "skip-scan-in-resume 在位" \
        || fail "缺 rockchip,skip-scan-in-resume"
    echo "$PCIE_WIFI" | grep -q 'reset-gpios' && ok "PERST# 复位脚在位" \
        || fail "pcie2x1l0 缺 reset-gpios（卡不枚举）"
else
    fail "缺 pcie@fe170000 节点（WiFi PCIe 宿主）"
fi

# ---------- ⑤ GPU / NPU / 媒体：官方飞牛模块 of_match 口径 ----------
for s in "arm,mali-valhall-csf" "rockchip,rk3588-rknpu" "rockchip,mpp-service" \
         "rockchip,rkv-decoder-v2" "rockchip,rga3_core0" "rockchip,rkv-encoder-v2-core"; do
    N=$(grep -c "$s" "$DTS" || true)
    [[ "$N" -ge 1 ]] && ok "$s ×$N（树外模块 match 得上）" || fail "缺 $s（对应硬件不会起来）"
done
if node 'gpu@fb000000' | grep -q 'status = "okay"'; then
    ok "gpu@fb000000 okay"
else
    fail "gpu@fb000000 未 okay"
fi
for a in fdab0000 fdac0000 fdad0000; do
    node "npu@$a" | grep -q 'status = "okay"' && ok "npu@$a okay" || fail "npu@$a 未 okay"
done

# ---------- ⑥ 显示 ----------
node 'vop@fdd90000' | grep -q 'status = "okay"' && ok "vop okay" || fail "vop 未 okay"
node 'hdmi@fde80000' | grep -q 'status = "okay"' && ok "hdmi0 okay" || fail "hdmi0 未 okay"
node 'hdmi@fdea0000' | grep -q 'status = "okay"' && ok "hdmi1 okay" || fail "hdmi1 未 okay"
grep -q 'hdmi_receiver' "$DTS" && ok "hdmirx（HDMI IN）在位" || fail "缺 hdmirx"
grep -q 'vp0_out_hdmi0\|vp1_out_hdmi1' "$DTS" \
    && ok "vp0/vp1→hdmi0/1 显示链在位" || fail "vop→hdmi 显示链未接"

# ---------- ⑦ 网络 ----------
GM="$(node 'ethernet@fe1b0000')"
echo "$GM" | grep -q 'rgmii-rxid' && ok "gmac0 rgmii-rxid" || fail "gmac0 非 rgmii-rxid"
echo "$GM" | grep -q 'tx_delay' && ok "gmac0 tx_delay 在位" || fail "gmac0 缺 tx_delay"
have 'eee-broken-1000t' && ok "eee-broken-1000t 在位" || fail "缺 eee（千兆口静默丢包）"
node 'pcie@fe180000' | grep -q 'status = "okay"' && ok "pcie2x1l1 okay（RTL8111）" \
    || fail "pcie2x1l1 未 okay"

# ---------- ⑧ 存储 ----------
node 'mmc@fe2e0000' | grep -q 'mmc-hs400-enhanced-strobe' && ok "eMMC hs400es" \
    || fail "sdhci 缺 hs400es"
node 'mmc@fe2c0000' | grep -q 'status = "okay"' && ok "sdmmc okay" || fail "sdmmc 未 okay"
node 'can@fea50000' | grep -q 'status = "okay"' && ok "can0 okay（真件口径）" || fail "can0 未 okay"
node 'can@fea60000' | grep -q 'status = "disabled"' && ok "can1 disabled（真件口径）" || fail "can1 应为 disabled"

# ---------- ⑨ USB ----------
node 'usb@fc000000' | grep -q 'dr_mode = "host"' && ok "USB3.0#1 host" \
    || fail "usb_host0_xhci 非 host"

# ---------- ⑩ PMIC / 时钟 / 音频 ----------
have 'system-power-controller' && ok "PMIC system-power-controller（poweroff 真断电）" \
    || fail "缺 system-power-controller"
have 'haoyu,hym8563' && ok "RTC hym8563 在位" || fail "缺 RTC"
have 'everest,es8388' && ok "es8388 音频在位" || fail "缺 es8388"
node 'can@fea50000' | grep -q 'status = "okay"' && ok "can0 okay" || true

# ---------- ⑪ /memory 不得出现（lyw-hk T6 口径：u-boot 注入）----------
if grep -q 'device_type = "memory"' "$DTS"; then
    fail "出现 /memory 节点（官方口径由 u-boot fdt_fixup_memory 注入，写死属多余）"
else
    ok "无 /memory 节点（与官方 T6 口径一致）"
fi

# ---------- ⑫ 挂根/控制台复合门禁 ----------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$SCRIPT_DIR/console-rootfs-gate.py" ]]; then
    if python3 "$SCRIPT_DIR/console-rootfs-gate.py" "$DTB" >/dev/null 2>&1; then
        ok "console-rootfs-gate 通过"
    else
        python3 "$SCRIPT_DIR/console-rootfs-gate.py" "$DTB" || true
        fail "console-rootfs-gate 未通过"
    fi
fi

echo
if [[ "$FAILS" -eq 0 ]]; then
    echo "✓ 全部硬门禁通过"
else
    echo "✗ 失败 $FAILS 条" >&2
    exit 1
fi
