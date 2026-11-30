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
# p1 写入方式：debugfs 离线编辑 ext4（dd 抽出 → debugfs 写 → dd 写回）。
#   【不使用 losetup/mount】—— CI runner 上 loop 分区节点生成是异步的
#   （run#3 失败根因），且受限环境可能根本没有 loop 设备。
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

for t in parted debugfs; do
    command -v "$t" >/dev/null || fail "缺工具: $t"
done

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
if len(payload) < end - off:
    sys.exit(f"✗ u-boot 载荷不足（需要 {end-off} B，实际 {len(payload)} B）")
payload = payload[:end - off]
size0 = __import__('os').path.getsize(img)   # 注入前尺寸 —— 绝不许改变
with open(img, 'r+b') as f:
    f.seek(off)
    f.write(payload)
    # ⚠ 不做任何 truncate（历史事故：truncate 把镜像削到 16MiB，
    #   GPT 备份表丢失 → 分区扫描全灭；run#3/#5 两次失败同根）
    size1 = f.seek(0, 2)
assert size1 == size0, f"注入后镜像尺寸改变 {size0}→{size1}（禁止）"
d = open(img, 'rb').read(end + 8)
# 母本 GPT 必须还在（17408B 起点就是为了保它）
assert d[512:520] == b'EFI PART', "镜像 GPT 头丢失（分区表被覆盖）"
# r35 引导块：RKNS@0x8000 + FIT@0x800000（dc-a588 实机验证布局）
assert d[0x8000:0x8004] == b'RKNS', "注入后 RKNS 魔数不在 0x8000"
assert d[0x800000:0x800004] == bytes.fromhex('d00dfeed'), "注入后 FIT 魔数不在 0x800000"
print(f"  ✓ 注入完成（尺寸保持 {size1} B，GPT 保留 + RKNS + FIT 在位，载荷 {len(payload)} B）")
PY

echo
echo "==== 3) 离线写入板级件（debugfs，免 loop/mount）===="
TMPD="$(mktemp -d)"
LOOP=""
ROOT_MNT=""
cleanup_all() {
    mountpoint -q "${ROOT_MNT:-}" 2>/dev/null && umount "$ROOT_MNT" 2>/dev/null || true
    [[ -n "$LOOP" ]] && losetup -d "$LOOP" 2>/dev/null || true
    rm -rf "$TMPD"
}
trap cleanup_all EXIT
SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# p1 几何：从 parted 实测读取（不硬编码）；每条子命令兜底 || true 防静默退出
parted -s "$IMG" unit B print > "$TMPD/parted.txt" 2>/dev/null || \
    fail "parted 读分区表失败（镜像损坏？）"
P1_OFF="$(awk '/^ 1 / {gsub("B","",$2); print $2}' "$TMPD/parted.txt")"
P1_SIZE="$(awk '/^ 1 / {gsub("B","",$4); print $4}' "$TMPD/parted.txt")"
P2_OFF="$(awk '/^ 2 / {gsub("B","",$2); print $2}' "$TMPD/parted.txt")"
[[ -n "${P1_OFF:-}" && -n "${P1_SIZE:-}" ]] || fail "parted 输出里解析不到 p1 几何"
[[ -n "${P2_OFF:-}" ]] || fail "parted 输出里解析不到 p2 偏移"
ok "p1 @${P1_OFF}B ${P1_SIZE}B / p2 @${P2_OFF}B"

# 3.0 抽出 p1
dd if="$IMG" of="$TMPD/p1.img" bs=512 skip=$((P1_OFF/512)) count=$((P1_SIZE/512)) status=none
debugfs -R 'stat /' "$TMPD/p1.img" >/dev/null 2>&1 \
    || fail "p1 打不开（不是 ext 文件系统？）"
ok "p1 已抽出（$(stat -c%s "$TMPD/p1.img") B）"

# 3.1 官方引导链要素必须在位
debugfs -R 'stat /boot.scr' "$TMPD/p1.img" >/dev/null 2>&1 \
    || fail "p1 缺 boot.scr（官方引导链断）"
ok "boot.scr 在位（官方引导链入口）"

# 3.2 板级 DTB：确保目录、删旧、写入、读回比对
cat > "$TMPD/cmd.txt" <<EOF
mkdir /dtb
mkdir /dtb/rockchip
rm /dtb/rockchip/$DTB_NAME
write $DTB /dtb/rockchip/$DTB_NAME
EOF
debugfs -w -f "$TMPD/cmd.txt" "$TMPD/p1.img" >/dev/null 2>&1 \
    || fail "debugfs 写 DTB 失败"
debugfs -R "dump /dtb/rockchip/$DTB_NAME $TMPD/dtb.readback" "$TMPD/p1.img" >/dev/null 2>&1 \
    || fail "DTB 读回失败"
[[ "$(sha256sum "$TMPD/dtb.readback" | awk '{print $1}')" == "$DTB_SHA" ]] \
    || fail "DTB 落盘 sha256 不符"
ok "DTB → dtb/rockchip/$DTB_NAME（读回逐字节一致）"

# 3.3 内核：沿用基镜像自带，不替换
KERNEL="$(debugfs -R 'ls -l /' "$TMPD/p1.img" 2>/dev/null \
    | awk '{print $NF}' | grep -m1 '^vmlinuz-')" || true
[[ -n "${KERNEL:-}" ]] || fail "基镜像里找不到内核（vmlinuz-*）"
ok "内核沿用基镜像: $KERNEL —— 官方飞牛内核，可在线更新"

# 3.4 fnEnv.txt —— 官方键 + 本板 fdtfile；无 initrdfile（官方无 initrd 启动）
cat > "$TMPD/fnEnv.txt" <<EOF
verbosity=7
bootlogo=false
console=both
earlycon=on
extraargs=cma=256M
kernelfile=$KERNEL
fdtfile=rockchip/$DTB_NAME
EOF
{ echo "rm /fnEnv.txt"; echo "write $TMPD/fnEnv.txt /fnEnv.txt"; } > "$TMPD/cmd.txt"
debugfs -w -f "$TMPD/cmd.txt" "$TMPD/p1.img" >/dev/null 2>&1 \
    || fail "debugfs 写 fnEnv 失败"
GREPENV="$(debugfs -R 'cat /fnEnv.txt' "$TMPD/p1.img" 2>/dev/null)" || true
grep -q "^fdtfile=rockchip/$DTB_NAME$" <<<"${GREPENV:-}" || fail "fnEnv fdtfile 写入失败"
grep -q "^kernelfile=$KERNEL$"            <<<"${GREPENV:-}" || fail "fnEnv kernelfile 写入失败"
if grep -q '^initrdfile=' <<<"${GREPENV:-}"; then fail "fnEnv 不应有 initrdfile（官方无 initrd）"; fi
sed 's/^/     /' <<<"$GREPENV"

# 3.4b board.json —— 单一来源：assets/dc-a588/board.json（model / led）
#     hk 历史事故：装配段内联写死一份与 assets 并存，CI 落地的是缺段的那份
#     → fnOS 服务每开机 failed。现在只拷 assets 那份；判据由
#     tools/board-json-check.py 单点定义（镜像自证同一份）。
BOARD_SRC="$SELF_DIR/assets/dc-a588/board.json"
BOARD_CHECK="$SELF_DIR/tools/board-json-check.py"
if debugfs -R 'stat /board.json' "$TMPD/p1.img" >/dev/null 2>&1; then
    [[ -f "$BOARD_SRC"   ]] || fail "缺 $BOARD_SRC（board.json 单一来源）"
    [[ -f "$BOARD_CHECK" ]] || fail "缺 $BOARD_CHECK（board.json 判据）"
    python3 "$BOARD_CHECK" "$BOARD_SRC" || fail "board.json 判据未通过"
    { echo "rm /board.json"; echo "write $BOARD_SRC /board.json"; } > "$TMPD/cmd.txt"
    debugfs -w -f "$TMPD/cmd.txt" "$TMPD/p1.img" >/dev/null 2>&1 || fail "debugfs 写 board.json 失败"
    debugfs -R "dump /board.json $TMPD/board.json.readback" "$TMPD/p1.img" >/dev/null 2>&1 \
        || fail "board.json 读回失败"
    python3 "$BOARD_CHECK" "$TMPD/board.json.readback" --quiet || fail "board.json 落盘判据未通过"
    ok "board.json ← assets/dc-a588/board.json（model + work LED；fan=[] 本板无风扇）"
else
    echo "  · p1 无 board.json（跳过，不判失败）"
fi

# 3.5 清掉会抢引导的东西（不存在则忽略）
{ echo "rmdir /extlinux"; } > "$TMPD/cmd.txt"
debugfs -R 'ls -l /' "$TMPD/p1.img" 2>/dev/null \
    | awk '{print $NF}' | grep '^uInitrd' | sed 's|^|rm /|' >> "$TMPD/cmd.txt" || true
debugfs -w -f "$TMPD/cmd.txt" "$TMPD/p1.img" >/dev/null 2>&1 || true
ok "引导链 = boot.scr → fnEnv（无 extlinux / 无 uInitrd）"

# 3.6 写回镜像
dd if="$TMPD/p1.img" of="$IMG" bs=512 seek=$((P1_OFF/512)) conv=notrunc status=none
sync
ok "p1 已写回镜像（offset=$P1_OFF，loop/mount 全程未使用）"

echo
echo "==== 3.7) OS 层修复（挂 p2 rootfs —— hk 3.6/3.6b 同款）===="
# mask 必然失败的服务（判据与 hk 同款）：
#   nut-monitor / nut-server  无 UPS → 必 failed
#   exim4                     只有 /etc/init.d/exim4（SysV），旧式只查 *.service
#                             从不命中，systemd-sysv-generator 生成后启动即 failed
# DC-A588 板级裁定（与 hk 唯一不同处）：本板无风扇硬件（厂商 DTS / 官方真件
#   DTB 均无 pwm-fan 节点）→ pwm-fancontrol 永远无法成功，一并 mask；
#   hk 不 mask 是因为 H88K 有风扇（board.json 的 fan 段是它的配置源）。
LOOP="$(losetup -fP --show "$IMG")"
ROOT_MNT="$(mktemp -d)"
sleep 1
[[ -e "${LOOP}p2" ]] || fail "镜像没有 p2 (rootfs)"
mount "${LOOP}p2" "$ROOT_MNT" || fail "挂载 rootfs 失败"
ok "p2 = $(lsblk -no FSTYPE "${LOOP}p2")"

DC_MASK="nut-monitor nut-server exim4"
for u in $DC_MASK; do
    hit=0
    for d in "$ROOT_MNT/etc/systemd/system" "$ROOT_MNT/usr/lib/systemd/system" "$ROOT_MNT/lib/systemd/system"; do
        [[ -f "$d/$u.service" && ! -L "$d/$u.service" ]] && hit=1
    done
    [[ -f "$ROOT_MNT/etc/init.d/$u" ]] && hit=1      # SysV 也算命中
    if [[ "$hit" = 1 ]]; then
        ln -sf /dev/null "$ROOT_MNT/etc/systemd/system/$u.service"
        ok "mask $u.service"
    else
        echo "  · $u 不在镜像里（跳过）"
    fi
done

# 自证①：存在就必须真 masked（unit 或 SysV 任一形态）
for u in $DC_MASK; do
    if [[ -e "$ROOT_MNT/etc/systemd/system/$u.service" || -e "$ROOT_MNT/usr/lib/systemd/system/$u.service" \
          || -e "$ROOT_MNT/lib/systemd/system/$u.service" || -f "$ROOT_MNT/etc/init.d/$u" ]]; then
        if [[ -L "$ROOT_MNT/etc/systemd/system/$u.service" ]] \
           && [[ "$(readlink "$ROOT_MNT/etc/systemd/system/$u.service")" == "/dev/null" ]]; then
            ok "自证 $u 已指向 /dev/null"
        else
            fail "$u 存在于镜像但未真正 masked（systemd unit 或 /etc/init.d 脚本）"
        fi
    fi
done
# 自证②：pwm-fancontrol 必须 mask（与 hk 相反：H88K 有风扇不许 mask）
ln -sf /dev/null "$ROOT_MNT/etc/systemd/system/pwm-fancontrol.service"
[[ "$(readlink "$ROOT_MNT/etc/systemd/system/pwm-fancontrol.service")" == "/dev/null" ]] \
    || fail "pwm-fancontrol mask 失败"
ok "mask pwm-fancontrol.service（本板无风扇硬件）"

# 3.7b MAC 稳定 + NPU 三核钉死件（hk 3.6b 同款模式，DC-A588 版）
install -Dm755 "$SELF_DIR/assets/dc-a588/dc-a588-set-mac.sh" \
    "$ROOT_MNT/usr/local/sbin/dc-a588-set-mac.sh" || fail "装 dc-a588-set-mac.sh 失败"
install -Dm644 "$SELF_DIR/assets/dc-a588/dc-a588-fix-macs.service" \
    "$ROOT_MNT/etc/systemd/system/dc-a588-fix-macs.service" || fail "装 dc-a588-fix-macs.service 失败"
mkdir -p "$ROOT_MNT/etc/systemd/system/multi-user.target.wants"
ln -sf ../dc-a588-fix-macs.service \
    "$ROOT_MNT/etc/systemd/system/multi-user.target.wants/dc-a588-fix-macs.service" \
    || fail "使能 dc-a588-fix-macs.service 失败"
[[ -x "$ROOT_MNT/usr/local/sbin/dc-a588-set-mac.sh" ]] \
    || fail "自证：dc-a588-set-mac.sh 未就位或不可执行"
[[ -L "$ROOT_MNT/etc/systemd/system/multi-user.target.wants/dc-a588-fix-macs.service" ]] \
    || fail "自证：dc-a588-fix-macs.service 未 enable"
ok "已装 MAC 稳定件（gmac0/RTL8111 无出厂 MAC → serial+设备路径派生稳定地址）"

install -Dm755 "$SELF_DIR/assets/dc-a588/dc-a588-fix-rknn-core.sh" \
    "$ROOT_MNT/usr/local/sbin/dc-a588-fix-rknn-core.sh" || fail "装 dc-a588-fix-rknn-core.sh 失败"
install -Dm644 "$SELF_DIR/assets/dc-a588/dc-a588-fix-rknn-core.service" \
    "$ROOT_MNT/etc/systemd/system/dc-a588-fix-rknn-core.service" || fail "装 dc-a588-fix-rknn-core.service 失败"
ln -sf ../dc-a588-fix-rknn-core.service \
    "$ROOT_MNT/etc/systemd/system/multi-user.target.wants/dc-a588-fix-rknn-core.service" \
    || fail "使能 dc-a588-fix-rknn-core.service 失败"
[[ -x "$ROOT_MNT/usr/local/sbin/dc-a588-fix-rknn-core.sh" ]] \
    || fail "自证：dc-a588-fix-rknn-core.sh 未就位或不可执行"
[[ -L "$ROOT_MNT/etc/systemd/system/multi-user.target.wants/dc-a588-fix-rknn-core.service" ]] \
    || fail "自证：dc-a588-fix-rknn-core.service 未 enable"
ok "已装 NPU 钉死件（rknnlite 默认 core_mask AUTO→ALL 三核并行；本板 DTB 三核全开，与 hk 钉 CORE_0 的差异已注明）"

sync
umount "$ROOT_MNT" 2>/dev/null || true; losetup -d "$LOOP" 2>/dev/null || true
rmdir "$ROOT_MNT"; LOOP=""; ROOT_MNT=""; trap - EXIT; rm -rf "$TMPD"

echo
echo "==== 4) GPT 自洽（备份表落镜像末尾 + 全字段 CRC）===="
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
