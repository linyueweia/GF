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
#   - led：板上只有一颗 work LED（GPIO4_B0，DTB heartbeat 触发）
#   - fan：本板**有**风扇（2026-12-04 实机确认），交给 fnOS 原厂
#     pwm-fancontrol.service（/usr/trim/bin/pwm-fancontrol.sh 读本段 →
#     /usr/sbin/fancontrol 写 pwm1）调，所以 fan 段**必须有且只有一项**。
#     曲线要求：16℃ 起转、42℃ 全速（用户指定）。
#     原厂 fancontrol 的满速点固定在「感知温度 120℃」，感知温度 = 原始毫℃ / temp_div，
#     因此 temp_div=350 把真实 16..42℃ 映射成感知 45..120℃（45 即 start_temp），
#     start_speed=100 保证起转不堵转。实测（假温度源）：
#       14℃→0、16℃→100、20℃→124、25℃→153、35℃→213、40℃→242、42℃→255。
#     ⇒ 曲线参数被钉死在此处，改一个数就必须同步改本判据与配方文档。
#
# 用法:
#   python3 tools/board-json-check.py <board.json> [--quiet]
# 退出码: 0 = 通过；1 = 不通过（逐条打印 ✗ 原因）
#==========================================================================
import json
import sys

REQUIRED_LED = ("work",)
REQUIRED_MODEL_ID = "dcztl,dc-a588"

# 风扇曲线参数（单一真源）：原厂 fancontrol 满速点 = 感知温度 120℃，
# 感知温度 = 原始毫℃ / temp_div ⇒ 350 使 16000/350≈45.7 起、42000/350=120 满速。
# start_speed=100：16℃ 时的起始占空比（约 39%），再低部分 12V 风扇会堵转。
FAN_REQUIRED = {
    "tsysfs": "/sys/class/thermal/thermal_zone0/temp",
    "fsysfs": "/sys/devices/platform/pwm-fan/hwmon/hwmon0/pwm1",
    "start_speed": 100,
    "start_temp": 45,
    "max_speed": 255,
    "temp_div": 350,
}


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

    # --- fan（原厂 pwm-fancontrol 读本段调速，16℃ 起转 / 42℃ 全速）--------
    fan = d.get("fan")
    req(isinstance(fan, list), "fan 应为数组（原厂 pwm-fancontrol 逐项读）")
    if not isinstance(fan, list):
        fan = []
    req(len(fan) == 1, "fan 应有且只有 1 项（本板一路 12V 风扇），实际 %d 项" % len(fan))
    if len(fan) == 1 and isinstance(fan[0], dict):
        f0 = fan[0]
        req(bool(f0.get("name")), "fan[0].name 不能为空")
        for k, want in FAN_REQUIRED.items():
            req(f0.get(k) == want,
                "fan[0].%s 应为 %r（实际 %r）—— 曲线靠它成立，改动请同步判据/文档"
                % (k, want, f0.get(k)))
    elif len(fan) == 1:
        req(False, "fan[0] 应为对象")

    if errs:
        for e in errs:
            print("  ✗ %s" % e, file=sys.stderr)
        print("✗ board.json 判据未通过（%d 项）: %s" % (len(errs), path), file=sys.stderr)
        return 1

    if not quiet:
        print("  ✓ board.json 判据通过: model=%s led=%d fan=1（CPU-FAN 16℃起转/42℃全速）"
              % (model["id"], len(led)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
