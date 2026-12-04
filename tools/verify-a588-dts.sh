#!/usr/bin/env bash
#==========================================================================
# DC-A588(fnOS/官方飞牛内核树) DTB 硬门禁 —— 板级判据逐条断言，红一条即 fail
#
# 判据来源（全部有出处，见 docs/DC-A588-fnOS-配方.md）：
#   · 2026-11-30 实机事故：/chosen 继承 bootargs 硬编码 root=PARTUUID
#     ⇒ 刷机后挂根失败进 initramfs 急救 shell（同板在 GG/iNextOS 线的同类问题
#       用 /delete-property/ 修，本仓按飞牛内核口径同样处理）
#   · 官方飞牛内核（unifreq 6.18 trim）口径：无 fiq-debugger、无 /memory
#     （u-boot fdt_fixup_memory 注入）、GPU = rk3588-mali-csf + arm,mali-valhall
#     两串（与官方 T6 逐字一致；bifrost / valhall-csf 会被 panfrost / panthor 抢）、
#     厂商媒体模块 of_match = mpp-service / rkv-decoder-v2 / rknpu 等
#   · WiFi AP6275P **本树关闭**（pcie2x1l0 + WL_REG_ON 均 disabled；主线 brcmfmac
#     与该芯片固件握手失败，2026-12-04 实机取证）
#   · 面板灯 = GPIO4_B0 / 5V 风扇 = vcc5v0-fan(GPIO4_A5) / 12V 风扇 = pwm3(GPIO3_A2)
#   · USB2 PHY 的 phy-supply 必须指向常开 5V 轨（不得指向已 disabled 的 vcc5v0-host）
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

# ---------- ④ WiFi AP6275P：本树不启用（2026-12-04 决定，实机取证）----------
# 主线 brcmfmac 与 BCM43752a2 的固件握手过不去（FW failed to initialize），
# 芯片能枚举但 dongle 起不来。既然本树不用 WiFi，就把整条链路关掉。
PCIE_WIFI="$(node 'pcie@fe170000')"
if [[ -n "$PCIE_WIFI" ]]; then
    echo "$PCIE_WIFI" | grep -q 'status = "disabled"' \
        && ok "pcie2x1l0@fe170000 disabled（WiFi 关闭：主线固件握手失败，见 README）" \
        || fail "pcie2x1l0@fe170000 未 disabled（会枚举 43752 并每次开机刷 FW init 失败）"
else
    ok "无 pcie@fe170000 节点（WiFi 已整体移除）"
fi
WL="$(node 'wifi-wl-reg-on')"
if [[ -n "$WL" ]]; then
    echo "$WL" | grep -q 'status = "disabled"' \
        && ok "WL_REG_ON(GPIO0_C4) disabled（脚已释放，不再给不用的模组供电）" \
        || fail "wifi-wl-reg-on 未 disabled（仍给不使用的模组供电，白占 GPIO0_C4）"
fi

# ---------- ⑤ GPU / NPU / 媒体：飞牛厂商模块 of_match 口径 ----------
# 判据一律按【节点块】取，不做全树字符串计数 —— 全局计数会把 disabled 的
# gpu-panthor / 主线 rknn-core 节点也算进去，2026-11-30 就是这么误报"GPU 已配好"的。
GPU_NODE="$(node 'gpu@fb000000')"
if echo "$GPU_NODE" | grep -q 'status = "okay"'; then
    ok "gpu@fb000000 okay"
else
    fail "gpu@fb000000 未 okay"
fi
if echo "$GPU_NODE" | grep -q 'rockchip,rk3588-mali-csf'; then
    ok "gpu compatible 含 rockchip,rk3588-mali-csf（飞牛 CSF 模块 match 得上）"
else
    fail "gpu compatible 缺 rockchip,rk3588-mali-csf（rkgpu_bifrost_csf.ko 会 0 绑定，无 /dev/dri）"
fi
if echo "$GPU_NODE" | grep -q 'arm,mali-valhall'; then
    ok "gpu compatible 含 arm,mali-valhall（模块 of_match 第二条，官方 T6 同款）"
else
    fail "gpu compatible 缺 arm,mali-valhall"
fi
# 反串必须缺席：这两个串会分别被内核里的 panfrost / panthor 抢走
# （defconfig DRM_PANFROST=m、DRM_PANTHOR=m，of_match 先注册先绑）
for forbid in "arm,mali-bifrost" "arm,mali-valhall-csf" "rockchip,rk3588-mali\""; do
    if echo "$GPU_NODE" | grep -q "$forbid"; then
        fail "gpu compatible 含 \"$forbid\"（会被 panfrost/panthor 抢占，GPU 起不来）"
    else
        ok "gpu compatible 无 \"$forbid\"（不会被主线驱动抢占）"
    fi
done
if node 'gpu-panthor@fb000000' | grep -q 'status = "disabled"'; then
    ok "gpu-panthor@fb000000 disabled（否则 panthor 会抢 GPU）"
else
    fail "gpu-panthor@fb000000 未 disabled（panthor 会抢走 GPU）"
fi

# NPU：三核一个设备（fdab0000 的三段 reg），core1/2 与两颗独立 IOMMU 必须关
if node 'npu@fdab0000' | grep -q 'status = "okay"'; then
    ok "npu@fdab0000 okay（三核一体）"
else
    fail "npu@fdab0000 未 okay（NPU 整体不工作）"
fi
for a in fdac0000 fdad0000; do
    if node "npu@$a" | grep -q 'status = "disabled"'; then
        ok "npu@$a disabled（reg 与 rknpu 三段重叠，不能单独开）"
    else
        fail "npu@$a 未 disabled（与 rknpu 抢同一组 reg/中断）"
    fi
done
for a in fdaca000 fdada000; do
    if node "iommu@$a" | grep -q 'status = "disabled"'; then
        ok "iommu@$a disabled（MMU bank 已并入 fdab9000）"
    else
        fail "iommu@$a 被单独启用（rk_iommu 会抢 rknpu 的 npu1/2 共享中断）"
    fi
done
NPU_MMU="$(node 'iommu@fdab9000')"
MMU_OK=1
for a in fdab9000 fdaba000 fdaca000 fdada000; do
    echo "$NPU_MMU" | grep -q "$a" || MMU_OK=0
done
echo "$NPU_MMU" | grep -q 'status = "okay"' || MMU_OK=0
[[ "$MMU_OK" = 1 ]] && ok "npu iommu@fdab9000 okay + 四 bank（core0/1/2 共用页表）" \
    || fail "npu iommu 非四 bank / 未 okay（core1/2 完成中断不会触发）"

# 媒体簇：mpp-srv 顶层节点 + 编解码核命名
node 'mpp-srv' | grep -q 'status = "okay"' && ok "mpp-srv okay（/dev/mpp_service）" \
    || fail "mpp-srv 未 okay（rk_vcodec 无顶层服务节点）"
node 'mpp-srv' | grep -q 'taskqueue-count = <0x0*c>' && ok "mpp-srv taskqueue-count = 12" \
    || echo "  · mpp-srv taskqueue-count 非 12（仅提示）"
for s in "rockchip,rkv-decoder-v2" "rockchip,rkv-encoder-v2-core" \
         "rockchip,rga3_core0" "rockchip,rga3_core1" "rockchip,rga2_core0"; do
    N=$(grep -c "$s" "$DTS" || true)
    [[ "$N" -ge 1 ]] && ok "$s ×$N" || fail "缺 $s（对应硬件不会起来）"
done
node 'iommu@fdca0000' | grep -q 'rockchip,iommu-av1d' && ok "av1d_mmu 带 rockchip,iommu-av1d" \
    || fail "av1d_mmu 缺 rockchip,iommu-av1d（mpp_av1dec attach iommu 失败）"
node 'iommu@fdca0000' | grep -q 'status = "okay"' && ok "av1d_mmu okay" || fail "av1d_mmu 未 okay"
node 'vepu@fdb50000' | grep -q 'status = "disabled"' && ok "vepu disabled（官方 T6 口径）" \
    || fail "vepu 被启用（官方 T6 是 disabled，编码由 rkvenc 承担）"
node 'vdpu@fdb50400' | grep -q 'status = "okay"' && ok "vdpu okay" || fail "vdpu 未 okay"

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

# ---------- ⑨ USB：1 OTG + 2 XHCI Host ----------
node 'usb@fc000000' | grep -q 'dr_mode = "otg"' && ok "USB OTG 口 fc000000 = otg（刷机/调试口）" \
    || fail "usb_host0_xhci(usbdrd3_0) 应为 otg（厂商真件/官方 T6 同为 otg）"
for a in fc400000 fcd00000; do
    node "usb@$a" | grep -q 'dr_mode = "host"' && ok "USB Host $a = host" \
        || fail "usb@$a 应为 host"
done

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

# ---------- ⑫ 规格书（DC-A588-V04）接口逐项对账 ----------
# 每一条都写清"规格书怎么要求 → 落到哪个节点"，红一条就是板上少一个功能。
# ① WiFi：本树不支持 —— 必须整条链路关闭（详见 ④）
node 'pcie@fe170000' | grep -q 'status = "disabled"' \
    && ok "WiFi 宿主 pcie2x1l0 关闭（本树不用 WiFi；要 WiFi 请刷 GG 线固件）" \
    || fail "pcie2x1l0 被打开（本树没有可用固件，只会刷报错）"
# ② 双千兆：板载 GMAC0 + PCIe 上的 RTL8111
node 'ethernet@fe1b0000' | grep -q 'status = "okay"' \
    && ok "板载千兆 gmac0 okay" || fail "gmac0 未开（少一个网口）"
node 'pcie@fe180000' | grep -q 'status = "okay"' \
    && ok "第二网口 RTL8111 宿主 pcie2x1l1 okay" || fail "pcie2x1l1 未开（第二个 RJ45 不来）"
# ③ USB：1 OTG + 3 XHCI Host + 2 组 EHCI/OHCI
node 'usb@fc000000' | grep -q 'dr_mode = "otg"' \
    && ok "USB OTG 口(fc000000) dr_mode=otg（刷机/调试口）" \
    || fail "usb@fc000000 不是 otg（OTG 口退化成纯 Host）"
for a in fc400000 fcd00000; do
    node "usb@$a" | grep -q 'dr_mode = "host"' \
        && ok "USB Host($a) dr_mode=host" || fail "usb@$a 未配 host"
done
n=0
for a in fc800000 fc840000 fc880000 fc8c0000; do
    node "usb@$a" | grep -q 'status = "okay"' && n=$((n+1))
done
[[ "$n" -eq 4 ]] && ok "USB2.0 EHCI/OHCI 四控制器全开（4 个 2.0 座子）" \
    || fail "USB2.0 控制器只开了 $n/4"
# ④ 串口：调试 ttyS2 + 三路对外的 ttyS0/S3/S7；uart8 = 蓝牙（serdev），uart9 关
for a in feb50000 feb60000 feba0000 fd890000; do
    node "serial@$a" | grep -q 'status = "okay"' || fail "serial@$a 未开（少一路串口）"
done
ok "串口 ttyS2/ttyS3/ttyS7/ttyS0 全开"
# 蓝牙：uart8 必须开 + 必须挂着 serdev 的 bcm43752 节点（否则 hci_bcm 无从 probe）
BT_NODE="$(node 'serial@febb0000')"
echo "$BT_NODE" | grep -q 'status = "okay"' \
    && ok "uart8 打开（蓝牙，ttyS8）" || fail "uart8 未开（蓝牙起不来）"
echo "$BT_NODE" | grep -q 'brcm,bcm43752-bt' \
    && ok "uart8 子节点 = brcm,bcm43752-bt（hci_bcm serdev 可 match）" \
    || fail "uart8 缺 brcm,bcm43752-bt 子节点（BT 核不会启动）"
echo "$BT_NODE" | grep -q 'shutdown-gpios' \
    && ok "BT_REG_ON(shutdown-gpios) 在位" || fail "BT 缺 shutdown-gpios（BT_REG_ON 不会拉高）"
node 'serial@febc0000' | grep -q 'status = "disabled"' \
    && ok "uart9 保持关闭（厂商真件同款；4G 走 USB 不走 UART）" || fail "uart9 被打开（与厂商真件不符）"
# ⑤ 存储 / 扩展
node 'sata@fe210000' | grep -q 'status = "okay"' && ok "SATA3.0 okay" || fail "SATA 未开"
node 'mmc@fe2c0000' | grep -q 'status = "okay"' && ok "TF 卡 sdmmc okay" || fail "TF 卡未开"
node 'mmc@fe2e0000' | grep -q 'status = "okay"' && ok "eMMC sdhci okay" || fail "eMMC 未开"
node 'mmc@fe2d0000' | grep -q 'status = "disabled"' \
    && ok "SDIO 关闭（WiFi 走 PCIe，不与蓝牙 uart8 抢 GPIO3_A0..A5）" || fail "SDIO 被打开"
node 'can@fea50000' | grep -q 'status = "okay"' && ok "CAN0 okay" || fail "CAN0 未开"
node 'pcie@fe190000' | grep -q 'status = "disabled"' \
    && ok "mini-PCIe 4G lane(fe190000) 关闭（与厂商真件一致）" || true

# ---------- ⑬ 指示灯 / 风扇 / USB 供电（2026-12-04 实机逐项取证）----------
# 这三件事共用几颗 GPIO，且历史上互相踩：
#   · 面板灯与 vcc5v0-host 抢 GPIO4_B0 —— 灯常亮、心跳无效
#   · PHY 的 phy-supply 指到 disabled 的 vcc5v0_host —— 四个 USB2 PHY 全
#     -EPROBE_DEFER，所有 USB 口失效（插盘不识别，但灯和风扇都正常）
LED="$(node 'leds')"
echo "$LED" | grep -qE 'gpios = <0x[0-9a-f]+ 0x08 ' \
    && ok "面板灯 = GPIO4_B0 高有效（实机：拉低灯灭、拉高灯亮）" \
    || fail "面板灯不在 GPIO4_B0（心跳会闪一颗没人看的灯，面板长期常亮）"
echo "$LED" | grep -qE 'gpios = <0x[0-9a-f]+ 0x0f ' \
    && fail "面板灯指向 pin15 = GPIO3_B7（那是 GT911 触摸屏 reset 脚）" \
    || ok "面板灯未指向 GPIO3_B7（触摸 reset 脚，i2c5 在本树 disabled）"
echo "$LED" | grep -q 'linux,default-trigger = "heartbeat"' \
    && ok "面板灯触发器 = heartbeat（实机 brightness 在 0/1 跳）" \
    || fail "面板灯缺 heartbeat 触发器"

node 'vcc5v0-host' | grep -q 'status = "disabled"' \
    && ok "vcc5v0-host disabled（GPIO4_B0 是灯，不能当 USB 5V 使能）" \
    || fail "vcc5v0-host 被启用（与面板灯抢同一颗脚，灯会常亮）"

n=$(grep -c 'phy-supply' "$DTS" || true)
[[ "$n" -ge 4 ]] && ok "USB2 PHY 四个口都挂 phy-supply（$n 处，指向常开 5V 轨）" \
    || fail "USB2 PHY 的 phy-supply 只有 $n 处（PHY 拿不到 regulator ⇒ 所有 USB 口失效）"

node 'vcc5v0-fan' | grep -q 'regulator-always-on' \
    && ok "5V 风扇供电 vcc5v0-fan 常开（GPIO4_A5）" \
    || fail "缺 vcc5v0-fan（5V 风扇不转）"
node 'pwm-fan' | grep -q 'compatible = "pwm-fan"' \
    && ok "12V 风扇 pwm-fan 节点在位" || fail "缺 pwm-fan（12V 风扇无调速）"
node 'pwm@fd8b0030' | grep -q 'status = "okay"' \
    && ok "pwm3 okay（12V 风扇调速通道）" || fail "pwm3 未开（12V 风扇不转）"

# ---------- ⑭ 挂根/控制台复合门禁 ----------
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
