#!/usr/bin/env bash
#==========================================================================
# tools/board-json-check.py 的自测：1 正例 + 6 负例，秒级，挂进 CI 构建前
#
# 为什么要有它（lyw-hk 同款教训）：
#   判据如果只会「绿」，就等于没有判据。历史上 board.json 的 fan 段就是这样丢的
#   —— 装配脚本内联的那份缺 fan，而门禁只 grep 了 model/led，于是红着眼睛出了个
#   pwm-fancontrol.service 每开机 failed 的镜像。
#
# DC-A588 版与 hk 版的判据差异：
#   本板无风扇硬件（厂商 DTS / 官方真件 DTB 均无 pwm-fan 节点），判据是
#   「fan 必须是空数组」——所以负例方向相反：塞进风扇项、fan 不是数组，都必须被拦。
#==========================================================================
set -euo pipefail

SELF_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TMP_RAW="$(mktemp -d)"
trap 'rm -rf "$TMP_RAW"' EXIT
TMP="$TMP_RAW"
# 本机（Windows/git-bash）验证时：native python 不认 /c/... 形式的路径，
# 用 cygpath -m 转成 C:/... ；Linux CI 上没有 cygpath，保持原样。
if command -v cygpath >/dev/null 2>&1; then
    SELF_DIR="$(cygpath -m "$SELF_DIR")"
    TMP="$(cygpath -m "$TMP_RAW")"
fi
PY="${PYTHON:-python3}"
command -v "$PY" >/dev/null 2>&1 || { echo "✗ 找不到 python（可用 PYTHON=... 指定）" >&2; exit 1; }
CHECK() { "$PY" "$SELF_DIR/tools/board-json-check.py" "$@"; }
SRC="$SELF_DIR/assets/dc-a588/board.json"

pass=0
failcnt=0

expect_ok() {  # $1=描述 $2=文件
    if CHECK "$2" >/dev/null 2>&1; then
        echo "  ✓ 正例通过: $1"
        pass=$((pass + 1))
    else
        echo "  ✗ 正例被误判红: $1" >&2
        CHECK "$2" >&2 || true
        failcnt=$((failcnt + 1))
    fi
}

expect_bad() {  # $1=描述 $2=文件
    if CHECK "$2" >/dev/null 2>&1; then
        echo "  ✗ 负例没被拦下（判据失效）: $1" >&2
        failcnt=$((failcnt + 1))
    else
        echo "  ✓ 负例被拦下: $1"
        pass=$((pass + 1))
    fi
}

echo "── tools/board-json-check.py 自测（DC-A588 判据）──"
[[ -f "$SRC" ]] || { echo "✗ 缺 $SRC" >&2; exit 1; }

# ---- 正例：仓库里那份（装配时就是拷它）----
expect_ok "assets/dc-a588/board.json（fan=[] 无风扇硬件）" "$SRC"

# ---- 负例 1：fan 塞进一项（本板无 pwm-fan 节点，必须拦）----
"$PY" - "$SRC" "$TMP/has-fan.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d['fan'] = [{"name": "FAN", "fsysfs": "/sys/class/thermal/cooling_device0",
             "start_temp": 50, "temp_levels": [50, 70, 90, 110],
             "pwm_levels": [80, 120, 160, 255]}]
json.dump(d, open(sys.argv[2], 'w'), ensure_ascii=False, indent=2)
PY
expect_bad "fan 段非空（本板无风扇却配了风扇）" "$TMP/has-fan.json"

# ---- 负例 2：fan 不是数组（写成对象，fnOS 解析器读不到）----
"$PY" - "$SRC" "$TMP/fan-not-list.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d['fan'] = {"name": "FAN"}
json.dump(d, open(sys.argv[2], 'w'), ensure_ascii=False, indent=2)
PY
expect_bad "fan 不是数组" "$TMP/fan-not-list.json"

# ---- 负例 3：led 丢了 sysfs=work ----
"$PY" - "$SRC" "$TMP/no-work-led.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
for e in d['led']:
    if e.get('sysfs') == 'work':
        e['sysfs'] = 'workx'
json.dump(d, open(sys.argv[2], 'w'), ensure_ascii=False, indent=2)
PY
expect_bad "led 缺 sysfs=work" "$TMP/no-work-led.json"

# ---- 负例 4：model.id 不是本板 ----
"$PY" - "$SRC" "$TMP/wrong-model.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d['model']['id'] = 'hinlink,h88k'
json.dump(d, open(sys.argv[2], 'w'), ensure_ascii=False, indent=2)
PY
expect_bad "model.id 拼写不对" "$TMP/wrong-model.json"

# ---- 负例 5：model.name 置空 ----
"$PY" - "$SRC" "$TMP/no-name.json" <<'PY'
import json, sys
d = json.load(open(sys.argv[1]))
d['model']['name'] = ''
json.dump(d, open(sys.argv[2], 'w'), ensure_ascii=False, indent=2)
PY
expect_bad "model.name 为空" "$TMP/no-name.json"

# ---- 负例 6：非法 JSON ----
printf '{ "model": { "id": "dcztl,dc-a588" ,\n' > "$TMP/broken.json"
expect_bad "非法 JSON" "$TMP/broken.json"

echo "── 结果：$pass 通过 / $failcnt 失败 ──"
[[ "$failcnt" -eq 0 ]] || exit 1
echo "== board.json 判据自测全部通过 =="
