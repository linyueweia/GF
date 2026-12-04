#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""DC_A588 DTB 全量自证（iNextOS / RK3588 / 6.1 vendor 线）。

用法：
  python3 tools/board-parity-check.py <dtb>        # 对产物 DTB 跑全部断言
  python3 tools/board-parity-check.py --selftest   # 判据自身正/负例自测（1 秒，内存合成 DTB）

覆盖：SoC IP 块（VPU/VDEC/VENC/IEP/JPEG/RNG/mpp-srv）/ 存储（eMMC·TF·SATA0）/
      双网卡路径（gmac0 RGMII 时序 + PCIe RTL8111）/ USB 全家（USB2 host ×2、
      USB3 drd/host glue）/ 双 HDMI + HDMI-IN / PCIe2x1 双口 / PMIC（RK806 单体）。

路径映射依据（勿凭记忆改，改前先核对）：
  · 权威件 patch/kernel/rk35xx-vendor-6.1/dt/rk3588-dc-a588.dts(.dtsi)（Archive-DC-A588
    实机跑通 Armbian 6.1.115 vendor 的板级 DTS）
  · 旁证 docs-ref/extracted.dts（板上实际运行 DTB 反编译，节点路径/status 以它为准）
  · 内核树 rk-6.1-rkr5.1 的 rk3588(.s).dtsi（label→地址：gmac0=fe1b0000、gmac1=fe1c0000、
    pcie2x1l0=fe170000、pcie2x1l1=fe180000、sata0=fe210000、usbdrd_dwc3_0=fc000000、
    usbhost_dwc3_0=fcd00000、mmc fe2c0000(TF)/fe2e0000(eMMC)）

为什么用 python 而不是 fdtget 字符串比较（T68M 线 run #73 的教训）：
  ① `fdtget -t x` 输出不带 0x 前缀、gpios 第一格是随内核树变化的 phandle；
  ② `fdtget -t s` 读 phandle 属性（非字符串）直接失败。
  ⇒ 判据一律绑语义：phandle 解析成节点名再比、数值按 cell 比，不写字面量。

判据边界：只断言**本仓改过/覆写过的项**，官方默认值不断言。

自测为什么没有 DTB 夹具（与 T68M 不同）：本仓 v0 尚无真实编译产物 DTB；
自测用「内存合成 DTB」——先写一个最小 FDT 序列化器，把"已知正确的节点树"
编成字节流再走 parse_fdt 全流程（顺带验证解析器本身），负例直接在字节流上
篡改后重解析，等价于 T68M 的字节级负例。拿到首个真实产物 DTB 后可加夹具。
"""

import struct
import sys

FDT_MAGIC = 0xD00DFEED
FDT_BEGIN_NODE, FDT_END_NODE, FDT_PROP, FDT_NOP, FDT_END = 1, 2, 3, 4, 9


# ---------------------------------------------------------------- FDT 解析
def parse_fdt(path):
    """返回 (nodes, phandles, offsets)。

    nodes[路径][属性名] = 原始字节；phandles[编号] = 路径；
    offsets[(路径, 属性名)] = 该属性**值**在文件里的偏移（自测中做字节级篡改用）。
    """
    with open(path, "rb") as f:
        d = f.read()
    if len(d) < 40:
        raise ValueError("文件太短，不是 DTB")
    (magic, totalsize, off_struct, off_strings, off_rsv,
     version, last_comp, boot_cpu, size_strings, size_struct) = struct.unpack(">10I", d[:40])
    if magic != FDT_MAGIC:
        raise ValueError("魔数不是 DTB（0x%08x）" % magic)
    if off_struct + size_struct > len(d) or off_strings + size_strings > len(d):
        raise ValueError("DTB 头里的结构块/字符串块越界（文件被截断？）")

    nodes, stack, offsets, p = {}, [], {}, off_struct
    while True:
        if p + 4 > len(d):
            raise ValueError("结构块意外结束（缺 FDT_END）")
        tok = struct.unpack(">I", d[p:p + 4])[0]
        p += 4
        if tok == FDT_BEGIN_NODE:
            end = d.index(b"\x00", p)
            name = d[p:end].decode("utf-8", "replace")
            p = (end + 4) & ~3
            cur = "/" if not stack else stack[-1].rstrip("/") + "/" + name
            stack.append(cur)
            nodes[cur] = {}
        elif tok == FDT_END_NODE:
            if not stack:
                raise ValueError("END_NODE 多于 BEGIN_NODE")
            stack.pop()
        elif tok == FDT_PROP:
            ln, nameoff = struct.unpack(">II", d[p:p + 8])
            p += 8
            val = d[p:p + ln]
            nend = d.index(b"\x00", off_strings + nameoff)
            nm = d[off_strings + nameoff:nend].decode()
            nodes[stack[-1]][nm] = val
            offsets[(stack[-1], nm)] = p
            p = (p + ln + 3) & ~3
        elif tok == FDT_NOP:
            continue
        elif tok == FDT_END:
            break
        else:
            raise ValueError("未知 token %d @ %d" % (tok, p - 4))

    phandles = {}
    for pth, props in nodes.items():
        for key in ("phandle", "linux,phandle"):
            if key in props:
                phandles[struct.unpack(">I", props[key][:4])[0]] = pth
    return nodes, phandles, offsets


def cells(val):
    return [struct.unpack(">I", val[i:i + 4])[0] for i in range(0, len(val) // 4 * 4, 4)]


def as_str(val):
    return val.split(b"\x00")[0].decode("utf-8", "replace")


def hx(n):
    return "0x%x" % n


# ---------------------------------------------------------------- 最小 DTB 序列化（自测用）
def build_dtb(tree):
    """tree: {path: {prop: bytes}}（路径以 '/' 开头）→ 合成 DTB 字节流。

    按规范排列字符串表/结构块，头部长度全部按规范计算，
    保证 parse_fdt 能无差别读回（同时验证解析器本身）。
    """
    strings, stroff = bytearray(), {}
    struct_items = bytearray()

    def add_str(s):
        if s not in stroff:
            stroff[s] = len(strings)
            strings.extend(s.encode() + b"\x00")
        return stroff[s]

    def pad4(buf):
        return buf + b"\x00" * ((4 - len(buf) % 4) % 4)

    # 扁平路径 → 嵌套结构 {name: (props, children)}
    root_props, root_children = {}, {}
    for path in tree:
        if path == "/":
            root_props = tree[path]
            continue
        parts = [p for p in path.strip("/").split("/") if p]
        cur = root_children
        for i, part in enumerate(parts):
            if part not in cur:
                cur[part] = ({}, {})
            node = cur[part]
            if i == len(parts) - 1:
                node[0].update(tree[path])
            cur = node[1]

    def emit(children, props):
        buf = bytearray()
        for pname in sorted(props):
            val = props[pname]
            buf += struct.pack(">III", FDT_PROP, len(val), add_str(pname)) + pad4(val)
        for name in sorted(children):
            cprops, cchildren = children[name]
            buf += struct.pack(">I", FDT_BEGIN_NODE) + pad4(name.encode() + b"\x00")
            buf += emit(cchildren, cprops)
            buf += struct.pack(">I", FDT_END_NODE)
        return bytes(buf)

    struct_items += struct.pack(">I", FDT_BEGIN_NODE) + b"\x00"
    struct_items += b"\x00" * ((4 - len(struct_items) % 4) % 4)
    struct_items += emit(root_children, root_props)
    struct_items += struct.pack(">I", FDT_END_NODE)   # 根节点闭合
    struct_items += struct.pack(">I", FDT_END)

    total = 40 + len(struct_items) + len(strings)
    hdr = struct.pack(">10I", FDT_MAGIC, total, 40, 40 + len(struct_items), 0,
                      17, 16, 0, len(strings), len(struct_items))
    blob = hdr + bytes(struct_items) + bytes(strings)
    return blob


def _p32(*v):
    return b"".join(struct.pack(">I", x) for x in v)


def _s(x):
    return x.encode() + b"\x00"


# ---------------------------------------------------------------- 判据工厂
def r_status(path, want="okay"):
    def rule(n, ph):
        if path not in n:
            return "节点 %s 不存在" % path
        v = n[path].get("status")
        if v is None:
            return "缺 status 属性（应为 %r）" % want
        got = as_str(v)
        return None if got == want else "status=%r，期望 %r" % (got, want)
    return rule


def r_cells(path, prop, want, why=""):
    def rule(n, ph):
        v = n.get(path, {}).get(prop)
        if v is None:
            return "%s 缺属性 %s" % (path, prop)
        c = cells(v)
        if not c:
            return "%s %s 为空" % (path, prop)
        return None if c[0] == want else "%s %s=%s，期望 %s%s" % (
            path, prop, hx(c[0]), hx(want), ("（%s）" % why) if why else "")
    return rule


def r_cells_all(path, prop, want, why=""):
    """逐 cell 严格比对（用于 reset-delays-us 这类有序数值序列）。"""
    def rule(n, ph):
        v = n.get(path, {}).get(prop)
        if v is None:
            return "%s 缺属性 %s" % (path, prop)
        c = cells(v)
        got = [hx(x) for x in c]
        exp = [hx(x) for x in want]
        return None if got == exp else "%s %s=%s，期望 %s%s" % (
            path, prop, got, exp, ("（%s）" % why) if why else "")
    return rule


def r_str(path, prop, want):
    def rule(n, ph):
        if path not in n:
            return "节点 %s 不存在" % path
        v = n[path].get(prop)
        if v is None:
            return "%s 缺属性 %s（该节点有: %s）" % (
                path, prop, ", ".join(sorted(n[path])[:8]))
        got = as_str(v)
        return None if got == want else "%s %s=%r，期望 %r" % (path, prop, got, want)
    return rule


def r_gpio(path, prop, bank, pin, flags):
    def rule(n, ph):
        v = n.get(path, {}).get(prop)
        if v is None:
            return "%s 缺属性 %s" % (path, prop)
        c = cells(v)
        if len(c) < 3:
            return "%s %s 只有 %d 个 cell（应为 <phandle pin flags>）" % (path, prop, len(c))
        target = ph.get(c[0])
        if target != bank:
            return "%s %s 第1格 phandle %s 指向 %r，期望 %s" % (
                path, prop, hx(c[0]), target, bank)
        if c[1] != pin:
            return "%s %s 引脚 cell=%s，期望 %s" % (path, prop, hx(c[1]), hx(pin))
        if c[2] != flags:
            return "%s %s flags cell=%s，期望 %s" % (path, prop, hx(c[2]), hx(flags))
        return None
    return rule


def r_gpio_not(path, prop, bank, why=""):
    """断言该 GPIO 属性【不】指向指定 bank（用于「这块脚是别的东西，绝不能拿来当 X」）。"""
    def rule(n, ph):
        v = n.get(path, {}).get(prop)
        if v is None:
            return "%s 缺属性 %s" % (path, prop)
        c = cells(v)
        if len(c) < 3:
            return "%s %s 只有 %d 个 cell（应为 <phandle pin flags>）" % (path, prop, len(c))
        target = ph.get(c[0])
        if target == bank:
            return "%s %s 指向 %s，%s" % (
                path, prop, bank, why or "这是别的功能的专用脚，不能复用")
        return None
    return rule


def r_ph(path, prop, target, why=""):
    """断言单 cell phandle 属性指向指定节点（supply 类）。"""
    def rule(n, ph):
        v = n.get(path, {}).get(prop)
        if v is None:
            return "%s 缺属性 %s" % (path, prop)
        c = cells(v)
        if not c:
            return "%s %s 为空" % (path, prop)
        got = ph.get(c[0])
        return None if got == target else "%s %s 指向 %r，期望 %s%s" % (
            path, prop, got, target, ("（%s）" % why) if why else "")
    return rule


def r_has(path, prop, why=""):
    def rule(n, ph):
        if path not in n:
            return "节点 %s 不存在" % path
        return None if prop in n[path] else "%s 缺 %s%s" % (
            path, prop, ("（%s）" % why) if why else "")
    return rule


def r_has_bool(path, prop, why=""):
    def rule(n, ph):
        if path not in n:
            return "节点 %s 不存在" % path
        if prop not in n[path]:
            return "%s 缺 %s%s" % (path, prop, ("（%s）" % why) if why else "")
        ln = len(n[path][prop])
        return None if ln == 0 else "%s 的 %s 不是布尔属性（长度 %d）" % (path, prop, ln)
    return rule


def r_not_has(path, prop, why=""):
    def rule(n, ph):
        return None if prop not in n.get(path, {}) else "%s 仍带 %s%s" % (
            path, prop, ("（%s）" % why) if why else "")
    return rule


def r_absent(path, why=""):
    """断言节点整体不存在（出厂 DTS 里没有的负载开关，本仓也不得凭空引入）。"""
    def rule(n, ph):
        return None if path not in n else "节点 %s 存在%s" % (
            path, ("（%s）" % why) if why else "")
    return rule


def _u2phy_phy_supply_rule():
    """四个 USB2 PHY 口的 phy-supply 必须指向常开 5V 轨。

    2026-12-04 实机事故：phy-supply 指向已 disabled 的 vcc5v0-host ⇒
    devm_regulator_get 永久 -EPROBE_DEFER ⇒ `rockchip-usb2phy: failed to create phy`
    ⇒ 所有 USB 控制器 defer，插盘不识别（而灯/风扇全正常，极易误判）。
    """
    subs = [(p, r_ph(p, "phy-supply", V5U,
                     "挂到 disabled 的 vcc5v0-host 会永久 -EPROBE_DEFER ⇒ 所有 USB 口失效"))
            for p in U2PHY_PORTS]

    def rule(n, ph):
        errs = []
        for _p, rr in subs:
            e = rr(n, ph)
            if e:
                errs.append(e)
        return "；".join(errs) if errs else None
    return rule


# ---------------------------------------------------------------- 判据表
G0 = "/ethernet@fe1b0000"                       # gmac0（板上唯一 GMAC，eth0）
PHY0 = G0 + "/mdio/phy@1"              # rgmii_phy reg=<0x1>
PCIE_WIFI = "/pcie@fe170000"                    # pcie2x1l0（板载 WiFi AP6275P 宿主，域2 bus 0x20-0x2f）
PCIE_MINIPCIE = "/pcie@fe190000"                # pcie2x1l2（mini PCIe 4G 座，域4 bus 0x40-0x4f，出厂 disabled）
PCIE_RTL8111 = "/pcie@fe180000"                 # pcie2x1l1（RTL8111 第二网口，域3 bus 0x31）
PMIC = "/spi@feb20000/rk806single@0"            # RK806 单体（SPI2 attach）
EMMC = "/mmc@fe2e0000"
TF = "/mmc@fe2c0000"
SATA0 = "/sata@fe210000"
HDMIRX = "/hdmirx-controller@fdee0000"
SDIO = "/mmc@fe2d0000"                          # 板载 WiFi 模组的 SDIO 主控
WLAN = "/wireless-wlan"                         # wlan-platdata（REG_ON/host_wake）
BT = "/wireless-bluetooth"                      # bluetooth-platdata（本项目关闭）
UART8 = "/serial@febb0000"                      # BT 的 UART 主机侧（本项目关闭）
PWRSEQ = "/sdio-pwrseq"                         # WiFi 上电时序
ALIASES = "/aliases"                            # mmc 序号锁定（出厂地面真相）
GPIO0 = "/pinctrl/gpio@fd8a0000"                # RK_PC4=REG_ON、RK_PB2=host_wake
LEDS = "/leds/work"                             # 板载 SYS LED（出厂唯一 /leds/work）
FAN = "/fan-regulator"                          # 风扇 5V：GPIO4_A5 高有效
V38 = "/vcc-3v8-4g"                             # 4G/USB3 3.8V：GPIO3_B4 低有效
V5H = "/vcc5v0-host"                            # USB host 5V：GPIO4_B0 高有效
V5U = "/vcc5v0-usb"                             # 常开 5V 轨（无 GPIO）——USB2 PHY 的 phy-supply 应指这里
U2PHY_PORTS = ("/syscon@fd5d0000/usb2phy@0/otg-port",
               "/syscon@fd5d4000/usb2phy@4000/otg-port",
               "/syscon@fd5d8000/usb2phy@8000/host-port",
               "/syscon@fd5dc000/usb2phy@c000/host-port")
V33P = "/vcc3v3-pcie"                           # mini PCIe 3.3V：GPIO2_B4 高有效
V33SD = "/vcc-3v3-sd-s0"                        # TF 3.3V（无 GPIO，VCC3V3_S3 供电）
USB2_NODES = ("/usb@fc800000", "/usb@fc840000", "/usb@fc880000", "/usb@fc8c0000")
IP_BLOCKS = (
    "/vdpu@fdb50400",
    "/rkvdec-core@fdc38000", "/rkvdec-core@fdc48000",
    "/rkvenc-core@fdbd0000", "/rkvenc-core@fdbe0000",
    "/iep@fdbb0000", "/jpegd@fdb90000", "/mpp-srv",
)
# 出厂 DTB 里显式 disabled 的 IP 块：本仓必须保持 disabled（不得擅自使能）
IP_OFF = ("/vepu@fdb50000",)          # vepu 与 rkvenc 功能重叠，编码走 rkvenc-core
IP_TRNG = "/rng@fe378000"             # 出厂原值 okay（硬件 TRNG）

GPIO1 = "/pinctrl/gpio@fec20000"
GPIO2 = "/pinctrl/gpio@fec30000"
GPIO3 = "/pinctrl/gpio@fec40000"
GPIO4 = "/pinctrl/gpio@fec50000"

GROUPS = [
    ("(2b) SoC IP 块 / mpp-srv 必须使能（缺任一 → 硬解/编码不可用）", [
        ("%s okay" % p, r_status(p)) for p in IP_BLOCKS
    ] + [
        ("rng 硬件 TRNG okay（定昌出厂 DTB 原值；关掉会让 hw_random 退到软件熵池）",
         r_status(IP_TRNG)),
    ]),
    ("(2b-) 出厂原值即为 disabled：不得擅自使能"
     "（vepu 与 rkvenc 功能重叠，开着只会白占资源）", [
        ("%s 必须 disabled（定昌出厂 DTB 原值）" % p, r_status(p, "disabled"))
        for p in IP_OFF
    ]),
    ("(2c) 存储三件套：eMMC / TF / SATA0", [
        ("eMMC sdhci okay（rootfs 常规载体）", r_status(EMMC)),
        ("eMMC 8bit（bus-width=8）", r_cells(EMMC, "bus-width", 8)),
        ("eMMC hs400 enhanced-strobe 在位", r_has(EMMC, "mmc-hs400-enhanced-strobe")),
        ("TF sdmmc okay（TF 卡启动/救砖通道）", r_status(TF)),
        ("TF no-sdio（TF 槽不复用 SDIO）", r_has(TF, "no-sdio")),
        ("SATA0 okay（板上唯一原生 SATA）", r_status(SATA0)),
    ]),
    ("(2d) eth0 = gmac0：vendor dwmac 写法 rgmii-rxid + MAC 侧 tx_delay", [
        ("gmac0 status=okay", r_status(G0)),
        ("gmac0 phy-mode=rgmii-rxid（vendor dwmac-rk 只认 rxid + MAC 延迟，"
         "rgmii-id 会把延迟位清零 → 千兆丢包）", r_str(G0, "phy-mode", "rgmii-rxid")),
        ("gmac0 clock_in_out=output", r_str(G0, "clock_in_out", "output")),
        ("gmac0 tx_delay=0x43（定昌出厂实测值）", r_cells(G0, "tx_delay", 0x43)),
        ("gmac0 无 rx_delay（rxid 模式延迟由 PHY 侧产生）",
         r_not_has(G0, "rx_delay")),
        ("gmac0 PHY@1 存在（rgmii_phy，mdio 子节点无显式 status=默认 okay）",
         r_has(PHY0, "reg", "权威件写法：PHY 节点不带 status，默认 okay")),
        ("gmac0 PHY reg=<0x1>", r_cells(PHY0, "reg", 1)),
        ("gmac0 PHY 必须带 eee-broken-1000t（关 1000T 的 EEE）：vendor 6.1 的"
         " stmmac 恒以 rx_clk_runs_in_lpi=0 调 phy_init_eee ⇒ clk_stop_enable=1 ⇒"
         " LPI 期间停 xMII RX 时钟，唤醒竞争失败即静默丢帧（carrier 仍 up、"
         "协商仍 1000M、错误计数不涨、拔插即恢复）",
         r_has(PHY0, "eee-broken-1000t")),
        ("gmac0 PHY 不得带 eee-broken-100tx（100M 的 EEE 无害，无需连坐）",
         r_not_has(PHY0, "eee-broken-100tx")),
        ("gmac0 PHY 复位脚 = <&gpio4 PA11 ACTIVE_LOW>（snps,reset-gpio，出厂原值）",
         r_gpio(G0, "snps,reset-gpio", GPIO4, 11, 1)),
        ("gmac0 PHY 复位时序 = 0/20000/100000 us（出厂原值，短了 PHY 起不来）",
         r_cells_all(G0, "snps,reset-delays-us", [0, 20000, 100000])),
        ("gmac0 snps,axi-config 在位（AXI 突发参数，缺则吞吐异常）",
         r_has(G0, "snps,axi-config")),
        ("gmac0 snps,mtl-tx-config 在位（TX 队列，缺则发送队列退化）",
         r_has(G0, "snps,mtl-tx-config")),
    ]),
    ("(2e) eth1 = RTL8111@pcie2x1l1；板载 WiFi = pcie2x1l0（PCIe）", [
        ("pcie2x1l1 okay（RTL8111 宿主，缺则 eth1 消失）", r_status(PCIE_RTL8111)),
        ("pcie2x1l1 reset-gpio = <&gpio4 PA2 ACTIVE_HIGH>（权威件原值）",
         r_gpio(PCIE_RTL8111, "reset-gpios", GPIO4, 2, 0)),
        ("pcie2x1l0 **必须 disabled**（2026-12-04 决定：WiFi 本树不用。主线 brcmfmac 与 "
         "BCM43752a2 固件握手失败 FW failed to initialize；GG 线跑 vendor 6.1 + 厂商固件才正常）",
         r_status(PCIE_WIFI, "disabled")),
        ("pcie2x1l0 reset-gpio 保留 = <&gpio1 PB4 ACTIVE_HIGH>（PERST#，节点 disabled 时不驱动，留作审计对照）",
         r_gpio(PCIE_WIFI, "reset-gpios", GPIO1, 12, 0)),
        ("pcie2x1l0 rockchip,skip-scan-in-resume 保留（同上，disabled 时无效）",
         r_has(PCIE_WIFI, "rockchip,skip-scan-in-resume")),
        ("pcie2x1l2 disabled（mini PCIe 4G 座走 USB 通道，PCIe lane 出厂即关）",
         r_status(PCIE_MINIPCIE, "disabled")),
        ("pcie2x1l1 linux,pci-domain=3（udev 依此把 RTL8111 命名为 eth1）",
         r_cells(PCIE_RTL8111, "linux,pci-domain", 3)),
        ("pcie2x1l1 bus-range=0x30..0x3f（⇒ BDF 0003:31:00.0，与 udev 规则一致）",
         r_cells_all(PCIE_RTL8111, "bus-range", [0x30, 0x3f])),
    ]),
    ("(2e+) 板载无线：**本树整体关闭**（pcie2x1l0 + WL_REG_ON 全 disabled，2026-12-04）；"
     "wlan-platdata 属厂商平台件，本树从未移植 —— /wireless-wlan 节点必须不存在。"
     "sdio 主控必须保持出厂 disabled —— 本仓曾 bring-up 过 &sdio，2026-11-30 撤回："
     "AP6275P 的 P 是 PCIe 版（同系列 AP6275S 才是 SDIO），且 SDIO m1 的 A0~A5 与蓝牙 "
     "uart8_m1 的 A2~A5 物理重叠，一块 PCB 不可能同时接给两者", [
        ("/wireless-wlan 必须不存在（厂商 wlan-platdata 不在本树；有它反而会等一个不存在的驱动）",
         r_absent(WLAN, "vendor 平台件，本树不移植")),
        ("sdio 主控 mmc@fe2d0000 必须 disabled（出厂原值；bring-up 会与蓝牙 UART 抢 A0~A5，"
         "还会把 IO1=GPIO3_A0 一起占掉）",
         r_status(SDIO, "disabled")),
        ("/sdio-pwrseq 必须不存在（撤回的增强②；留着就白占 REG_ON 脚与 32k 时钟）",
         r_absent(PWRSEQ, "2026-11-30 撤回 SDIO bring-up")),
        ("/wireless-bluetooth disabled（本项目不用蓝牙：释放 A2~A5 与 3 个 BT 控制脚）",
         r_status(BT, "disabled")),
        ("uart8(ttyS8) disabled（BT 的 UART 主机侧；规格书对外串口只有 ttyS0/S2/S3/S7）",
         r_status(UART8, "disabled")),
        ("aliases mmc0=eMMC（出厂序号，rootfs mmcblk0 稳定）",
         r_str(ALIASES, "mmc0", EMMC)),
        ("aliases mmc1=TF（出厂序号）", r_str(ALIASES, "mmc1", TF)),
        # 注意：mmc2 不写在本仓 dts 里，它由内核树的 rk3588-linux.dtsi 提供
        # （`mmc2 = &sdio;`）——判据对着**编译产物**写，不能照 dts 文本写。
        ("aliases mmc2=sdio（出厂序号；主控 disabled 也必须保留，否则块设备序号漂移）",
         r_str(ALIASES, "mmc2", SDIO)),
    ]),
    ("(2f) USB 全家：USB2 host ×2 组 + USB3 drd/host glue", [
        ("usbdrd3_0 glue okay", r_status("/usbdrd3_0")),
        ("usbdrd_dwc3_0 okay（USB OTG 调试口，非 Type-C）", r_status("/usbdrd3_0/usb@fc000000")),
        ("usbdrd_dwc3_0 dr_mode=host（OTG 口出厂按 host 用，角色靠 u2phy0 检测）",
         r_str("/usbdrd3_0/usb@fc000000", "dr_mode", "host")),
        ("usbdrd_dwc3_0 带 extcon（接 u2phy0，出厂原值；去掉则角色不再跟随 PHY）",
         r_has("/usbdrd3_0/usb@fc000000", "extcon",
               "定昌出厂 dtsi：extcon = <&u2phy0>")),
        ("usbhost3_0 glue okay（USB3.0 外置座子，多盘扩展主通道）",
         r_status("/usbhost3_0")),
        ("usbhost_dwc3_0 okay", r_status("/usbhost3_0/usb@fcd00000")),
    ] + [("usb2 %s okay" % p, r_status(p)) for p in USB2_NODES]),
    ("(2g) 显示与采集：双 HDMI + HDMI-IN", [
        ("hdmi0 okay", r_status("/hdmi@fde80000")),
        ("hdmi1 okay", r_status("/hdmi@fdea0000")),
        ("hdmirx okay（HDMI IN 采集，缺则直播机功能丢失）", r_status(HDMIRX)),
    ]),
    ("(2h) PMIC = RK806 单体（SPI attach）：出厂形态对齐（关机走 pmic-power-off pinctrl，"
     "板上 DTB 无 system-power-controller 属性；不得误加主线裸名）", [
        ("rk806 无主线裸名 system-power-controller（误加不会被 vendor 6.1 识别）",
         r_not_has(PMIC, "system-power-controller", "A588 出厂 DTB 无此属性")),
    ]),
    ("(2i) 板载 SYS LED = GPIO4_B0 高有效 + heartbeat（2026-12-04 实机双向取证："
     "拉低灯灭、拉高灯亮，heartbeat 时 brightness 在 0/1 跳。旧口径 GPIO3_B7 是错的 —— "
     "那本是 GT911 触摸屏 reset 脚，灯不接在那儿）", [
        ("/leds 节点存在且 compatible=gpio-leds", r_has("/leds", "compatible")),
        ("work_led 引脚 = <&gpio4 PB0 ACTIVE_HIGH>（实机确证的那颗脚）",
         r_gpio(LEDS, "gpios", GPIO4, 8, 0)),
        ("work_led 默认触发器 = heartbeat（出厂原值，实机在跳）",
         r_str(LEDS, "linux,default-trigger", "heartbeat")),
        ("work_led 绝不可指向 GPIO3_B7（那是 GT911 触摸 reset：心跳闪一颗没人看的灯，面板长期常亮）",
         r_gpio_not(LEDS, "gpios", GPIO3,
                    "GPIO3_B7 是 GT911 触摸屏 reset 脚，不是指示灯")),
    ]),
    ("(2j) 负载开关正向断言：定昌出厂件里 4G 3.8V 与 USB host 5V 都是 GPIO 使能的 "
     "regulator-fixed，TF 3.3V 是常供轨；缺任一 = 对应接口不上电。"
     "反过来，fan / vcc3v3-pcie 出厂件里确实没有，反向断言一并保留", [
        ("/fan-regulator 不得存在（风扇口只有电源，无 GPIO 使能）",
         r_absent(FAN, "定昌出厂件无此轨")),
        ("/vcc-3v8-4g 必须存在（4G / mini-PCIe 位 3.8V）",
         r_has(V38, "compatible", "定昌出厂 dts 有 vcc-3v8-4g")),
        ("vcc-3v8-4g 使能脚 = <&gpio3 PB4 ACTIVE_HIGH>（出厂原值）",
         r_gpio(V38, "gpio", GPIO3, 12, 0)),
        ("vcc-3v8-4g 常开（regulator-always-on：模组待机也要供电）",
         r_has_bool(V38, "regulator-always-on")),
        ("/vcc5v0-host 节点保留（供出厂审计对照），但 status 必须 disabled —— GPIO4_B0 是面板灯",
         r_has(V5H, "compatible", "保留节点名以对照出厂审计")),
        ("vcc5v0-host 使能脚仍是 <&gpio4 PB0>（原值保留；disabled 时不驱动）",
         r_gpio(V5H, "gpio", GPIO4, 8, 0)),
        ("vcc5v0-host status = disabled（若 enabled 会把灯脚长期拉高 ⇒ 灯常亮、心跳无效）",
         r_status(V5H, "disabled")),
        ("4 个 USB2 PHY 口的 phy-supply 必须指向 vcc5v0_usb（常开 5V 轨）",
         _u2phy_phy_supply_rule()),
        ("/vcc3v3-pcie 不得存在（mini PCIe 3.3V 由 3V3 直供，出厂无此轨）",
         r_absent(V33P, "定昌出厂件无此轨")),
        ("/vcc-3v3-sd-s0 必须存在（TF 卡 3.3V 轨，出厂 dtsi 原值）",
         r_has(V33SD, "compatible", "定昌出厂 dtsi 有 vcc-3v3-sd-s0")),
        ("mini PCIe(4G) 口与板载 WiFi 都不得引用 vpcie3v3-supply（会等一个不存在的轨）",
         r_not_has(PCIE_MINIPCIE, "vpcie3v3-supply", "出厂无此电源模型")),
        ("板载 WiFi 口不得引用 vpcie3v3-supply（模组只由 WL_REG_ON 上电）",
         r_not_has(PCIE_WIFI, "vpcie3v3-supply", "出厂无此电源模型")),
        ("TF 槽必须引用 vmmc-supply（指向 vcc-3v3-sd-s0，出厂原值）",
         r_has("/mmc@fe2c0000", "vmmc-supply",
               "定昌出厂 dtsi：vmmc-supply = <&vcc_3v3_sd_s0>")),
    ]),
]

RULES = [(name, rule) for _, items in GROUPS for name, rule in items]


def run_rules(nodes, phandles, verbose=True, groups=None):
    fails = []
    for group, items in (groups or GROUPS):
        if verbose:
            print("--- %s" % group)
        for name, rule in items:
            try:
                err = rule(nodes, phandles)
            except Exception as exc:                 # 判据自身异常必须算失败
                err = "判据执行异常: %r" % (exc,)
            if err:
                fails.append((name, err))
                if verbose:
                    print("  ❌ %s —— %s" % (name, err))
            elif verbose:
                print("  ✅ %s" % name)
    return fails


# ---------------------------------------------------------------- 合成 DTB 树（= 权威件编译后的预期形态）
def synth_tree():
    t = {
        "/": {},
        G0: {"status": _s("okay"), "phy-mode": _s("rgmii-rxid"),
             "clock_in_out": _s("output"), "tx_delay": _p32(0x43),
             "snps,reset-gpio": _p32(0x02, 11, 1),
             "snps,reset-delays-us": _p32(0, 20000, 100000),
             "snps,axi-config": _p32(0x06),
             "snps,mtl-tx-config": _p32(0x07),
             "phandle": _p32(0x01)},
        PHY0: {"reg": _p32(1), "eee-broken-1000t": b""},
        PCIE_RTL8111: {"status": _s("okay"),
                       "reset-gpios": _p32(0x02, 2, 0),
                       "linux,pci-domain": _p32(3),
                       "bus-range": _p32(0x30, 0x3f)},
        PCIE_WIFI: {"status": _s("disabled"),
                    "reset-gpios": _p32(0x03, 12, 0),
                    "rockchip,skip-scan-in-resume": b""},
        PCIE_MINIPCIE: {"status": _s("disabled")},
        GPIO4: {"phandle": _p32(0x02)},
        GPIO1: {"phandle": _p32(0x03)},
        "/pinctrl": {},
        EMMC: {"status": _s("okay"), "bus-width": _p32(8),
               "mmc-hs400-enhanced-strobe": b""},
        TF: {"status": _s("okay"), "no-sdio": b"", "vmmc-supply": _p32(0x01)},
        SATA0: {"status": _s("okay")},
        "/hdmi@fde80000": {"status": _s("okay")},
        "/hdmi@fdea0000": {"status": _s("okay")},
        HDMIRX: {"status": _s("okay")},
        "/usbdrd3_0": {"status": _s("okay")},
        "/usbdrd3_0/usb@fc000000": {"status": _s("okay"), "dr_mode": _s("host"),
                                    "extcon": _p32(0x07)},
        "/usbhost3_0": {"status": _s("okay")},
        "/usbhost3_0/usb@fcd00000": {"status": _s("okay")},
        PMIC: {},
        # 板载 SYS LED：/leds/work = GPIO4_B0 ACTIVE_HIGH + heartbeat（实机取证）
        GPIO3: {"phandle": _p32(0x06)},
        "/leds": {"compatible": _s("gpio-leds")},
        LEDS: {"gpios": _p32(0x02, 8, 0),
               "linux,default-trigger": _s("heartbeat")},
        # 电源轨：4G 3.8V（GPIO3_B4）、USB host 5V（GPIO4_B0，但必须 disabled ——
        # 那颗脚是面板灯）、常开 5V（vcc5v0_usb，PHY 的 phy-supply 指这里）、TF 3.3V
        V38: {"compatible": _s("regulator-fixed"), "gpio": _p32(0x06, 12, 0),
              "regulator-always-on": b""},
        V5H: {"compatible": _s("regulator-fixed"), "gpio": _p32(0x02, 8, 0),
              "status": _s("disabled")},
        V5U: {"compatible": _s("regulator-fixed"), "regulator-always-on": b"",
              "phandle": _p32(0x30)},
        V33SD: {"compatible": _s("regulator-fixed")},
        # 板载无线：本树整体关闭（pcie2x1l0 disabled、无 wlan-platdata 节点）；
        # sdio 主控保持出厂 disabled；蓝牙与 uart8 按本项目需求关闭
        GPIO0: {"phandle": _p32(0x04)},
        SDIO: {"status": _s("disabled")},
        BT: {"status": _s("disabled")},
        UART8: {"status": _s("disabled")},
        ALIASES: {"mmc0": _s(EMMC), "mmc1": _s(TF), "mmc2": _s(SDIO)},
    }
    for p in U2PHY_PORTS:
        t[p] = {"status": _s("okay"), "phy-supply": _p32(0x30)}
    for p in USB2_NODES:
        t[p] = {"status": _s("okay")}
    for p in IP_BLOCKS:
        t[p] = {"status": _s("okay")}
    t[IP_TRNG] = {"status": _s("okay")}
    for p in IP_OFF:
        t[p] = {"status": _s("disabled")}
    return t


def selftest():
    import os
    import tempfile
    bad = 0
    tmp = tempfile.mkdtemp(prefix="bpc-a588-")

    # ① 合成正例：全绿
    pos = os.path.join(tmp, "pos.dtb")
    open(pos, "wb").write(build_dtb(synth_tree()))
    nodes, phandles, offs = parse_fdt(pos)
    fails = run_rules(nodes, phandles, verbose=False)
    if not fails:
        print("  ✅ 正例合成 DTB：%d 条断言全绿（parse_fdt + 判据全链路）" % len(RULES))
    else:
        print("  ❌ 正例合成 DTB 仍有 %d 条红：%s" % (len(fails), fails[:6]))
        bad += 1

    # ② 字节级负例：每处篡改必须精确引入恰好 1 条红
    def pic(path, prop):
        return offs[(path, prop)]

    cases = [
        ("tx_delay 0x43→0", [(pic(G0, "tx_delay"), b"\x00\x00\x00\x00")]),
        ("phy-mode rgmii-rxid→rgmii", [(pic(G0, "phy-mode"), b"rgmii\x00\x00\x00")]),
        ("SATA0 okay→disab", [(pic(SATA0, "status"), b"disab")]),
        ("mpp-srv okay→disab", [(pic("/mpp-srv", "status"), b"disab")]),
        ("rk806 误加裸名 system-power-controller", None),  # 特例：整属性新增，从树里构造
        ("pcie2x1l1 引脚 PA2→PA3", [(pic(PCIE_RTL8111, "reset-gpios") + 4, _p32(3))]),
        ("hdmirx okay→disab", [(pic(HDMIRX, "status"), b"disab")]),
        ("usbhost3_0 okay→disab", [(pic("/usbhost3_0", "status"), b"disab")]),
        ("pcie2x1l0 被误启用（WiFi 无可用固件，只会刷 FW init 失败）", None,
         lambda t: t[PCIE_WIFI].__setitem__("status", _s("okay"))),
        ("sdio 主控被误 bring-up（与蓝牙 UART 抢 A0~A5、还占掉 IO1）", None,
         lambda t: t[SDIO].__setitem__("status", _s("okay"))),
        ("蓝牙节点被误开（A2~A5 与 3 个 BT 控制脚重新被占）", None,
         lambda t: t[BT].__setitem__("status", _s("okay"))),
        ("aliases mmc2 改址（WiFi 序号漂移，块设备命名跟着变）", None,
         lambda t: t[ALIASES].__setitem__("mmc2", _s("/mmc@fe2d0001"))),
        ("gmac0 PHY 误删 eee-broken-1000t（EEE 复活 → 静默丢包风险）", None,
         lambda t: t[PHY0].pop("eee-broken-1000t")),
        ("gmac0 PHY 复位时序 20000→2000us", [(pic(G0, "snps,reset-delays-us") + 4, _p32(2000))]),
        ("pcie2x1l1 bus-range 0x30→0x40（eth1 命名失配）", [(pic(PCIE_RTL8111, "bus-range"), _p32(0x40))]),
        ("work_led 触发器 heartbeat→timer（灯变常亮，看不到心跳）", None,
         lambda t: t[LEDS].__setitem__("linux,default-trigger", _s("timer"))),
        ("work_led 误指向 GPIO3_B7（GT911 触摸 reset，心跳闪一颗没人看的灯）", None,
         lambda t: t[LEDS].__setitem__("gpios", _p32(0x06, 15, 0)), 2),
        ("work_led 极性 HIGH→LOW（灯常亮/常灭，看不出状态）", None,
         lambda t: t[LEDS].__setitem__("gpios", _p32(0x02, 8, 1))),
        ("vepu 擅自使能（出厂 disabled，与 rkvenc 重叠白占资源）", None,
         lambda t: t["/vepu@fdb50000"].__setitem__("status", _s("okay"))),
        ("rng 被关掉（出厂 okay，关掉则 hw_random 退到软件熵池）", None,
         lambda t: t[IP_TRNG].__setitem__("status", _s("disabled"))),
        ("删掉 vcc5v0-host 轨（4 个 USB Host 口无 5V）", None,
         lambda t: t.pop(V5H), 3),
        ("删掉 vcc-3v8-4g 轨（4G / mini-PCIe 位不上电）", None,
         lambda t: t.pop(V38), 3),
        ("vcc-3v8-4g 使能脚 PB4→PB5（点错脚）", None,
         lambda t: t[V38].__setitem__("gpio", _p32(0x06, 13, 0))),
        ("vcc5v0-host 被误启用（GPIO4_B0 是面板灯，灯会常亮、心跳失效）", None,
         lambda t: t[V5H].__setitem__("status", _s("okay"))),
        ("USB2 PHY 的 phy-supply 指向非 5V 轨（PHY 拿不到 regulator ⇒ 所有 USB 口失效）", None,
         lambda t: t[U2PHY_PORTS[0]].__setitem__("phy-supply", _p32(0x02))),
        ("TF 槽去掉 vmmc-supply（卡槽无 3.3V，TF 不识别）", None,
         lambda t: t[TF].pop("vmmc-supply")),
        ("usbdrd_dwc3_0 改回 otg（出厂是 host）", None,
         lambda t: t["/usbdrd3_0/usb@fc000000"].__setitem__("dr_mode", _s("otg"))),
        ("凭空补 fan-regulator 轨（EVB7 残留）", None,
         lambda t: t.__setitem__(FAN, {"compatible": _s("regulator-fixed"),
                                       "gpio": _p32(0x02, 5, 0)})),
        ("mini PCIe 挂上 vpcie3v3-supply（等一个不存在的轨，模块不上电）", None,
         lambda t: t[PCIE_MINIPCIE].__setitem__("vpcie3v3-supply", _p32(0x01))),
    ]
    for i, case in enumerate(cases):
        name, patches = case[0], case[1]
        mutator = case[2] if len(case) > 2 else None
        expect = case[3] if len(case) > 3 else 1
        dst = os.path.join(tmp, "neg%d.dtb" % i)
        if mutator is not None:
            tr = synth_tree()
            mutator(tr)
            open(dst, "wb").write(build_dtb(tr))
        elif patches is None:
            tr = synth_tree()
            tr[PMIC]["system-power-controller"] = b""
            open(dst, "wb").write(build_dtb(tr))
        else:
            d = bytearray(open(pos, "rb").read())
            for off, new in patches:
                d[off:off + len(new)] = new
            open(dst, "wb").write(bytes(d))
        try:
            nn, pp, _ = parse_fdt(dst)
            got = [f[0] for f in run_rules(nn, pp, verbose=False)]
        except Exception as exc:
            print("  ❌ 负例[%s] 解析失败: %r" % (name, exc))
            bad += 1
            continue
        if len(got) == expect:
            print("  ✅ 负例[%s] 精确报红 %d 条" % (name, expect))
        else:
            print("  ❌ 负例[%s] 期望 %d 条红，实得 %d 条 %s" % (name, expect, len(got), got))
            bad += 1

    # ③ 判据自身异常必须算失败（不能静默吞掉）
    boom = [("异常自测", [("故意抛异常",
                          lambda n, ph: (_ for _ in ()).throw(RuntimeError("boom")))])]
    if len(run_rules({}, {}, verbose=False, groups=boom)) != 1:
        print("  ❌ 判据抛异常未被计为失败")
        bad += 1
    else:
        print("  ✅ 判据抛异常被计为失败")

    total = 1 + len(cases) + 1
    print("[selftest] %d/%d 例通过（判据 %d 条）" % (total - bad, total, len(RULES)))
    return 0 if bad == 0 else 1


def main(argv):
    if "--selftest" in argv[1:]:
        print("--- board-parity-check(A588) 判据自测（内存合成 DTB + 字节级负例）---")
        return selftest()
    args = [a for a in argv[1:] if not a.startswith("--")]
    if len(args) != 1:
        print("用法: python3 tools/board-parity-check.py <dtb> | --selftest", file=sys.stderr)
        return 2
    dtb = args[0]
    try:
        nodes, phandles, _ = parse_fdt(dtb)
    except Exception as exc:
        print("!! 无法解析 DTB %s: %s" % (dtb, exc), file=sys.stderr)
        return 2
    print("[dtb] %s —— %d 节点 / %d phandle" % (dtb, len(nodes), len(phandles)))
    fails = run_rules(nodes, phandles)
    if fails:
        print("!! DTB 自证失败 %d/%d 条" % (len(fails), len(RULES)), file=sys.stderr)
        return 1
    print("    ✅ DTB 自证通过（%d/%d）：SoC IP 块 / 存储 / gmac0 时序 / 双 PCIe / "
          "USB 全家 / HDMI·HDMI-IN / RK806 出厂形态" % (len(RULES), len(RULES)))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
