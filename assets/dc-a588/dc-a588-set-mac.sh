#!/bin/sh
# DC-A588: 网口无出厂 MAC → 每次开机随机地址 → DHCP 每次给新 IP（IP 漂移）
#
# 证据链（移植自 lyw-hk 同款修法，hk 实机取证 2026-10）：
#   RK3588 GMAC（dwmac_rk）读不到 efuse MAC；RTL8111 PCIe 网卡（r8169）
#   无 EEPROM 写入时同样随机 → 真件 DTB 的 ethernet@fe1b0000 也没有
#   mac-address/local-mac-address 属性（2026-11-30 反编译核对）。
#
# 修法：按 SoC serial-number + 设备路径派生稳定的本地管理地址（02: 前缀）。
# 用设备路径派生，网口名怎么变 MAC 都不变。
# 注意 1：udev PATH 很窄，外部命令必须绝对路径（hk 踩过：写 ip/sha256sum 时静默失效）
# 注意 2：改 MAC 需链路 down，改完恢复原状态（hk 踩过：没恢复 → 网口一直 down）
# 注意 3：覆盖 r8169（RTL8111 PCIe 2.5G/千兆）与 dwmac_rk / rk_gmac-dwmac（RK3588 GMAC）
IP_BIN=/usr/sbin/ip
SHA_BIN=/usr/bin/sha256sum
TR_BIN=/usr/bin/tr
CUT_BIN=/usr/bin/cut
CAT_BIN=/bin/cat
LS_BIN=/bin/ls

fix_one() {
    if_="$1"
    [ -n "$if_" ] || return 0
    dev="$(${LS_BIN} -l /sys/class/net/$if_/device 2>/dev/null | sed 's#.*/##')"
    [ -n "$dev" ] || return 0
    ser="$(${TR_BIN} -d '\0' < /proc/device-tree/serial-number 2>/dev/null)"
    [ -n "$ser" ] || ser="dc-a588"
    h="$(printf '%s|%s' "$ser" "$dev" | ${SHA_BIN} | ${CUT_BIN} -c1-12)"
    mac="02:$(echo "$h" | ${CUT_BIN} -c1-2):$(echo "$h" | ${CUT_BIN} -c3-4):$(echo "$h" | ${CUT_BIN} -c5-6):$(echo "$h" | ${CUT_BIN} -c7-8):$(echo "$h" | ${CUT_BIN} -c9-10)"
    cur="$(${CAT_BIN} /sys/class/net/$if_/address 2>/dev/null)"
    [ "$cur" = "$mac" ] && return 0
    was_up=0
    ${IP_BIN} link show "$if_" 2>/dev/null | head -1 | grep -q "UP" && was_up=1
    ${IP_BIN} link set dev "$if_" down 2>/dev/null || true
    ${IP_BIN} link set dev "$if_" address "$mac" 2>/dev/null || true
    [ "$was_up" = "1" ] && ${IP_BIN} link set dev "$if_" up 2>/dev/null || true
    return 0
}

if [ -n "$1" ]; then
    fix_one "$1"
else
    for n in /sys/class/net/*; do
        if_="$(basename "$n")"
        [ "$if_" = "lo" ] && continue
        [ -e "/sys/class/net/$if_/device" ] || continue
        drv="$(basename "$(readlink -f "$n/device/driver" 2>/dev/null)" 2>/dev/null)"
        case "$drv" in
            r8169|st_gmac|rk_gmac-dwmac|dwmac_rk) fix_one "$if_" ;;
        esac
    done
fi
exit 0
