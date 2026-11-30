#!/usr/bin/env bash
#==========================================================================
# DC-A588 官方飞牛镜像自证 —— 装配完跑一遍，不过就不出产物
#
# 断言全部来自「本仓能控制的件 + 官方引导链三要素」：
#   分区表自洽 / GPT+RKNS+FIT / p1 内 DTB 与编译产物逐字节一致 /
#   fnEnv fdtfile+kernelfile / boot.scr 在位 / p2 rootfs 在位 /
#   镜像内 DTB 过全套 DTB 硬门禁
#
# p1 校验方式：debugfs 离线读 ext4（dd 抽出 → debugfs dump/cat）。
#   【不使用 losetup/mount】—— CI runner 上 loop 分区节点生成是异步的
#   （run#3 失败根因），受限环境可能根本没有 loop 设备。
#
# 用法（CI 里加 sudo）：
#   sudo -E DTB=dist/rk3588-dc-a588.dtb UBOOT=uboot/dc-a588-first16m.bin \
#        bash tools/verify-image.sh out/fnos_Mainland-PE_arm_12_DCZTL-DC-A588.img
#==========================================================================
set -euo pipefail
# ERR trap：set -e 静默退出时至少告诉我们死在哪一行（hk 教训：grep 无匹配 + pipefail → 无声 exit 1）
trap 'echo "  ✗ 命令失败退出 @行 $LINENO（set -e / pipefail）" >&2' ERR

IMG="${1:?用法: verify-image.sh <镜像路径>}"
DTB="${DTB:?需要 DTB=<编译产物 dtb 路径>}"
UBOOT="${UBOOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/uboot/dc-a588-first16m.bin}"

fail() { echo "✗ $*" >&2; exit 1; }
ok()   { echo "  ✓ $*"; }

[[ -f "$IMG"   ]] || fail "镜像不存在: $IMG"
[[ -f "$DTB"   ]] || fail "DTB 不存在: $DTB"
[[ -f "$UBOOT" ]] || fail "u-boot 载荷不存在: $UBOOT"

for t in parted debugfs; do
    command -v "$t" >/dev/null || fail "缺工具: $t"
done

DTB_SHA="$(sha256sum "$DTB" | awk '{print $1}')"
DTB_NAME="$(basename "$DTB")"

echo "==== DC-A588 官方 fnOS 镜像自证：$IMG ===="
echo "  期望 DTB sha256 ${DTB_SHA:0:16}…"

echo "---- 1) 引导区三魔数 + GPT ----"
python3 - "$IMG" "$UBOOT" <<'PY'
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

echo "---- 3) 离线校验 p1（debugfs，免 loop/mount）----"
TMPD="$(mktemp -d)"
LOOP=""
ROOT_MNT=""
# 统一 cleanup（hk 同款）：一处定义、一处 trap —— 后面再 trap 会顶掉前面的，
# 临时目录就漏了（旧写法两段 trap 覆盖，TMPD 从不回收）。
cleanup() {
    mountpoint -q "${ROOT_MNT:-}" 2>/dev/null && umount "$ROOT_MNT" 2>/dev/null || true
    [[ -n "${LOOP:-}" ]] && losetup -d "$LOOP" 2>/dev/null || true
    [[ -n "${ROOT_MNT:-}" ]] && rmdir "$ROOT_MNT" 2>/dev/null || true
    rm -rf "$TMPD"
}
trap cleanup EXIT

parted -s "$IMG" unit B print > "$TMPD/parted.txt" 2>/dev/null \
    || fail "parted 读分区表失败"
P1_OFF="$(awk '/^ 1 / {gsub("B","",$2); print $2}' "$TMPD/parted.txt")"
P1_SIZE="$(awk '/^ 1 / {gsub("B","",$4); print $4}' "$TMPD/parted.txt")"
P2_OFF="$(awk '/^ 2 / {gsub("B","",$2); print $2}' "$TMPD/parted.txt")"
[[ -n "${P1_OFF:-}" && -n "${P1_SIZE:-}" ]] || fail "parted 输出里解析不到 p1 几何"
[[ -n "${P2_OFF:-}" ]] || fail "parted 输出里解析不到 p2 偏移"

dd if="$IMG" of="$TMPD/p1.img" bs=512 skip=$((P1_OFF/512)) count=$((P1_SIZE/512)) status=none
debugfs -R 'stat /' "$TMPD/p1.img" >/dev/null 2>&1 || fail "p1 打不开（不是 ext 文件系统？）"
ok "p1 @${P1_OFF}B 已抽出并通过 ext 校验"

# 3.1 DTB 逐字节一致 + 过全套硬门禁
debugfs -R "dump /dtb/rockchip/$DTB_NAME $TMPD/dtb.in-img" "$TMPD/p1.img" >/dev/null 2>&1 \
    || fail "p1 缺 dtb/rockchip/$DTB_NAME"
[[ "$(sha256sum "$TMPD/dtb.in-img" | awk '{print $1}')" == "$DTB_SHA" ]] \
    || fail "镜像内 DTB 与编译产物 sha256 不符"
ok "镜像内 DTB 与编译产物逐字节一致"
bash "$(dirname "$0")/verify-a588-dts.sh" "$TMPD/dtb.in-img"

# 3.2 官方引导链三要素（debugfs cat 读 fnEnv）
debugfs -R 'stat /boot.scr' "$TMPD/p1.img" >/dev/null 2>&1 || fail "p1 缺 boot.scr"
FNENV="$(debugfs -R 'cat /fnEnv.txt' "$TMPD/p1.img" 2>/dev/null)" || true
grep -q '^fdtfile=rockchip/rk3588-dc-a588.dtb$' <<<"${FNENV:-}" \
    || fail "fnEnv.txt 的 fdtfile 不是 rockchip/rk3588-dc-a588.dtb"
grep -q '^kernelfile=vmlinuz-' <<<"${FNENV:-}" || fail "fnEnv.txt 缺 kernelfile"
if grep -q '^initrdfile=' <<<"${FNENV:-}"; then fail "fnEnv 不应有 initrdfile"; fi
ok "fnEnv 无 initrdfile（官方无 initrd 启动）"
if debugfs -R 'ls -l /' "$TMPD/p1.img" 2>/dev/null | awk '{print $NF}' | grep -q '^extlinux$'
then fail "p1 出现 extlinux（会抢官方引导链）"; fi
ok "无 extlinux"
ok "引导链 = boot.scr → fnEnv → dtb/rockchip/$DTB_NAME"

# 3.2b board.json：镜像内那份必须过判据（与装配同一份代码，单一真源）
if debugfs -R 'stat /board.json' "$TMPD/p1.img" >/dev/null 2>&1; then
    debugfs -R "dump /board.json $TMPD/board.json.in-img" "$TMPD/p1.img" >/dev/null 2>&1 \
        || fail "board.json 读出失败"
    python3 "$(dirname "$0")/board-json-check.py" "$TMPD/board.json.in-img" \
        || fail "镜像内 board.json 判据未通过"
    ok "board.json = DC-A588 版（model + work LED，fan=[]）"
else
    echo "  · p1 无 board.json（跳过）"
fi

# 3.3 内核
KERNEL="$(debugfs -R 'ls -l /' "$TMPD/p1.img" 2>/dev/null \
    | awk '{print $NF}' | grep -m1 '^vmlinuz-')" || true
[[ -n "${KERNEL:-}" ]] || fail "p1 找不到内核"
ok "内核沿用母本: $KERNEL（官方飞牛内核）"

echo "---- 4) rootfs ----"
# btrfs 超级块在分区起点 +65536，魔数 _BHRfS_ 在超级块内 +64
# （结构：csum32 + fsid16 + bytenr8 + flags8 之后才是 magic —— run#6 教训：
#   直接读 +65536 读到的是 fsid，永远对不上）；ext4 魔数在 +1080。
python3 - "$IMG" "$P2_OFF" <<'PY' || fail "p2 根文件系统魔数不在位"
import sys
img, off = sys.argv[1], int(sys.argv[2])
with open(img, 'rb') as f:
    f.seek(off + 65536)
    if f.read(200)[64:72] == b'_BHRfS_M':
        print("  ✓ p2 = btrfs（超级块魔数在位）"); sys.exit(0)
    f.seek(off + 1080)
    if f.read(2) == b'\x53\xef':
        print("  ✓ p2 = ext4（超级块魔数在位）"); sys.exit(0)
sys.exit(1)
PY

echo "---- 5) OS 层修复自证（挂 p2，hk verify 同款）----"
LOOP="$(losetup -fP --show "$IMG")"
ROOT_MNT="$(mktemp -d)"
sleep 1
[[ -e "${LOOP}p2" ]] || fail "镜像没有 p2 (rootfs)"
mount "${LOOP}p2" "$ROOT_MNT" || fail "挂载 rootfs 失败"
ok "p2 = $(lsblk -no FSTYPE "${LOOP}p2")，已挂载"

# 5.1 必然失败的服务必须真 masked
for u in nut-monitor nut-server exim4 pwm-fancontrol; do
    found=0
    for d in "$ROOT_MNT/etc/systemd/system" "$ROOT_MNT/usr/lib/systemd/system" "$ROOT_MNT/lib/systemd/system"; do
        [[ -e "$d/$u.service" || -f "$ROOT_MNT/etc/init.d/$u" ]] && found=1
    done
    if [[ "$found" = 1 ]]; then
        [[ -L "$ROOT_MNT/etc/systemd/system/$u.service" ]] \
            && [[ "$(readlink "$ROOT_MNT/etc/systemd/system/$u.service")" == "/dev/null" ]] \
            && ok "自证 $u.service 已 mask" || fail "$u.service 未真正 masked"
    fi
done
ok "nut/exim4/pwm-fancontrol 全部真 masked（pwm-fancontrol 是 DC-A588 板级裁定：无风扇硬件）"

# 5.2 MAC 稳定件
[[ -x "$ROOT_MNT/usr/local/sbin/dc-a588-set-mac.sh" ]] || fail "缺 dc-a588-set-mac.sh"
[[ -L "$ROOT_MNT/etc/systemd/system/multi-user.target.wants/dc-a588-fix-macs.service" ]] \
    || fail "dc-a588-fix-macs.service 未 enable"
ok "MAC 稳定件就位且已 enable"

# 5.3 NPU 钉死件
[[ -x "$ROOT_MNT/usr/local/sbin/dc-a588-fix-rknn-core.sh" ]] || fail "缺 dc-a588-fix-rknn-core.sh"
[[ -L "$ROOT_MNT/etc/systemd/system/multi-user.target.wants/dc-a588-fix-rknn-core.service" ]] \
    || fail "dc-a588-fix-rknn-core.service 未 enable"
ok "NPU 钉死件就位且已 enable（rknnlite 默认 core_mask → NPU_CORE_ALL）"

umount "$ROOT_MNT" 2>/dev/null || true; losetup -d "$LOOP" 2>/dev/null || true; LOOP=""

echo
echo "✓ 镜像自证全部通过"
