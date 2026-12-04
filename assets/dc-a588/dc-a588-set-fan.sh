#!/bin/sh
# DC-A588：12V 风扇（pwm3 → GPIO3_A2 → pwm-fan）开机定速。
#
# 实机取证（2026-12-04）：
#   · hwmon 名 = "pwmfan"，pwm1 取值 0..255；
#   · pwm-fan 驱动 probe 后默认把 pwm1 拉到满速 255；
#   · 本脚本把它降到 200（约 78%）作为稳态转速，控制噪音。
#
# 无 12V 风扇 / 驱动未加载时静默退出（找不到名为 pwmfan 的 hwmon），
# 不阻塞开机、也不报错——5V 风扇走的是 vcc5v0-fan 常开 regulator，与此无关。

set -u

LEVEL="${1:-200}"

for h in /sys/class/hwmon/hwmon*; do
    [ -r "$h/name" ] || continue
    if [ "$(cat "$h/name" 2>/dev/null)" = "pwmfan" ]; then
        printf '%s\n' "$LEVEL" > "$h/pwm1" 2>/dev/null || true
        exit 0
    fi
done

exit 0
