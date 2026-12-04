#!/usr/bin/env python3
#==========================================================================
# board.json 判据（单一真源）—— 构建期与镜像自证共用同一份代码
#
# 为什么要有它（hk 历史事故，照抄教训）：
#   build 脚本若在装配段内联写死一份 board.json，与 assets/dc-a588/board.json
#   并存 = 同一职责两套实现，迟早 CI 落地的是旧那份（hk 因此 fan 段丢失，
#   pwm-fancontrol 每开机报 "No fan configuration found" 并 failed）。
#   现在装配只拷 assets 那份，判据由本脚本单点定义，两边都调它。
#
# DC-A588 与 H88K 的判据差异：
#   - model.id = dcztl,dc-a588
#   - led：板上只有一颗 work LED（GPIO3_B7，DTB heartbeat 触发）
#   - fan：本板**有**风扇（2026-12-04 实机确认），但风扇由板级 DTS 的
#     pwm-fan(pwm3) + vcc5v0-fan(GPIO4_A5) 和本仓 dc-a588-fan.service 直接控制，
#     不交给 fnOS 面板的 fan 段（该段 schema 在官方件里未出现，乱填有风险）⇒
#     fan 段保持空数组；pwm-fancontrol.service 仍在 OS 层 mask（装配 3.6 自证），
#     空数组与 mask 双保险——若官方底座行为变化，装配会 fail 提醒复查。
#
# 用法:
#   python3 tools/board-json-check.py <board.json> [--quiet]
# 退出码: 0 = 通过；1 = 不通过（逐条打印 ✗ 原因）
#==========================================================================
import json
import sys

REQUIRED_LED = ("work",)
REQUIRED_MODEL_ID = "dcztl,dc-a588"


def main(argv):
    quiet = "--quiet" in argv
    args = [a for a in argv[1:] if not a.startswith("--")]
    if len(args) != 1:
        print("用法: board-json-check.py <board.json> [--quiet]", file=sys.stderr)
        return 2
    path = args[0]

    errs = []

    def req(cond, msg):
        if not cond:
            errs.append(msg)

    try:
        with open(path, "r", encoding="utf-8") as f:
            d = json.load(f)
    except FileNotFoundError:
        print("✗ board.json 不存在: %s" % path, file=sys.stderr)
        return 1
    except Exception as e:  # noqa: BLE001
        print("✗ board.json 非法 JSON: %s" % e, file=sys.stderr)
        return 1

    # --- model ---------------------------------------------------------
    model = d.get("model") or {}
    req(model.get("id") == REQUIRED_MODEL_ID,
        "model.id 应为 %s（实际 %r）" % (REQUIRED_MODEL_ID, model.get("id")))
    req(bool(model.get("name")), "model.name 不能为空")

    # --- led（fnOS 面板按 name 找 sysfs）--------------------------------
    led = d.get("led")
    req(isinstance(led, list) and len(led) >= 1,
        "led 至少 1 项（WORK-LED=work），实际 %r"
        % (len(led) if isinstance(led, list) else led))
    if isinstance(led, list):
        have = {e.get("sysfs") for e in led if isinstance(e, dict)}
        for s in REQUIRED_LED:
            req(s in have, "led 缺 sysfs=%s（实际 %r）" % (s, sorted(x for x in have if x)))
        for e in led:
            if isinstance(e, dict) and e.get("sysfs") in REQUIRED_LED:
                req(bool(e.get("name")), "led %s 缺 name" % e.get("sysfs"))

    # --- fan（本板无风扇硬件 → 空数组；服务已在 OS 层 mask）--------------
    fan = d.get("fan")
    req(isinstance(fan, list),
        "fan 应为数组（本板风扇走板级 pwm-fan + dc-a588-fan.service，此段固定 []）")
    if isinstance(fan, list):
        if len(fan) != 0:
            req(False, "fan 段必须为空数组（风扇由板级 pwm-fan 直接控制，实际 %d 项）" % len(fan))

    if errs:
        for e in errs:
            print("  ✗ %s" % e, file=sys.stderr)
        print("✗ board.json 判据未通过（%d 项）: %s" % (len(errs), path), file=sys.stderr)
        return 1

    if not quiet:
        print("  ✓ board.json 判据通过: model=%s led=%d fan=0（风扇由板级件控制，面板段留空）"
              % (model["id"], len(led)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
