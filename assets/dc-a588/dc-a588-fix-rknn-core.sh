#!/bin/bash
# DC-A588: 把 rknnlite 的默认 core_mask 钉到 NPU_CORE_ALL
#
# 与 hk 的差异与理由（2026-11-30 裁定）：
#   H88K 的官方 DTB 只启用 core0（MMU 合并进一个节点）→ hk 钉 CORE_0；
#   DC-A588 本仓 DTB（unifreq 树 rk3588-vngpu.dtsi）三核全开
#   （npu@fdab/fdac/fdad + 三个分立 MMU 全 okay）→ 钉 NPU_CORE_ALL 三核并行。
#   两个版本共同的根因：rknnlite 上游默认 core_mask = NPU_CORE_AUTO
#   （"run on NPU core randomly"），随机选核语义依赖 DTB 恰好全开，钉死更稳。
#   幂等：已改过则跳过；应用更新把库覆盖回来时每次开机自动修回。
set -u

APPDIRS="/vol1/@appcenter"

# /vol1 由 trim_init.service 挂载。本单元已 After=trim_init.service；
# 万一还没挂，立刻退出不等待——库默认值晚一轮开机修也不影响功能，
# 但绝不能让本单元去轮询堵住启动链（hk 教训：90 秒轮询把 ai_manager 一起堵了）。
mountpoint -q /vol1 || exit 0
[ -d "$APPDIRS" ] || exit 0

changed=0
for PY in "$APPDIRS"/trim.ai-runtime-rk35*/penv/lib/python*/site-packages/rknnlite/api/rknn_lite.py; do
    [ -f "$PY" ] || continue
    if grep -q 'core_mask=NPU_CORE_AUTO):' "$PY"; then
        cp -a "$PY" "${PY}.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null
        sed -i 's/async_mode=False, core_mask=NPU_CORE_AUTO):/async_mode=False, core_mask=NPU_CORE_ALL):/' "$PY"
        logger -t dc-a588-fix-rknn-core "patched default core_mask -> NPU_CORE_ALL: $PY"
        changed=1
    elif grep -q 'core_mask=NPU_CORE_0):' "$PY"; then
        cp -a "$PY" "${PY}.bak-$(date +%Y%m%d-%H%M%S)" 2>/dev/null
        sed -i 's/async_mode=False, core_mask=NPU_CORE_0):/async_mode=False, core_mask=NPU_CORE_ALL):/' "$PY"
        logger -t dc-a588-fix-rknn-core "upgraded default core_mask CORE_0 -> NPU_CORE_ALL: $PY"
        changed=1
    fi
done

if [ "$changed" = 1 ]; then
    logger -t dc-a588-fix-rknn-core "restarting ai_manager to pick up new default"
    systemctl try-restart ai_manager 2>/dev/null || true
fi
exit 0
