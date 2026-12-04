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
    ok "board.json = DC-A588 版（model + work LED + CPU-FAN 16℃起转/42℃全速）"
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
for u in nut-monitor nut-server exim4; do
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
ok "nut-monitor/nut-server/exim4 全部真 masked"

# 5.1b pwm-fancontrol 相反：必须**在位且启用**（12V 风扇调速唯一入口）
if [[ ! -f "$ROOT_MNT/etc/systemd/system/pwm-fancontrol.service" && \
      ! -f "$ROOT_MNT/usr/lib/systemd/system/pwm-fancontrol.service" && \
      ! -f "$ROOT_MNT/lib/systemd/system/pwm-fancontrol.service" ]]; then
    fail "镜像缺 pwm-fancontrol.service（12V 风扇无人调速，pwm-fan 停在满速 255）"
fi
if [[ -L "$ROOT_MNT/etc/systemd/system/pwm-fancontrol.service" ]] \
   && [[ "$(readlink "$ROOT_MNT/etc/systemd/system/pwm-fancontrol.service")" == "/dev/null" ]]; then
    fail "pwm-fancontrol.service 被 mask（原厂调速链路被切断）"
fi
[[ -L "$ROOT_MNT/etc/systemd/system/sysinit.target.wants/pwm-fancontrol.service" ]] \
    || fail "pwm-fancontrol.service 未 enable（sysinit.target.wants 缺链）"
[[ -x "$ROOT_MNT/usr/trim/bin/pwm-fancontrol.sh" ]] \
    || fail "缺 /usr/trim/bin/pwm-fancontrol.sh（原厂调速脚本）"
# 旧的自建调速件必须已从镜像里消失（否则两套抢 pwm1）
[[ -e "$ROOT_MNT/etc/systemd/system/dc-a588-fan.service" ]] \
    && fail "镜像里仍有旧自建 dc-a588-fan.service（会与原厂 pwm-fancontrol 抢 pwm1）"
ok "pwm-fancontrol 在位且启用（board.json fan 段 → 16℃起转 / 42℃全速）"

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

# 5.4 挂根三件套：init 可执行 + fstab 在位（挂得上还要起得来）
if [[ -x "$ROOT_MNT/sbin/init" ]]; then
    ok "rootfs /sbin/init 可执行（$(readlink -f "$ROOT_MNT/sbin/init" 2>/dev/null || echo /sbin/init)）"
elif [[ -x "$ROOT_MNT/usr/lib/systemd/systemd" ]]; then
    ok "rootfs /usr/lib/systemd/systemd 可执行（无 /sbin/init 软链，systemd 直启）"
else
    fail "rootfs 里找不到可执行的 init —— 起不来"
fi
[[ -f "$ROOT_MNT/etc/fstab" ]] && ok "/etc/fstab 在位" || fail "rootfs 缺 /etc/fstab"
# fstab 的 / 项：允许存在（官方基镜像原样就带），但必须锚定本镜像 p2 的 UUID。
# 判据为什么不是"禁止 / 项"：官方镜像自带这一行，禁了等于让产物比原厂更"特别"，
# 且 systemd 对已挂载的 / 只做 remount 复核，UUID 对得上就是无害的。
# 真正致命的是"指向别的设备"——写死 /dev/sdX、/dev/mmcblkX 或 SDK 占位
# PARTUUID=614e0000-0000，换介质/换盘符即 emergency。这里按 UUID 精确比对。
ROOT_FS_UUID="$(blkid -s UUID -o value "${LOOP}p2" 2>/dev/null || true)"
[[ -n "$ROOT_FS_UUID" ]] || fail "读不到 p2 文件系统 UUID"
FSTAB_ROOT="$(awk '$1 !~ /^#/ && $2 == "/" {print $1; exit}' "$ROOT_MNT/etc/fstab" 2>/dev/null || true)"
if [[ -z "$FSTAB_ROOT" ]]; then
    ok "/etc/fstab 无 / 项（root 只由引导器给，不打架）"
elif [[ "$FSTAB_ROOT" == "UUID=$ROOT_FS_UUID" ]]; then
    ok "/etc/fstab / 项 = UUID=$ROOT_FS_UUID（与 p2 实盘一致，换介质不挂错）"
else
    fail "/etc/fstab / 项 = $FSTAB_ROOT，与 p2 实盘 UUID=$ROOT_FS_UUID 不一致（换介质即挂错）"
fi

umount "$ROOT_MNT" 2>/dev/null || true; losetup -d "$LOOP" 2>/dev/null || true; LOOP=""

echo "---- 6) 挂根闭环（引导器 root= ↔ p2 PARTUUID ↔ 原厂契约）----"
# 逻辑：原厂镜像能起，说明 boot.scr ↔ p2 的挂根契约天然成立；
# 我们要证的是"没破坏这份契约" —— GPT/分区 UUID 未变、boot.scr 未改、内核未换。
p2_partuuid() {
    python3 - "$1" <<'PY'
import sys, struct, uuid
f = open(sys.argv[1], 'rb'); f.seek(512); h = f.read(92)
if h[:8] != b'EFI PART': sys.exit(2)
lba = struct.unpack_from('<Q', h, 72)[0]
n   = struct.unpack_from('<I', h, 80)[0]
sz  = struct.unpack_from('<I', h, 84)[0]
if n < 2: sys.exit(3)
f.seek(lba * 512 + sz)          # 第 2 项
e = f.read(sz)
print(str(uuid.UUID(bytes_le=e[16:32])))
PY
}
P2_UUID="$(p2_partuuid "$IMG")" || fail "解析产物 p2 PARTUUID 失败"
ok "产物 p2 PARTUUID = $P2_UUID"

# 6.1 boot.scr 里 root= 的线索（诊断，不判红——可能是 u-boot 变量展开）
debugfs -R "dump /boot.scr $TMPD/boot.scr.img" "$TMPD/p1.img" >/dev/null 2>&1 || true
if [[ -s "$TMPD/boot.scr.img" ]]; then
    strings -a "$TMPD/boot.scr.img" | grep -aoE 'root=[A-Za-z0-9=_/${}.:-]+' | sort -u | sed 's/^/     boot.scr: /' || true
    GIVEN_RAW="$(strings -a "$TMPD/boot.scr.img" | grep -aoE 'PARTUUID=[0-9a-fA-F-]{8,}' | head -1 || true)"
    GIVEN="${GIVEN_RAW#PARTUUID=}"
    if [[ -n "${GIVEN:-}" ]]; then
        [[ "$GIVEN" == "$P2_UUID" ]] \
            && ok "boot.scr 的 root=PARTUUID=$GIVEN 与 p2 一致（挂根锚点对得上）" \
            || fail "boot.scr 指向 PARTUUID=$GIVEN，但 p2 是 $P2_UUID —— 必然挂不上根"
    else
        echo "  · boot.scr 未出现字面 PARTUUID（多为变量展开），改为校验与原厂契约逐字节一致"
    fi
fi

# 6.2 与基镜像的"原厂契约"逐字节比对（GPT / boot.scr / 内核三件不许动）
if [[ -n "${BASE:-}" && -f "${BASE:-}" ]]; then
    parted -s "$BASE" unit B print > "$TMPD/bparted.txt" 2>/dev/null || fail "读基镜像分区表失败"
    BP1_OFF="$(awk '/^ 1 / {gsub("B","",$2); print $2}' "$TMPD/bparted.txt")"
    BP1_SIZE="$(awk '/^ 1 / {gsub("B","",$4); print $4}' "$TMPD/bparted.txt")"
    dd if="$BASE" of="$TMPD/bp1.img" bs=512 skip=$((BP1_OFF/512)) count=$((BP1_SIZE/512)) status=none
    B2_UUID="$(p2_partuuid "$BASE")" || fail "解析基镜像 p2 PARTUUID 失败"
    [[ "$B2_UUID" == "$P2_UUID" ]] \
        && ok "p2 PARTUUID 与基镜像一致（$P2_UUID，GPT 未被动过）" \
        || fail "p2 PARTUUID 变了（$B2_UUID → $P2_UUID），原厂 boot.scr 的 root= 会指空"
    for f in boot.scr; do
        A="$(debugfs -R "cat /$f" "$TMPD/bp1.img" 2>/dev/null | sha256sum | awk '{print $1}')"
        B="$(debugfs -R "cat /$f" "$TMPD/p1.img"  2>/dev/null | sha256sum | awk '{print $1}')"
        [[ -n "$A" && "$A" == "$B" ]] \
            && ok "$f 与基镜像逐字节一致（官方引导脚本未被改）" \
            || fail "$f 与基镜像不一致（引导脚本被改过，挂根契约失效）"
    done
    BK="$(debugfs -R 'ls -l /' "$TMPD/bp1.img" 2>/dev/null | awk '{print $NF}' | grep -m1 '^vmlinuz-')"
    if [[ -n "${BK:-}" ]]; then
        A="$(debugfs -R "cat /$BK" "$TMPD/bp1.img" 2>/dev/null | sha256sum | awk '{print $1}')"
        B="$(debugfs -R "cat /$BK" "$TMPD/p1.img"  2>/dev/null | sha256sum | awk '{print $1}')"
        [[ -n "$A" && "$A" == "$B" ]] \
            && ok "内核 $BK 与基镜像逐字节一致（未替换）" \
            || fail "内核与基镜像不一致"
    fi
    # DTB 必须不带 bootargs（带了就会覆盖 boot.scr 拼的 cmdline，614e0000 事故）
    if dtc -I dtb -O dts "$DTB" 2>/dev/null | sed -n '/chosen {/,/};/p' | grep -q 'bootargs'; then
        fail "DTB /chosen 带 bootargs（会覆盖引导器 cmdline → 挂根失败）"
    fi
    ok "DTB /chosen 无 bootargs（不覆盖引导器 cmdline）"
else
    echo "  · 未提供 BASE=<基镜像>，跳过与原厂契约的逐字节比对"
fi

echo
echo "✓ 镜像自证全部通过"
