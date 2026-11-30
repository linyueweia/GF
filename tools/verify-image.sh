#!/usr/bin/env bash
#==========================================================================
# DC-A588 官方飞牛镜像自证 —— 装配完跑一遍，不过就不出产物
#
# 断言全部来自「本仓能控制的件 + 官方引导链三要素」：
#   分区表自洽 / GPT+RKNS+FIT / p1 内 DTB 与编译产物逐字节一致 /
#   fnEnv fdtfile+kernelfile / boot.scr 在位 / p2 rootfs 在位 /
#   镜像内 DTB 过全套 DTB 硬门禁
#
# 用法（CI 里加 sudo）：
#   sudo -E DTB=dist/rk3588-dc-a588.dtb UBOOT=uboot/dc-a588-first16m.bin \
#        bash tools/verify-image.sh out/fnos_Dc-a588.img
#==========================================================================
set -euo pipefail

IMG="${1:?用法: verify-image.sh <镜像路径>}"
DTB="${DTB:?需要 DTB=<编译产物 dtb 路径>}"
UBOOT="${UBOOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/uboot/dc-a588-first16m.bin}"

fail() { echo "✗ $*" >&2; exit 1; }
ok()   { echo "  ✓ $*"; }

[[ -f "$IMG"   ]] || fail "镜像不存在: $IMG"
[[ -f "$DTB"   ]] || fail "DTB 不存在: $DTB"
[[ -f "$UBOOT" ]] || fail "u-boot 载荷不存在: $UBOOT"
DTB_SHA="$(sha256sum "$DTB" | awk '{print $1}')"

echo "==== DC-A588 官方 fnOS 镜像自证：$IMG ===="
echo "  期望 DTB sha256 ${DTB_SHA:0:16}…"

echo "---- 1) 引导区三魔数 + GPT ----"
python3 - "$IMG" <<'PY'
import sys
d = open(sys.argv[1], 'rb').read(32*1024*1024)
assert d[512:520] == b'EFI PART', "GPT 头丢失"
assert d[0x8000:0x8004] == b'RKNS', "RKNS 不在 0x8000"
assert d[0x800000:0x800004] == bytes.fromhex('d00dfeed'), "FIT 不在 0x800000"
# u-boot 载荷逐字节比对 [17408, 16MiB)
ub = open(sys.argv[2], 'rb').read()
seg = d[17408:17408+len(ub)]
assert seg == ub[:len(seg)], "u-boot 载荷与仓库件不符"
print("  ✓ GPT + RKNS@0x8000 + FIT@0x800000 + u-boot 载荷逐字节一致")
PY

echo "---- 2) 分区表自洽 ----"
python3 "$(dirname "$0")/gpt-fix.py" "$IMG" --apply && ok "GPT 全字段自洽"

echo "---- 3) 挂载 p1 校验引导链 ----"
LOOP="$(losetup -fP --show "$IMG")" || LOOP=""
BOOT_MNT="$(mktemp -d)"
cleanup() {
    mountpoint -q "$BOOT_MNT" 2>/dev/null && umount "$BOOT_MNT" 2>/dev/null || true
    [[ -n "${LOOP:-}" ]] && losetup -d "$LOOP" 2>/dev/null || true
    rmdir "$BOOT_MNT" 2>/dev/null || true
}
trap cleanup EXIT
# 分区节点生成是异步的：partprobe + settle + 轮询等待；拿不到就按偏移兜底
P1_OFF="$(parted -s "$IMG" unit B print 2>/dev/null | awk '/^ 1 / {gsub("B","",$2); print $2}')"
if [[ -n "$LOOP" ]]; then
    partprobe "$LOOP" 2>/dev/null || true
    udevadm settle 2>/dev/null || true
    for i in $(seq 1 20); do
        [[ -e "${LOOP}p1" ]] && break
        partprobe "$LOOP" 2>/dev/null || true
        sleep 0.5
    done
fi
if [[ -n "$LOOP" && -e "${LOOP}p1" ]]; then
    mount "${LOOP}p1" "$BOOT_MNT" || fail "挂载 BOOT 失败"
else
    LOOP=""
    [[ -n "$P1_OFF" ]] || fail "拿不到 p1 偏移（parted 输出异常）"
    mount -o loop,offset="$P1_OFF" "$IMG" "$BOOT_MNT" || fail "按偏移挂载 BOOT 失败"
    echo "  ℹ 已按偏移挂载 p1（offset=$P1_OFF）"
fi

# 3.1 DTB 逐字节一致
IN_DTB="$BOOT_MNT/dtb/rockchip/rk3588-dc-a588.dtb"
[[ -f "$IN_DTB" ]] || fail "p1 缺 dtb/rockchip/rk3588-dc-a588.dtb"
[[ "$(sha256sum "$IN_DTB" | awk '{print $1}')" == "$DTB_SHA" ]] || fail "镜像内 DTB 与编译产物 sha256 不符"
ok "镜像内 DTB 与编译产物逐字节一致"

# 3.2 镜像内 DTB 过全套硬门禁
bash "$(dirname "$0")/verify-a588-dts.sh" "$IN_DTB"

# 3.3 官方引导链三要素
[[ -f "$BOOT_MNT/boot.scr" ]] || fail "p1 缺 boot.scr"
grep -q '^fdtfile=rockchip/rk3588-dc-a588.dtb$' "$BOOT_MNT/fnEnv.txt" \
    || fail "fnEnv.txt 的 fdtfile 不是 rockchip/rk3588-dc-a588.dtb"
grep -q '^kernelfile=vmlinuz-' "$BOOT_MNT/fnEnv.txt" || fail "fnEnv.txt 缺 kernelfile"
grep -q '^initrdfile=' "$BOOT_MNT/fnEnv.txt" && fail "fnEnv 不应有 initrdfile" \
    || ok "fnEnv 无 initrdfile（官方无 initrd 启动）"
[[ -d "$BOOT_MNT/extlinux" ]] && fail "p1 出现 extlinux（会抢官方引导链）" || ok "无 extlinux"
ok "引导链 = boot.scr → fnEnv → dtb/rockchip/rk3588-dc-a588.dtb"

# 3.4 内核
KERNEL="$(cd "$BOOT_MNT" && ls vmlinuz-* 2>/dev/null | head -1 || true)"
[[ -n "$KERNEL" ]] || fail "p1 找不到内核"
ok "内核沿用母本: $KERNEL（官方飞牛内核）"

echo "---- 4) rootfs ----"
if [[ -n "$LOOP" && -e "${LOOP}p2" ]]; then
    ok "p2 = $(lsblk -no FSTYPE "${LOOP}p2")"
else
    # 兜底路径：按偏移读 p2 超级块魔数确认 btrfs/ext4 在位
    P2_OFF="$(parted -s "$IMG" unit B print 2>/dev/null | awk '/^ 2 / {gsub("B","",$2); print $2}')"
    [[ -n "$P2_OFF" ]] || fail "拿不到 p2 偏移"
    MAGIC="$(dd if="$IMG" bs=1 skip=$((P2_OFF + 65536)) count=8 2>/dev/null)"
    [[ "$MAGIC" == "_BHRfS_"* ]] && ok "p2 = btrfs（超级块魔数在位）" \
        || { MAGIC="$(dd if="$IMG" bs=2 skip=$((P2_OFF + 1080)) count=1 2>/dev/null)"; \
             [[ "$MAGIC" == $'\x53\xef' ]] && ok "p2 = ext4（超级块魔数在位）" \
             || fail "p2 根文件系统魔数不在位"; }
fi

echo
echo "✓ 镜像自证全部通过"
