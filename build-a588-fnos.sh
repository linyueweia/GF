#!/usr/bin/env bash
#==========================================================================
# DC-A588 (RK3588) 飞牛 fnOS 镜像装配 —— 按【实机验证通过】的配方移植自 lyw-hk
#
# 配方来源：docs/DC-A588-fnOS-配方.md
#   母本：定昌官方 DC-A588 飞牛整盘镜像（GB-FNNAS-A588-EMMC 系列）。
#         官方母本本身可启动（实机验证：系统、WiFi 正常），结构与 lyw-hk 母本
#         同属 Armbian 底座：BOOT 分区 = /dtb/rockchip/ 全板型 dtb 库
#         + overlay + armbianEnv.txt + boot.scr。
#   只换一件 + 校验引导键，其余一律不动：
#     1) 板级 DTB   p1 /dtb/rockchip/rk3588-dc-a588.dtb ← 本仓源码编译产物
#                   （vendor 6.1 树，含 bootargs 修复 / fiq-debugger 关闭等）
#     2) p1 /armbianEnv.txt 只【校验】fdtfile 指向同一文件；官方本就如此，
#        绝不重写整份文件（缺键才补）
#
# 明确【不做】（与 lyw-hk 共同教训）：
#   · 不注入 u-boot      —— H88K 要换是因为官方镜像起不来；DC-A588 官方
#                           母本能起，引导块已实机验证，动了就是引入变量
#   · 不生成 extlinux.conf —— 官方链路 = boot.scr → armbianEnv.txt
#   · 不放 initrd / 不改内核 / 不改 rootfs / 不改分区
#
# 用法:
#   BASE=<官方 .img> DTB=<dist/rk3588-dc-a588.dtb> \
#   BUILD_NUM=1 OUT_DIR=out bash build-a588-fnos.sh
#==========================================================================
set -euo pipefail

BASE="${BASE:?需要 BASE=<定昌官方 DC-A588 飞牛基镜像 .img>}"
DTB="${DTB:?需要 DTB=<板级 dtb 路径>}"
OUT_DIR="${OUT_DIR:-out}"
BUILD_NUM="${BUILD_NUM:-0}"
DTB_NAME="rk3588-dc-a588.dtb"

fail() { echo "✗ $*" >&2; exit 1; }
ok()   { echo "  ✓ $*"; }

[[ -f "$BASE" ]] || fail "基镜像不存在: $BASE"
[[ -f "$DTB"  ]] || fail "DTB 不存在: $DTB"

mkdir -p "$OUT_DIR"
IMG="$OUT_DIR/fnos_Dc-a588.img"
DTB_SHA="$(sha256sum "$DTB" | awk '{print $1}')"

echo "==== DC-A588 fnOS 装配（实机验证配方，移植自 lyw-hk）===="
echo "  基镜像 : $BASE ($(stat -c%s "$BASE") B, sha256 $(sha256sum "$BASE" | cut -c1-16)…)"
echo "  DTB    : $DTB ($(stat -c%s "$DTB") B, sha256 ${DTB_SHA:0:16}…)"
echo "  产物   : $IMG"

echo
echo "==== 1) 复制基镜像 ===="
cp --reflink=auto "$BASE" "$IMG"
ok "已复制"

echo
echo "==== 2) 挂载 BOOT 分区，写入板级 DTB ===="
LOOP="$(losetup -fP --show "$IMG")"
BOOT_MNT="$(mktemp -d)"
cleanup() {
    sync
    mountpoint -q "$BOOT_MNT" 2>/dev/null && umount "$BOOT_MNT" 2>/dev/null || true
    [[ -n "${LOOP:-}" ]] && losetup -d "$LOOP" 2>/dev/null || true
    rmdir "$BOOT_MNT" 2>/dev/null || true
}
trap cleanup EXIT
sleep 1
[[ -e "${LOOP}p1" ]] || fail "镜像没有 p1 (BOOT)"
mount "${LOOP}p1" "$BOOT_MNT" || fail "挂载 BOOT 失败"
ok "p1 = $(lsblk -no FSTYPE "${LOOP}p1")"

# 2.1 官方引导链三要素必须在位（缺一 = 官方链路断，别动它们）
[[ -f "$BOOT_MNT/boot.scr" ]] || fail "p1 缺 boot.scr（官方引导链断）"
[[ -f "$BOOT_MNT/armbianEnv.txt" ]] || fail "p1 缺 armbianEnv.txt"
ok "引导链 = boot.scr → armbianEnv.txt（官方机制，一行没动）"

# 2.2 板级 DTB（本仓唯一替换件）
mkdir -p "$BOOT_MNT/dtb/rockchip"
cp -f "$DTB" "$BOOT_MNT/dtb/rockchip/$DTB_NAME"
[[ "$(sha256sum "$BOOT_MNT/dtb/rockchip/$DTB_NAME" | awk '{print $1}')" == "$DTB_SHA" ]] \
    || fail "DTB 落盘 sha256 不符"
ok "DTB → dtb/rockchip/$DTB_NAME"

# 2.3 armbianEnv.txt 的 fdtfile 必须指向同一 DTB（只校验/补这一个键，不重写文件）
if grep -q "^fdtfile=rockchip/$DTB_NAME$" "$BOOT_MNT/armbianEnv.txt"; then
    ok "armbianEnv.txt fdtfile 已正确（官方原值，未改动）"
else
    if grep -q '^fdtfile=' "$BOOT_MNT/armbianEnv.txt"; then
        sed -i "s#^fdtfile=.*#fdtfile=rockchip/$DTB_NAME#" "$BOOT_MNT/armbianEnv.txt"
        ok "armbianEnv.txt fdtfile 已改为 rockchip/$DTB_NAME（原有值不是本板 DTB）"
    else
        echo "fdtfile=rockchip/$DTB_NAME" >> "$BOOT_MNT/armbianEnv.txt"
        ok "armbianEnv.txt 追加 fdtfile=rockchip/$DTB_NAME"
    fi
    grep -q "^fdtfile=rockchip/$DTB_NAME$" "$BOOT_MNT/armbianEnv.txt" \
        || fail "fdtfile 写入失败"
fi

# 2.4 内核：沿用基镜像自带，不替换
KERNEL="$(cd "$BOOT_MNT" && ls vmlinuz-* Image-* 2>/dev/null | head -1 || true)"
[[ -n "$KERNEL" && -f "$BOOT_MNT/$KERNEL" ]] || fail "基镜像里找不到内核"
ok "内核沿用基镜像: $KERNEL（$(stat -c%s "$BOOT_MNT/$KERNEL") B）"

# 2.5 清掉会抢引导的东西（如果母本里有的话）
rm -rf "$BOOT_MNT/extlinux" 2>/dev/null || true
ok "无 extlinux 抢引导（官方只走 boot.scr → armbianEnv）"

sync
umount "$BOOT_MNT"; losetup -d "$LOOP"; rmdir "$BOOT_MNT"; LOOP=""; trap - EXIT

echo
echo "==== 3) 分区表自洽（GPT 才需要；本板母本若是 MBR 则 gpt-fix 自动跳过）===="
python3 tools/gpt-fix.py "$IMG" --apply || { echo "❌ 分区表修复/复检失败"; exit 1; }

echo
echo "==== 4) 打包 ===="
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
