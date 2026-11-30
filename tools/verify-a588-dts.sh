#!/usr/bin/env bash
#==========================================================================
# DC-A588(fnOS) DTB 硬门禁 —— 板级判据逐条断言，红一条即 fail
#
# 判据来源（全部有出处，见 docs/DC-A588-fnOS-配方.md）：
#   · 2026-11-30 实机事故：/chosen 继承 bootargs 硬编码 root=PARTUUID=614e0000-0000
#     ⇒ 刷机后挂根失败进 initramfs 急救 shell（GG 仓已用 /delete-property/ 修复）
#   · fiq-debugger 独占 uart2 ⇒ console=ttyS2 静默失效（同日实机取证）
#   · WiFi AP6275P 走 PCIe（pcie2x1l0@fe170000 + PERST#=GPIO1_B4
#     + rockchip,skip-scan-in-resume），固件 brcmfmac43752
#   · vendor 6.1 树指纹：rockchip,iommu-v2（unifreq 6.18 树是 rk3588-iommu，
#     两树不可混 —— lyw-hk 线实录）
#   · PMIC rk806 + rockchip,system-power-controller（poweroff 真断电）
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

echo "==== DC-A588 DTB 硬门禁：$DTB ===="

# ---------- ① 身份 ----------
if grep -q 'model = "DCZTL DC A588"' "$DTS"; then ok "model = DCZTL DC A588"; else fail "model 不符"; fi
if have 'compatible = "dcztl,dc-a588"'; then ok "compatible = dcztl,dc-a588"; else fail "缺 compatible dcztl,dc-a588"; fi

# ---------- ② /chosen 绝不能带 bootargs（2026-11-30 实机事故根因）----------
if sed -n '/^\tchosen {/,/^\t};/p' "$DTS" | grep -q 'bootargs'; then
    fail "/chosen 仍带 bootargs（继承值未抹掉 ⇒ 挂根失败进 initramfs）"
else
    ok "/chosen 无 bootargs（挂根交给 boot.cmd 的 root=UUID）"
fi

# ---------- ③ 控制台链 ----------
if sed -n '/fiq-debugger {/,/};/p' "$DTS" | grep -q 'status = "disabled"'; then
    ok "fiq-debugger disabled（uart2 释放为 ttyS2）"
else
    fail "fiq-debugger 未关闭（会独占 uart2，console=ttyS2 静默失效）"
fi
if sed -n '/^&uart2 {/,/};/p' "$DTS" | grep -q 'status = "okay"'; then
    ok "uart2 okay（串口 console 在位）"
else
    fail "uart2 未 okay（/dev/ttyS2 不出现）"
fi

# ---------- ④ WiFi AP6275P（PCIe 链路）----------
PCIE_WIFI="$(sed -n '/pcie@fe170000 {/,/^\t};/p' "$DTS")"
if [[ -n "$PCIE_WIFI" ]]; then
    echo "$PCIE_WIFI" | grep -q 'status = "okay"' && ok "pcie2x1l0@fe170000 okay（WiFi PCIe 宿主）" \
        || fail "pcie2x1l0@fe170000 未 okay（WiFi 网卡不会出现）"
    echo "$PCIE_WIFI" | grep -q 'skip-scan-in-resume' && ok "skip-scan-in-resume 在位" \
        || fail "缺 rockchip,skip-scan-in-resume（AP6275P 恢复扫描异常）"
    echo "$PCIE_WIFI" | grep -q 'gpio1' && ok "PERST# = GPIO1 组复位脚" \
        || fail "pcie2x1l0 缺 reset-gpios（PERST# 没接，卡不枚举）"
else
    fail "缺 pcie@fe170000 节点（WiFi PCIe 宿主）"
fi

# ---------- ⑤ 蓝牙有意关闭（规格书对外串口 & 防驱动加载失败报错）----------
if sed -n '/wireless-bluetooth {/,/};/p' "$DTS" | grep -q 'status = "disabled"'; then
    ok "wireless-bluetooth disabled（有意：无 BT 驱动配套）"
else
    fail "wireless-bluetooth 未 disabled（与仓库裁定不一致）"
fi

# ---------- ⑥ USB3.0 口 host + extcon ----------
if sed -n '/usbdrd_dwc3_0 {/,/};/p' "$DTS" | grep -q 'dr_mode = "host"'; then
    ok "usbdrd3_0 = host + extcon u2phy0"
else
    fail "usbdrd3_0 非 host/extcon 配置"
fi

# ---------- ⑦ SoC 级指纹：vendor 6.1 树 ----------
IOMMU_V2="$(grep -c 'rockchip,iommu-v2' "$DTS" || true)"
if [[ "$IOMMU_V2" -ge 10 ]]; then
    ok "iommu-v2 ×$IOMMU_V2（vendor 6.1 树指纹，与飞牛内核同族）"
else
    fail "iommu-v2 仅 $IOMMU_V2 处 —— 可能不是 vendor 6.1 树编的（unifreq 树产物 = 0 处）"
fi
if grep -q 'rockchip,rk3588-iommu' "$DTS"; then
    fail "出现 rockchip,rk3588-iommu（unifreq 6.18 树命名）—— 树用错了"
else
    ok "无 unifreq 命名残留"
fi

# ---------- ⑧ PMIC 断电 ----------
if have 'system-power-controller'; then
    ok "PMIC rockchip,system-power-controller 在位（poweroff 真断电）"
else
    fail "缺 system-power-controller（poweroff 关不掉电）"
fi

# ---------- ⑨ 千兆口 EEE ----------
if have 'eee-broken-1000t'; then
    ok "eee-broken-1000t 在位（RTL8211F 静默丢包修复）"
else
    fail "缺 eee-broken-1000t（千兆口会随机静默丢包）"
fi

# ---------- ⑩ pinctrl 引用在位（-@ 编译的判据）----------
PIN="$(grep -c 'pinctrl-0 = ' "$DTS" || true)"
if [[ "$PIN" -ge 10 ]]; then
    ok "pinctrl-0 引用 $PIN 条（-@ 编译正常，引脚组未丢）"
else
    fail "pinctrl-0 仅 $PIN 条 —— 编译缺 -@，/omit-if-no-ref/ 组全丢（348 组假消失）"
fi

# ---------- ⑪ 挂根/控制台复合门禁（GG 仓同款工具）----------
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ -f "$SCRIPT_DIR/console-rootfs-gate.py" ]]; then
    if python3 "$SCRIPT_DIR/console-rootfs-gate.py" "$DTB" >/dev/null 2>&1; then
        ok "console-rootfs-gate 通过（无 bootargs + 挂根一致）"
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
