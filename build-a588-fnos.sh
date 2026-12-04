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
# p1 写入方式：losetup -fP + mount（与 lyw-hk build-h88k-fnos.sh 逐句同款）。
#   run#3 曾把「镜像没有 p1」误判成 loop 分区节点异步竞态而改用 debugfs 离线写，
#   真凶其实是 step2 的 truncate（已删）；hk 挂载方案已在 run#63 跑通 → 回归原样。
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

for t in losetup mount parted; do
    command -v "$t" >/dev/null || fail "缺工具: $t"
done

mkdir -p "$OUT_DIR"
# 产物命名与 hk 同构：fnos_<渠道>_arm_<版本>_<厂商>-<型号>.img
#   hk  : fnos_Mainland-PE_arm_12_HINLINK-H88K.img
#   本板: fnos_Mainland-PE_arm_12_DCZTL-DC-A588.img（DTB model "DCZTL DC A588"）
IMG="$OUT_DIR/fnos_Mainland-PE_arm_12_DCZTL-DC-A588.img"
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
echo "==== 3) 挂载 p1，写入板级三件（losetup + mount，hk 同款）===="
# 为什么回归挂载：run#3 曾把「镜像没有 p1」误判成 loop 分区节点异步竞态，
# 于是自造成 debugfs 离线写；真凶其实是 step2 的 truncate（已删）。
# hk 的挂载方案在 run#63 上跑通 —— 这里逐句照 hk，不再自造 IO 路径。
LOOP="$(losetup -fP --show "$IMG")"
BOOT_MNT="$(mktemp -d)"
ROOT_MNT=""
cleanup_all() {
    sync
    mountpoint -q "${ROOT_MNT:-}" 2>/dev/null && umount "$ROOT_MNT" 2>/dev/null || true
    mountpoint -q "$BOOT_MNT" 2>/dev/null && umount "$BOOT_MNT" 2>/dev/null || true
    [[ -n "${LOOP:-}" ]] && losetup -d "$LOOP" 2>/dev/null || true
    rmdir "${ROOT_MNT:-}" 2>/dev/null || true
    rmdir "$BOOT_MNT" 2>/dev/null || true
}
trap cleanup_all EXIT
sleep 1
[[ -e "${LOOP}p1" ]] || fail "镜像没有 p1 (BOOT)"
mount "${LOOP}p1" "$BOOT_MNT" || fail "挂载 BOOT 失败"
ok "p1 = $(lsblk -no FSTYPE "${LOOP}p1")，已挂载"

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# 3.1 板级 DTB：确保目录、覆盖写入、读回比对
mkdir -p "$BOOT_MNT/dtb/rockchip"
cp -f "$DTB" "$BOOT_MNT/dtb/rockchip/$DTB_NAME"
[[ "$(sha256sum "$BOOT_MNT/dtb/rockchip/$DTB_NAME" | awk '{print $1}')" == "$DTB_SHA" ]] \
    || fail "DTB 落盘 sha256 不符"
ok "DTB → dtb/rockchip/$DTB_NAME（读回逐字节一致）"

# 3.2 内核：沿用基镜像自带，不替换
KERNEL="$(cd "$BOOT_MNT" && ls vmlinuz-* 2>/dev/null | head -1 || true)"
[[ -n "$KERNEL" && -f "$BOOT_MNT/$KERNEL" ]] || fail "基镜像里找不到内核（vmlinuz-*）"
ok "内核沿用基镜像: $KERNEL（官方飞牛内核，可在线更新）"

# 3.3 fnEnv.txt —— 官方键 + 本板 fdtfile；无 initrdfile（官方无 initrd 启动）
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

# 3.4 board.json —— 单一来源：assets/dc-a588/board.json（model / led / fan）
#     hk 历史事故：装配段内联写死一份与 assets 并存，CI 落地的是缺段的那份
#     → fnOS 服务每开机 failed。现在只拷 assets 那份；判据由
#     tools/board-json-check.py 单点定义（镜像自证同一份）。
BOARD_SRC="$SELF_DIR/assets/dc-a588/board.json"
BOARD_CHECK="$SELF_DIR/tools/board-json-check.py"
if [[ -f "$BOOT_MNT/board.json" ]]; then
    [[ -f "$BOARD_SRC"   ]] || fail "缺 $BOARD_SRC（board.json 单一来源）"
    [[ -f "$BOARD_CHECK" ]] || fail "缺 $BOARD_CHECK（board.json 判据）"
    cp -f "$BOARD_SRC" "$BOOT_MNT/board.json" || fail "board.json 拷贝失败"
    python3 "$BOARD_CHECK" "$BOOT_MNT/board.json" || fail "board.json 判据未通过"
    ok "board.json ← assets/dc-a588/board.json（model + work LED + CPU-FAN：16℃起转/42℃全速）"
else
    echo "  · p1 无 board.json（跳过，不判失败）"
fi

# 3.5 清掉会抢引导的东西，并确认官方引导链入口在位
rm -rf "$BOOT_MNT/extlinux" 2>/dev/null || true
rm -f  "$BOOT_MNT/uInitrd"* 2>/dev/null || true
[[ -f "$BOOT_MNT/boot.scr" ]] || fail "p1 缺 boot.scr（官方引导链断）"
ok "引导链 = boot.scr → fnEnv（无 extlinux / 无 uInitrd）"

echo
echo "==== 3.7) OS 层修复（挂 p2 rootfs —— hk 3.6/3.6b 同款）===="
# mask 必然失败的服务（判据与 hk 同款）：
#   nut-monitor / nut-server  无 UPS → 必 failed
#   exim4                     只有 /etc/init.d/exim4（SysV），旧式只查 *.service
#                             从不命中，systemd-sysv-generator 生成后启动即 failed
# DC-A588 板级裁定：
#   · 本板**有**风扇（2026-12-04 实机确认）：5V 风扇由 vcc5v0-fan(GPIO4_A5) 常开供电，
#     12V 风扇走 pwm3(GPIO3_A2) + pwm-fan 调速，两者都在本仓板级 DTS 里。
#   · 12V 转速交给 fnOS 原厂 pwm-fancontrol.service（读 /boot/board.json 的 fan 段 →
#     /usr/sbin/fancontrol 写 pwm1），曲线由 board.json 决定：16℃ 起转、42℃ 全速。
#     该 unit 是官方件，**不能 mask**——mask 了风扇就没人调速（pwm-fan probe 后
#     停在满速 255）。历史做法（自建 dc-a588-fan.service 定速 200）已废弃。
ROOT_PART="${LOOP}p2"
[[ -e "$ROOT_PART" ]] || fail "镜像没有 p2 (rootfs)"
ROOT_MNT="$(mktemp -d)"
mount "$ROOT_PART" "$ROOT_MNT" || fail "挂载 rootfs 失败"
ok "p2 = $(lsblk -no FSTYPE "$ROOT_PART")"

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
# 自证②：pwm-fancontrol 必须**在位且启用**（12V 风扇调速的唯一实现）
#   基础镜像自带 /etc/systemd/system/pwm-fancontrol.service（WantedBy=sysinit.target）。
#   这里做三件事：清掉可能存在的 mask、确保 sysinit.target.wants 链存在、逐条断言。
FANCTL_UNIT=""
for d in "$ROOT_MNT/etc/systemd/system" "$ROOT_MNT/usr/lib/systemd/system" "$ROOT_MNT/lib/systemd/system"; do
    [[ -f "$d/pwm-fancontrol.service" ]] && FANCTL_UNIT="$d/pwm-fancontrol.service"
done
if [[ -z "$FANCTL_UNIT" ]]; then
    fail "基础镜像缺 pwm-fancontrol.service —— 12V 风扇将无人调速（pwm-fan 停在满速 255），先复查底座版本"
fi
if [[ -L "$ROOT_MNT/etc/systemd/system/pwm-fancontrol.service" ]] \
   && [[ "$(readlink "$ROOT_MNT/etc/systemd/system/pwm-fancontrol.service")" == "/dev/null" ]]; then
    rm -f "$ROOT_MNT/etc/systemd/system/pwm-fancontrol.service"
    ok "解掉历史上的 pwm-fancontrol mask（本仓改为依赖它调速）"
fi
mkdir -p "$ROOT_MNT/etc/systemd/system/sysinit.target.wants"
# wants 链指向 unit 的真实位置：在 /etc 下用相对，位于 /usr/lib|/lib 时用绝对（镜像内路径）
FANCTL_TARGET="../pwm-fancontrol.service"
case "$FANCTL_UNIT" in
    "$ROOT_MNT/etc/systemd/system/"*) FANCTL_TARGET="../pwm-fancontrol.service" ;;
    "$ROOT_MNT"*)                     FANCTL_TARGET="${FANCTL_UNIT#$ROOT_MNT}" ;;
esac
ln -sf "$FANCTL_TARGET" \
    "$ROOT_MNT/etc/systemd/system/sysinit.target.wants/pwm-fancontrol.service" \
    || fail "使能 pwm-fancontrol.service 失败"
[[ -L "$ROOT_MNT/etc/systemd/system/sysinit.target.wants/pwm-fancontrol.service" ]] \
    || fail "自证：pwm-fancontrol.service 未 enable"
[[ -x "$ROOT_MNT/usr/trim/bin/pwm-fancontrol.sh" ]] \
    || fail "缺 /usr/trim/bin/pwm-fancontrol.sh（原厂调速脚本），fan 段写了也不会生效"
ok "pwm-fancontrol.service 已启用（读 board.json fan 段：16℃起转 / 42℃全速）"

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

# 3.7b-2 风扇：只保留原厂链路，不再装任何自建调速件（2026-12-04 实机验证）
#   · 5V 风扇：vcc5v0-fan(GPIO4_A5) 由板级 DTS 常开，无需用户态干预；
#   · 12V 风扇：pwm3(GPIO3_A2) → pwm-fan，由 pwm-fancontrol.service 读 board.json 调速。
#   · 曲线：16℃ 起转（pwm 100）、42℃ 全速（pwm 255），中间线性。
#     实现靠 temp_div=350 把真实 16..42℃ 映射到原厂 fancontrol 的 45..120℃ 感知区间
#     （详见 assets/dc-a588/board.json 的 note 与 tools/board-json-check.py）。
#   · 这里断言：镜像里不能再出现旧的自建件，否则两套调速会抢同一个 pwm1。
for stale in \
    "$ROOT_MNT/etc/systemd/system/dc-a588-fan.service" \
    "$ROOT_MNT/usr/local/sbin/dc-a588-set-fan.sh" \
    "$ROOT_MNT/etc/systemd/system/multi-user.target.wants/dc-a588-fan.service"; do
    [[ -e "$stale" ]] && rm -f "$stale"
done
[[ -e "$ROOT_MNT/etc/systemd/system/dc-a588-fan.service" ]] \
    && fail "自证：旧自建 dc-a588-fan.service 仍在镜像里（会与原厂 pwm-fancontrol 抢 pwm1）"
ok "风扇只走原厂链路（board.json fan 段 → pwm-fancontrol → fancontrol → pwm1）"

# 3.7c fstab 根项规范化 —— 只解决「挂根」这一件事
# 官方基镜像自带 /etc/fstab，其 / 项可能是写死的块设备名（/dev/mmcblk0p2 之类）。
# 刷到 eMMC 时恰好对得上，一旦换介质（U 盘 / NVMe / 另一块盘）设备名就变，
# systemd 对 fstab 里的 / 做依赖校验，指错即 "dependency failed" → emergency。
# 这里统一改写成 UUID=<本镜像 p2 的文件系统 UUID>：UUID 随镜像走，换介质不变。
# 只改 / 这一行的第一格，fstype / options（含 subvol=@）/ dump / pass 原样保留，
# 注释与其余行一个字节都不动。
echo "  · 原 fstab（诊断用，逐行打印）："
sed 's/^/      | /' "$ROOT_MNT/etc/fstab" 2>/dev/null || echo "      | (无 /etc/fstab)"
ROOT_FS_UUID="$(blkid -s UUID -o value "$ROOT_PART" 2>/dev/null || true)"
[[ -n "$ROOT_FS_UUID" ]] || fail "读不到 p2 文件系统 UUID（blkid 失败）"
python3 - "$ROOT_MNT/etc/fstab" "$ROOT_FS_UUID" <<'PY' || fail "fstab 根项规范化失败"
import sys, os
p, u = sys.argv[1], sys.argv[2]
if not os.path.exists(p):
    print("  · 无 /etc/fstab（跳过）"); raise SystemExit(0)
lines = open(p, encoding='utf-8', errors='surrogateescape').read().splitlines()
out, seen = [], False
for ln in lines:
    s = ln.strip()
    if s and not s.startswith('#'):
        f = ln.split()
        if len(f) >= 2 and f[1] == '/':
            seen = True
            old = f[0]
            if old != 'UUID=' + u:
                f[0] = 'UUID=' + u
                ln = ' '.join(f)
                print(f"  ✓ fstab / 项：{old} → UUID={u}")
            else:
                print(f"  ✓ fstab / 项已是 UUID={u}（原样）")
    out.append(ln)
if not seen:
    print("  · fstab 无 / 项（root 只由引导器给，保持原样）")
open(p, 'w', encoding='utf-8', errors='surrogateescape').write('\n'.join(out) + ('\n' if out else ''))
PY
# 自证：/ 项要么不存在，要么就是本镜像的 UUID
awk '$1 !~ /^#/ && $2 == "/" {print $1}' "$ROOT_MNT/etc/fstab" 2>/dev/null | while read -r d; do
    [[ "$d" == "UUID=$ROOT_FS_UUID" ]] || fail "fstab / 项仍是 $d（期望 UUID=$ROOT_FS_UUID）"
done
ok "fstab 根项已锚定 UUID=$ROOT_FS_UUID（换介质不挂错）"

sync
umount "$ROOT_MNT"; rmdir "$ROOT_MNT"
umount "$BOOT_MNT"; losetup -d "$LOOP"; rmdir "$BOOT_MNT"; LOOP=""; ROOT_MNT=""; trap - EXIT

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
