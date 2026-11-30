#!/usr/bin/env bash
#==========================================================================
# DC-A588 fnOS 镜像自证 —— 装配完跑一遍，不过就不出产物
#
# 断言全部来自「本仓能控制的件 + 官方引导链三要素」：
#   分区表自洽 / p1 内 DTB 与编译产物逐字节一致 / armbianEnv fdtfile 正确 /
#   boot.scr + 内核在位 / p2 rootfs 在位 / 镜像内 DTB 过全套 DTB 硬门禁
#
# 用法（CI 里加 sudo）：
#   sudo -E DTB=dist/rk3588-dc-a588.dtb bash tools/verify-image.sh out/fnos_Dc-a588.img
#==========================================================================
set -euo pipefail

IMG="${1:?用法: verify-image.sh <镜像路径>}"
DTB="${DTB:?需要 DTB=<编译产物 dtb 路径>}"

fail() { echo "✗ $*" >&2; exit 1; }
ok()   { echo "  ✓ $*"; }

[[ -f "$IMG" ]] || fail "镜像不存在: $IMG"
[[ -f "$DTB"  ]] || fail "DTB 不存在: $DTB"
DTB_SHA="$(sha256sum "$DTB" | awk '{print $1}')"

echo "==== DC-A588 fnOS 镜像自证：$IMG ===="
echo "  期望 DTB sha256 ${DTB_SHA:0:16}…"

echo "---- 1) 分区表 ----"
PT_TYPE="$(python3 tools/gpt-fix.py "$IMG" 2>&1 && echo GPT_OK || echo GPT_BAD)"
if [[ "$PT_TYPE" == "GPT_OK" ]]; then
    ok "GPT 全字段自洽（gpt-fix.py 通过）"
else
    # 母本若是 MBR（本板 Armbian 系常见），gpt-fix.py 会报非 GPT —— 校验 MBR 两分区即可
    if parted -s "$IMG" unit s print 2>/dev/null | grep -qE '^\s*[12]\s'; then
        ok "非 GPT（MBR 系），parted 能列出 p1/p2"
    else
        fail "分区表无法解析（GPT 校验失败且 MBR 无 p1/p2）"
    fi
fi

echo "---- 2) 挂载 p1 校验引导链 ----"
LOOP="$(losetup -fP --show "$IMG")"
BOOT_MNT="$(mktemp -d)"
cleanup() {
    mountpoint -q "$BOOT_MNT" 2>/dev/null && umount "$BOOT_MNT" 2>/dev/null || true
    [[ -n "${LOOP:-}" ]] && losetup -d "$LOOP" 2>/dev/null || true
    rmdir "$BOOT_MNT" 2>/dev/null || true
}
trap cleanup EXIT
sleep 1
[[ -e "${LOOP}p1" ]] || fail "镜像没有 p1 (BOOT)"
mount "${LOOP}p1" "$BOOT_MNT" || fail "挂载 BOOT 失败"

# 2.1 DTB 逐字节一致
IN_DTB="$BOOT_MNT/dtb/rockchip/rk3588-dc-a588.dtb"
[[ -f "$IN_DTB" ]] || fail "p1 缺 dtb/rockchip/rk3588-dc-a588.dtb"
[[ "$(sha256sum "$IN_DTB" | awk '{print $1}')" == "$DTB_SHA" ]] || fail "镜像内 DTB 与编译产物 sha256 不符"
ok "镜像内 DTB 与编译产物逐字节一致"

# 2.2 镜像内 DTB 过全套硬门禁
bash "$(dirname "$0")/verify-a588-dts.sh" "$IN_DTB"

# 2.3 官方引导链三要素
[[ -f "$BOOT_MNT/boot.scr" ]] || fail "p1 缺 boot.scr"
[[ -f "$BOOT_MNT/armbianEnv.txt" ]] || fail "p1 缺 armbianEnv.txt"
grep -q '^fdtfile=rockchip/rk3588-dc-a588.dtb$' "$BOOT_MNT/armbianEnv.txt" \
    || fail "armbianEnv.txt 的 fdtfile 不是 rockchip/rk3588-dc-a588.dtb"
[[ -d "$BOOT_MNT/extlinux" ]] && fail "p1 出现 extlinux（会抢官方引导链）" || ok "无 extlinux"
ok "引导链 = boot.scr → armbianEnv.txt → dtb/rockchip/rk3588-dc-a588.dtb"

# 2.4 内核
KERNEL="$(cd "$BOOT_MNT" && ls vmlinuz-* Image-* 2>/dev/null | head -1 || true)"
[[ -n "$KERNEL" ]] || fail "p1 找不到内核"
ok "内核沿用母本: $KERNEL"

echo "---- 3) rootfs ----"
[[ -e "${LOOP}p2" ]] || fail "镜像没有 p2 (rootfs)"
ok "p2 = $(lsblk -no FSTYPE "${LOOP}p2")"

echo
echo "✓ 镜像自证全部通过"
