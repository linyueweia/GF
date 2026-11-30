# DC-A588 飞牛 fnOS 可用配方（2026-11-30 建仓时固化）

## 结论

DC-A588 **有可用的官方飞牛镜像**：`GB-FNNAS-A588-EMMC-20260903-120645.img`
（GG-DTB 真值库 05_fnOS_Armbian 目录的提取来源；实机验证：启动、WiFi 正常）。

因此 GF 的配方比 lyw-hk（H88K）更保守：**官方母本 + 只换板级 DTB，其余一律不动**。
H88K 要换 u-boot/fnEnv 是因为它的官方镜像起不来；DC-A588 官方能起，
动引导块就是引入变量。

## 一、母本与替换件

母本结构（从真件提取目录判定，Armbian 底座）：

- BOOT 分区：全板型 dtb 库（450 个 dtb/dtbo，含 `dtb/rockchip/rk3588-dc-a588.dtb`）
  + overlay + `armbianEnv.txt` + `boot.scr`
- 官方真件 DTB 指纹：`sha256 6380e0df5ddaad3931e20884f2905b6f3c8496cdf763d0f69f5f5e00d13390f3`
  （refs/ 留档作对照基线）

只换：

| # | 件 | 位置 | 做法 |
|---|---|---|---|
| 1 | 板级 DTB | p1 `/dtb/rockchip/rk3588-dc-a588.dtb` | 本仓 CI 编译产物，sha256 落盘自校验 |

`armbianEnv.txt` 只校验/补 `fdtfile=rockchip/rk3588-dc-a588.dtb` 一个键。

引导链（官方机制）：`boot.scr` → `armbianEnv.txt` → `load dtb/${fdtfile}` → `booti`。
母本 `boot.cmd` 自带 `console=ttyS2,1500000`（console=both 时拼入）。

## 二、为什么 DTB 必须在 vendor 6.1 树里编（lyw-hk 方法论移植）

lyw-hk 的定案：**DTB 必须在飞牛内核同源树里编**，否则 SoC 级绑定
（iommu/时钟/电源域）配不上内核。树怎么选看飞牛内核本身：

| 板 | 飞牛内核 | 指纹 | 编 DTB 用的树 |
|---|---|---|---|
| H88K（lyw-hk） | unifreq 6.18 trim | `rockchip,rk3588-iommu` ×14 | unifreq/linux-6.18.y |
| DC-A588（本仓） | vendor 6.1（RK SDK） | `rockchip,iommu-v2` ×21 / `rk3588-iommu` ×0 | armbian/linux-rockchip @ rk-6.1-rkr5.1 |

DC-A588 指纹取证：对真件 DTB 反编译计数（2026-11-30，见 refs/）。
vendor 6.1 家族还有一个旁证：官方真件 BOOT 里是 450 个 Armbian 全板型 dtb
（含 hlink-h88k / nanopc-t6 等 Armbian vendor 树板卡）。

## 三、板级 DTB 的改造项（每条有出处）

| # | 项 | 原厂状态 | 本仓状态 | 依据 |
|---|---|---|---|---|
| 1 | `/chosen/bootargs` | 硬编码 `root=PARTUUID=614e0000-0000`（Android GPT 占位值） | **删除**（`/delete-property/`，继承链全部抹掉） | 2026-11-30 实机事故：刷机后挂根失败进 initramfs |
| 2 | fiq-debugger | okay（独占 uart2 → ttyFIQ0） | **disabled** + uart2 okay | 同日实机取证：console=ttyS2 静默失效，串口无日志 |
| 3 | WiFi AP6275P | PCIe（pcie2x1l0@fe170000 + PERST#=GPIO1_B4 + skip-scan-in-resume） | 保持，与官方真件语义逐项一致 | 真件对照 + r35 实机 |
| 4 | EEE | 无 | `eee-broken-1000t` | RTL8211F + stmmac 静默丢包（H88K 实机踩过） |
| 5 | 蓝牙 | okay | **disabled** | 有意裁定：无 BT 驱动配套；规格书对外串口另用 |
| 6 | USB3 口 | — | host + extcon u2phy0 | 与官方真件一致 |
| 7 | PMIC | rk806 | 补 `system-power-controller` | poweroff 真断电 |

## 四、门禁（CI 逐条断言）

DTB 层（`tools/verify-a588-dts.sh`）：身份 / 无 bootargs / fiq 关 + uart2 开 /
WiFi PCIe 链路 / iommu-v2 指纹 / PMIC 断电 / EEE / pinctrl -@ 编译完整性
/ console-rootfs-gate 复合门禁。
镜像层（`tools/verify-image.sh`）：分区表自洽 / DTB 逐字节 / 引导链三要素 /
p2 rootfs 在位 / 镜像内 DTB 再过一遍 DTB 门禁。
对照层：与 refs 官方真件做 WiFi PCIe 语义对照（两树都必须 fe170000 okay + reset-gpios）。

## 五、实机验收命令（上板直接跑）

```sh
cat /proc/cmdline                 # root=UUID=... console=ttyS2,1500000（无 PARTUUID=614e0000）
ls /dev/ttyS2                     # 在（fiq-debugger 已让位）
ls /dev/dri 2>/dev/null; lspci | grep -i wireless   # AP6275P 枚举
dmesg | grep -iE 'brcmfmac|43752'                     # WiFi 固件加载
```
