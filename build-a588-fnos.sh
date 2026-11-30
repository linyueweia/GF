#!/usr/bin/env bash
#==========================================================================
# DC-A588 (RK3588) 官方飞牛 fnOS 镜像装配 —— lyw-hk 三件套配方移植
#
# 配方来源：docs/DC-A588-fnOS-配方.md
#   母本：官方 fnOS arm64 基镜像（GPT：p1 BOOT ext4 @LBA65536 380MiB /
#         p2 rootfs；uboot 区 = RKNS@0x8000 + FIT@0x800000）。
#         厂商魔改飞牛固件的内核不是官方飞牛内核、不能在线更新、GPU 驱动
#         装不上 —— 所以必须走官方母本 + 三件替换（用户 2026-11-30 裁定）。
#   只换三件，其余一律不动：
#     1) u-boot 载荷  [17408B, 16MiB) ← uboot/dc-a588-first16m.bin
#        （r35 固件引导块，DC-A588 实机验证过 DDR 初始化；起点 17408B
#         = LBA34 之后，不碰母本 GPT 分区表；止于 16MiB = 官方 p1 之前）
#     2) 板级 DTB     p1 /dtb/rockchip/rk3588-dc-a588.dtb ← 本仓 CI 编译产物
#        （unifreq/linux-6.18.y 编出，与官方飞牛内核同源）
#     3) fnEnv.txt    p1 /fnEnv.txt ← 官方键 + kernelfile + fdtfile（无 initrdfile）
#
# 明确【不做】（lyw-hk 共同教训）：
#   · 不生成 extlinux.conf —— 官方链路 = bootflow/distro boot → /boot.scr → fnEnv
#   · 不放 initrd、不改内核、不改 rootfs、不改分区
#
# 用法:
#   BASE=<官方 fnOS 基镜像 .img> DTB=<dist/rk3588-dc-a588.dtb> \
#   UBOOT=<uboot/dc-a588-first16m.bin> BUILD_NUM=1 OUT_DIR=out \
#   bash build-a588-fnos.sh
#==========================================================================
set -euo pipefail

BASE="${BASE:?需要 BASE=<官方 fnOS 基镜像 .img>}"
DTB="${DTB:?需要 DTB=<板级 dtb 路径>}"
UBOOT="${UBOOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/uboot/dc-a588-first16m.bin}"
OUT_DIR="${OUT_DIR:-out}"
BUILD_NUM="${BUILD_NUM:-0}"
DTB_NAME="rk3588-dc-a588.dtb"
UB_OFF=17408                       # LBA34 之后，GPT 分区项区结束
UB_END=$((16*1024*1024))           # 官方 p1 BOOT 从 32MiB 开始，留 16MiB 余量

fail() { echo "✗ $*" >&2; exit 1; }
ok()   { echo "  ✓ $*"; }

[[ -f "$BASE"  ]] || fail "基镜像不存在: $BASE"
[[ -f "$DTB"   ]] || fail "DTB 不存在: $DTB"
[[ -f "$UBOOT" ]] || fail "u-boot 载荷不存在: $UBOOT"

mkdir -p "$OUT_DIR"
IMG="$OUT_DIR/fnos_Dc-a588.img"
DTB_SHA="$(sha256sum "$DTB" | awk '{print $1}')"

echo "==== DC-A588 官方 fnOS 装配（三件套配方）===="
echo "  基镜像 : $BASE ($(stat -c%s "$BASE") B, sha256 $(sha256sum "$BASE" | cut -c1-16)…)"
echo "  DTB    : $DTB ($(stat -c%s "$DTB") B, sha256 ${DTB_SHA:0:16}…)"
echo "  u-boot : $UBOOT ($(stat -c%s "$UBOOT") B)"
echo "  产物   : $IMG"

echo
echo "==== 1) 复制基镜像 ===="
cp --reflink=auto "$BASE" "$IMG"
ok "已复制"

echo
echo "==== 2) 注入 u-boot 载荷 [${UB_OFF}, ${UB_END}) ===="
python3 - "$IMG" "$UBOOT" "$UB_OFF" "$UB_END" <<'PY'
import sys
img, ub, off, end = sys.argv[1], sys.argv[2], int(sys.argv[3]), int(sys.argv[4])
payload = open(ub, 'rb').read()
if len(payload) > end - off:
    payload = payload[:end - off]
with open(img, 'r+b') as f:
    f.seek(off)
    f.write(payload)
    f.truncate(max(f.tell(), end))
d = open(img, 'rb').read(end + 8)
# 母本 GPT 必须还在（17408B 起点就是为了保它）
assert d[512:520] == b'EFI PART', "镜像 GPT 头丢失（分区表被覆盖）"
# r35 引导块：RKNS@0x8000 + FIT@0x800000（dc-a588 实机验证布局）
assert d[0x8000:0x8004] == b'RKNS', "注入后 RKNS 魔数不在 0x8000"
assert d[0x800000:0x800004] == bytes.fromhex('d00dfeed'), "注入后 FIT 魔数不在 0x800000"
print(f"  ✓ 注入完成（GPT 保留 + RKNS@0x8000 + FIT@0x800000，载荷 {len(payload)} B）")
PY

echo
echo "==== 3) 挂载 p1，写入板级两件 ===="
LOOP="$(losetup -fP --show "$IMG")" || LOOP=""
BOOT_MNT="$(mktemp -d)"
cleanup() {
    sync
    mountpoint -q "$BOOT_MNT" 2>/dev/null && umount "$BOOT_MNT" 2>/dev/null || true
    [[ -n "${LOOP:-}" ]] && losetup -d "$LOOP" 2>/dev/null || true
    rmdir "$BOOT_MNT" 2>/dev/null || true
}
trap cleanup EXIT

# p1 偏移：从 parted 实测读取（不硬编码），供兜底挂载用
P1_OFF="$(parted -s "$IMG" unit B print 2>/dev/null \
    | awk '/^ 1 / {gsub("B","",$2); print $2}')"
[[ -n "$P1_OFF" ]] || fail "parted 读不到 p1 起始偏移"

if [[ -n "$LOOP" ]]; then
    # 分区节点生成是异步的：partprobe + settle + 轮询等待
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
    ok "p1 = $(lsblk -no FSTYPE "${LOOP}p1")（loop 分区挂载）"
else
    # 兜底：无分区节点（受限环境/时序不齐）时按偏移直接挂载
    echo "  ℹ 分区节点未出现，按偏移挂载 p1（offset=$P1_OFF）"
    LOOP=""   # 兜底路径不持有 loop，清空避免 cleanup 误删
    mount -o loop,offset="$P1_OFF" "$IMG" "$BOOT_MNT" \
        || fail "按偏移挂载 BOOT 失败"
    ok "p1 = $(stat -f -c %T "$BOOT_MNT")（offset 挂载）"
fi

# 3.1 官方引导链要素必须在位
[[ -f "$BOOT_MNT/boot.scr" ]] || fail "p1 缺 boot.scr（官方引导链断）"

# 3.2 板级 DTB
mkdir -p "$BOOT_MNT/dtb/rockchip"
cp -f "$DTB" "$BOOT_MNT/dtb/rockchip/$DTB_NAME"
[[ "$(sha256sum "$BOOT_MNT/dtb/rockchip/$DTB_NAME" | awk '{print $1}')" == "$DTB_SHA" ]] \
    || fail "DTB 落盘 sha256 不符"
ok "DTB → dtb/rockchip/$DTB_NAME"

# 3.3 内核：沿用基镜像自带，不替换
KERNEL="$(cd "$BOOT_MNT" && ls vmlinuz-* 2>/dev/null | head -1 || true)"
[[ -n "$KERNEL" && -f "$BOOT_MNT/$KERNEL" ]] || fail "基镜像里找不到内核（vmlinuz-*）"
ok "内核沿用基镜像: $KERNEL（$(stat -c%s "$BOOT_MNT/$KERNEL") B）—— 官方飞牛内核，可在线更新"

# 3.4 fnEnv.txt —— 官方键 + 本板 fdtfile；无 initrdfile（官方无 initrd 启动）
cat > "$BOOT_MNT/fnEnv.txt" <<EOF
verbosity=7
bootlogo=false
console=both
earlycon=on
extraargs=cma=256M
kernelfile=$KERNEL
fdtfile=rockchip/$DTB_NAME
EOF
grep -q "^fdtfile=rockchip/$DTB_NAME$" "$BOOT_MNT/fnEnv.txt" || fail "fnEnv fdtfile 写入失败"
grep -q "^kernelfile=$KERNEL$"            "$BOOT_MNT/fnEnv.txt" || fail "fnEnv kernelfile 写入失败"
if grep -q '^initrdfile=' "$BOOT_MNT/fnEnv.txt"; then fail "fnEnv 不应有 initrdfile（官方无 initrd）"; fi
sed 's/^/     /' "$BOOT_MNT/fnEnv.txt"

# 3.5 清掉会抢引导的东西
rm -rf "$BOOT_MNT/extlinux" 2>/dev/null || true
rm -f  "$BOOT_MNT/uInitrd"* 2>/dev/null || true
ok "引导链 = boot.scr → fnEnv（无 extlinux / 无 uInitrd）"

# 3.6 p1 里母本自带的 board.json 原样保留（DC-A588 无风扇，不需要注入）
if [[ -f "$BOOT_MNT/board.json" ]]; then ok "board.json 沿用母本原样"; fi

sync
umount "$BOOT_MNT"; rmdir "$BOOT_MNT"
if [[ -n "$LOOP" ]]; then losetup -d "$LOOP"; LOOP=""; fi
trap - EXIT

echo
echo "==== 4) GPT 自洽（备份表落镜像末尾 + 全字段 CRC）===="
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
python3 "$SELF_DIR/tools/gpt-fix.py" "$IMG" --apply || { echo "❌ GPT 修复/复检失败"; exit 1; }

echo
echo "==== 5) 打包 ===="
OUT_XZ="$IMG.xz"
rm -f "$OUT_XZ"
xz -T0 -9 -c "$IMG" > "$OUT_XZ"
IMG_SHA="$(sha256sum "$IMG" | awk '{print $1}')"
XZ_SHA="$(sha256sum "$OUT_XZ" | awk '{print $1}')"
{
    echo "$IMG_SHA  $(basename "$IMG")"
    echo "$XZ_SHA  $(basename "$OUT_XZ")"
    echo "$DTB_SHA  $DTB_NAME"
} > "$OUT_DIR/SHA256SUMS"
echo "  raw : $(basename "$IMG")  ($(stat -c%s "$IMG") B)  sha256 ${IMG_SHA:0:16}…"
echo "  xz  : $(basename "$OUT_XZ")  ($(stat -c%s "$OUT_XZ") B)  sha256 ${XZ_SHA:0:16}…"
echo
echo "==== 装配完成（BUILD_NUM=$BUILD_NUM）==== 下一步: bash tools/verify-image.sh $IMG"
