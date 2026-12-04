# GF — 定昌 DC-A588 (RK3588) 跑【官方飞牛】fnOS

参照 [lyw-hk](https://github.com/linyueweia/lyw-hk)（H88K 官方飞牛适配仓）建立，
方法论逐条移植，板级判据全部换成 DC-A588 取证。

> **与 GG 仓的边界：两套系统，不是「同一系统的两个适配」**
>
> 本仓 = 官方**飞牛 fnOS** 基镜像 + 三件替换（u-boot / DTB / fnEnv.txt），
> 根文件系统与内核体系都是飞牛的（`unifreq/linux-6.18.y`，可在线更新）。
> GG 仓 = 从 `jjm2473/armbian-easepi` 框架**整机构建**的 **iNextOS**（Debian/Armbian
> 派生，`linux-rk35xx-vendor` 6.1）—— 不同内核、不同 rootfs、不同包源、不同更新通道。
> 两仓只共享**板级事实**（同一块 DC-A588、同一份规格书与引脚坐标），DTB 节点路径
> 可互相取证；**内核相关属性必须各按自己的内核树裁定**。例如 GPU `compatible`：
> 本仓 `rockchip,rk3588-mali-csf` + `arm,mali-valhall`（6.18/panthor），
> GG 仓 `arm,mali-bifrost`（vendor 6.1/kbase）—— 这是内核差异，不是口径不一致。
> 任何一仓的结论都不得直接套到另一仓。

## 一句话结论

厂商的 DC-A588"飞牛"固件是**魔改版**：内核是 vendor 6.1、不是官方飞牛内核，
不能在线更新、GPU 驱动装不上（NPU 可以装）。
本仓的配方 = **官方 fnOS 基镜像 + 三件替换（u-boot / DTB / fnEnv.txt）**，
把 DC-A588 移植到**官方飞牛内核体系**（unifreq/linux-6.18.y，可在线更新内核）。

| 对比项 | lyw-hk（H88K） | GF（DC-A588） |
|---|---|---|
| 飞牛内核树 | unifreq/linux-6.18.y | **同一个树**（本仓目标 = 官方飞牛体系） |
| 母本 | 官方 T6 镜像（H88K 无可用官方镜像） | 官方 fnOS 基镜像（`fnnas-official-arm64-image_rockchip`） |
| 替换件 | u-boot + DTB + fnEnv.txt | **同款三件** |
| u-boot | H88K 实机验证件 | r35 固件引导块（DC-A588 实机验证过 DDR 初始化） |
| 引导链 | bootflow → boot.scr → fnEnv.txt | 同款 |

> 历史：2026-11-30 曾按"厂商魔改固件能跑"做过一版 vendor 6.1 配方（真件指纹
> `iommu-v2` ×21），当天被用户裁定废弃 —— 魔改固件内核不配官方飞牛体系。
> vendor 版 DTS 移入 `refs/vendor-baseline/` 留档。

## 配方（三件替换）

| # | 件 | 位置 | 来源 |
|---|---|---|---|
| 1 | u-boot 载荷 | 镜像 `[17408B, 16MiB)` | `uboot/dc-a588-first16m.bin`（r35 固件引导块，RKNS@0x8000 + FIT@0x800000；起点 LBA34 之后不碰母本 GPT） |
| 2 | 板级 DTB | p1 `/dtb/rockchip/rk3588-dc-a588.dtb` | 本仓 CI 产物（unifreq/linux-6.18.y 编出） |
| 3 | `fnEnv.txt` | p1 `/fnEnv.txt` | 官方键 + `kernelfile`（自动探测）+ `fdtfile`，**无 initrdfile** |

引导链（官方机制，一行别自造）：
`bootflow/distro boot` → p1 `/boot.scr` → 读 `fnEnv.txt` → `load` 内核与 `dtb/${fdtfile}` → `booti`。

## 功能目标（官方飞牛内核口径，CI 门禁逐条断言）

| 功能 | DT 口径 | 依据 |
|---|---|---|
| GPU | `gpu@fb000000` compatible 两串：`rockchip,rk3588-mali-csf` + `arm,mali-valhall`，okay；`gpu-panthor` 保持 disabled | 官方 T6 DTB 逐字同款。本内核 `DRM_PANFROST=m`/`DRM_PANTHOR=m`，`arm,mali-bifrost` 会被 panfrost 抢、`arm,mali-valhall-csf`/`rockchip,rk3588-mali` 会被 panthor 抢 |
| NPU | `rockchip,rk3588-rknpu` 三核一体（fdab 三段 reg）+ `iommu@fdab9000` 四 bank；`npu@fdac/fdad` 与 `iommu@fdaca/fdada` 保持 disabled | 官方 T6 DTB 逐节点；lyw-hk 实机三核 +63% |
| VPU/JPEG/RGA/IEP/AV1 | `mpp-service` + `rkv-decoder-v2` + `rkv-encoder-v2-core` ×2 + rga3/jpege/jpegd/iep 全开 | 飞牛厂商模块 of_match（lyw-hk 取证） |
| WiFi AP6275P | **整体关闭**：`pcie2x1l0@fe170000` disabled + `wifi_wl_reg_on`(GPIO0_C4) disabled | 2026-12-04 实机取证：上电、PCIe Gen1 x1 链路 up、`14e4:449d` 能枚举，但主线 brcmfmac 在固件握手处失败（`brcmf_pcie_download_fw_nvram: FW failed to initialize`）。这是 AP6275P/BCM43752a2 在主线 brcmfmac 上的已知问题（需特定版本厂商固件）；GG 线能正常用是因为跑 vendor 6.1 内核+厂商固件栈。本树不用 WiFi，故整条链路关闭，避免每次开机刷报错 |
| 千兆口 | gmac0 rgmii-rxid + tx_delay + `eee-broken-1000t` | RTL8211F 静默丢包（H88K 实机踩过） |
| HDMI 出 ×2 | hdmi0/1 okay + vp0/vp1 endpoint 图 | 出厂 okay |
| HDMI 入 | hdmi_receiver okay + det GPIO2_13 | 出厂 okay |
| eMMC/TF | hs400es / sdr104 | 出厂参数 |
| USB | `usb@fc000000` **otg**（OTG/刷机口）+ `fc400000`/`fcd00000` host + 2 组 EHCI/OHCI | 厂商真件 usbdrd3_0=otg、usbdrd3_1/usbhost3_0=host；官方 T6 同为 otg |
| 串口 | uart0/2/3/7 okay（ttyS0/S2/S3/S7），uart8 = 蓝牙（ttyS8），uart9(4G) 关 | 厂商真件同款；console=ttyS2,1500000 |
| RTC/音频/CAN/4G 供电 | hym8563 / es8388(主线 simple-card) / can0 / vcc-3v8-4g | 出厂 okay |
| 蓝牙 | uart8 + serdev `brcm,bcm43752-bt`（hci_bcm 主线驱动）+ BT_REG_ON=GPIO0_C6 / HOST_WAKE_BT=GPIO0_C5 / BT_WAKE_HOST=GPIO0_PA0 | 厂商用 bluetooth-platdata（不在本树），走主线等价物；内核 `BT_HCIUART_BCM=y` |
| 面板灯 / 风扇 | work LED = GPIO4_B0（heartbeat）；12V 风扇 = pwm3(GPIO3_B2)+pwm-fan，由**原厂** `pwm-fancontrol.service` 读 `/boot/board.json` 的 fan 段调速 —— **16℃ 起转 / 42℃ 全速**（`temp_div=350` 把真实 16..42℃ 映射到 fancontrol 的 45..120℃ 感知区间）；5V 风扇 = vcc5v0-fan(GPIO4_A5) 常开 | 2026-12-04 实机逐项取证：灯在 0/1 跳、pwm1 随假温度源实测 16℃→100 / 25℃→153 / 42℃→255 |
| IR 遥控 | **不移植**（remotectl 是 Android BSP 厂商驱动，本树没有） | 已知边界 |
| LCD/MIPI/触摸/摄像头 | 不移植（本板无屏） | 裁定 |

## 目录

```
dts/
  rk3588-dc-a588.dts        板级入口（官方飞牛树版；厂商版留档 refs/vendor-baseline/）
build-dtb.sh                在 unifreq/linux-6.18.y 里编 DTB（CI 用）
build-a588-fnos.sh          装配镜像：官方母本 + 三件 + GPT 收尾
tools/
  verify-a588-dts.sh        DTB 硬门禁（bootargs/GPU/NPU/媒体口径/WiFi/EEE/PMIC/无 /memory…）
  verify-image.sh           镜像自证（GPT/RKNS/FIT/u-boot 载荷逐字节/引导链/rootfs）
  console-rootfs-gate.py    挂根/控制台复合门禁（GG 仓同款，含 --selftest）
  gpt-fix.py                GPT 校验/修复/换 PARTUUID（三仓通用同一份）
  board-parity-check.py     console-gate 复用的 FDT 解析器
uboot/
  dc-a588-first16m.bin      r35 引导块 [17408B,16MiB)，实机验证过 DDR 初始化
refs/
  rk3588-dc-a588-fnos-official.dtb   厂商魔改飞牛固件真件 DTB（对照基线，vendor 6.1 家族指纹）
  vendor-baseline/          vendor 6.1 版 DTS 留档（11-30 废弃裁定）
docs/                       配方与踩坑
.github/workflows/          build-dtb.yml / build-fnos-dc-a588.yml
```

## 用法

```bash
# 1) 编 DTB（CI 里也这么跑）
bash build-dtb.sh                     # 产物 dist/rk3588-dc-a588.dtb

# 2) 装配镜像（BASE 用官方 fnOS 基镜像）
BASE=/path/fnnas-official-arm64-image_rockchip.img \
DTB=dist/rk3588-dc-a588.dtb \
UBOOT=uboot/dc-a588-first16m.bin \
OUT_DIR=out bash build-a588-fnos.sh

# 3) 自证
sudo -E DTB=dist/rk3588-dc-a588.dtb UBOOT=uboot/dc-a588-first16m.bin \
     bash tools/verify-image.sh out/fnos_Mainland-PE_arm_12_DCZTL-DC-A588.img
```

## CI

- `Build DTB only`：clone unifreq/linux-6.18.y → 编 DTB → 全套硬门禁 → 抽查树外模块匹配串 → 上传产物
- `Build fnOS DC-A588 Image`：拉官方基镜像（linyueweia/fnnas-base-images release，
  直连失败自动走 ghfast.top / gh-proxy.com）→ 装配 → 自证 → 发 release

## 关键坑（详见 docs）

1. `/chosen` 绝不能带 bootargs：厂商 SDK 硬编码 `root=PARTUUID=614e0000-0000`
   （Android 占位值）→ 挂根失败进 initramfs 急救 shell（2026-11-30 实机事故）
2. 不要写 `/memory`：官方 T6/unifreq 口径，内存由 u-boot `fdt_fixup_memory` 注入
3. DTB 必须与飞牛内核同树编译：unifreq 树的 SoC 级定义（`rockchip,rk3588-iommu`）
   与 vendor 树（`rockchip,iommu-v2`）不通用 —— 混用 = iommu/时钟/电源域绑定不上
4. fnOS 发行包的厂商模块按固定 of_match 找节点：`mpp-service`/`rkv-decoder-v2`/
   `rk3588-rknpu`/`mali-valhall`… 一条都不能少（CI 抽查）
5. u-boot 载荷必须保留母本 GPT：起点 17408B = LBA34（GPT 分区项区结束处）
6. 3.6G+ 镜像写进更大的卡/eMMC 必须把 GPT 备份表搬到盘尾（`tools/gpt-fix.py --apply`）
7. 刷卡与板上 eMMC 同源时换 `--renew-partuuid=2`，否则内核先挂 eMMC 的旧系统
8. **不要 mask `pwm-fancontrol.service`**：它是原厂 12V 风扇调速的唯一入口
   （读 `/boot/board.json` 的 fan 段 → `/usr/sbin/fancontrol` 写 pwm1）。
   mask 掉 = pwm-fan probe 后停在默认满速 255；board.json 的 fan 段留空 = 服务
   报 "No fan configuration found" 每开机 failed。两者必须成对正确。

## 已知边界

- u-boot 用 r35 引导块（DDR 初始化板级专属）；其 distro_bootcmd 能力已核对
  （boot.scr/booti/ext4/efi/GPT 字符串在位），首次实机验证注意串口观察
  `scan_dev_for_boot` 阶段；失败按 lyw-hk「u-boot 打点法」定位
- GPU：DT 层已按官方口径全开；能否安装飞牛 GPU 驱动取决于飞牛发行包的
  mali 模块版本（正是本仓移植要解决的问题，待实机验证）
- fnOS 应用层问题（存储池/应用中心）不在本仓范围
