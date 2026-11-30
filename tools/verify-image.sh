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
trap 'rm -rf "$TMPD"' EXIT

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

# 3.3 内核
KERNEL="$(debugfs -R 'ls -l /' "$TMPD/p1.img" 2>/dev/null \
    | awk '{print $NF}' | grep -m1 '^vmlinuz-')" || true
[[ -n "${KERNEL:-}" ]] || fail "p1 找不到内核"
ok "内核沿用母本: $KERNEL（官方飞牛内核）"

echo "---- 4) rootfs ----"
MAGIC="$(dd if="$IMG" bs=1 skip=$((P2_OFF + 65536)) count=8 2>/dev/null || true)"
if [[ "${MAGIC:-}" == "_BHRfS_"* ]]; then
    ok "p2 = btrfs（超级块魔数在位）"
else
    MAGIC="$(dd if="$IMG" bs=1 skip=$((P2_OFF + 1080)) count=2 2>/dev/null || true)"
    [[ "${MAGIC:-}" == $'\x53\xef' ]] && ok "p2 = ext4（超级块魔数在位）" \
        || fail "p2 根文件系统魔数不在位"
fi

echo
echo "✓ 镜像自证全部通过"
