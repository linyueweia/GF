# GF — 定昌 DC-A588 (RK3588) 跑飞牛 fnOS

参照 [lyw-hk](https://github.com/linyueweia/lyw-hk)（H88K 飞牛适配仓）的结构与配方建立，
方法论逐条移植，板级判据全部换成 DC-A588 实机取证。

## 一句话结论

**DC-A588 有可用的官方飞牛镜像（`GB-FNNAS-A588-EMMC` 系列，实机已验证：系统、WiFi 正常）。**
本仓的配方比 lyw-hk 更保守：**拿官方母本，只换一件（板级 DTB），其余一律保持官方原样**。

| 对比项 | lyw-hk（H88K） | GF（DC-A588） |
|---|---|---|
| 官方镜像能不能起 | 不能（T6 母本救场，换三件） | **能**（实机已验证） |
| 替换件 | u-boot + DTB + fnEnv.txt | **只有 DTB** |
| 引导链 | bootflow → boot.scr → fnEnv.txt | boot.scr → armbianEnv.txt |
| 内核树 | unifreq/linux-6.18.y（飞牛 6.18 trim） | vendor 6.1（`armbian/linux-rockchip @ rk-6.1-rkr5.1`，指纹 `iommu-v2` ×21） |
| u-boot | 必须换 | **不动** |

> 树的选择依据：H88K 的飞牛内核是 unifreq 6.18 trim 树（`rockchip,rk3588-iommu`），
> 所以 lyw-hk 在 unifreq 树里编。DC-A588 的飞牛官方固件内核指纹是
> `rockchip,iommu-v2` ×21、`rk3588-iommu` ×0 —— **vendor 6.1（RK SDK）家族**，
> 与 GG 仓 CI 同款树、与 r35 固件实机验证同源。

## 配方（一件替换 + 一键校验）

| # | 件 | 位置 | 来源 |
|---|---|---|---|
| 1 | 板级 DTB | p1 `/dtb/rockchip/rk3588-dc-a588.dtb` | 本仓 CI 产物（vendor 6.1 树编出） |

引导链（官方机制，一行别自造）：
`boot.scr` → 读 `armbianEnv.txt`（`fdtfile=rockchip/rk3588-dc-a588.dtb`）→ `booti`。
`armbianEnv.txt` 只校验/补 `fdtfile` 这一个键，整份文件不重写。

## 目录

```
dts/
  rk3588-dc-a588.dts        板级入口（与 GG 仓同源：bootargs 修复 + fiq-debugger 关闭等）
  rk3588-dc-a588.dtsi       板级 dtsi（USB3 host+extcon 等）
build-dtb.sh                在 vendor 6.1 内核树里编 DTB（lyw-hk 同款方法论，CI 用）
build-a588-fnos.sh          装配镜像：官方母本 + 只换 DTB + 分区表自洽收尾
tools/
  verify-a588-dts.sh        DTB 硬门禁（/chosen 无 bootargs / fiq 关 / WiFi PCIe / iommu-v2 指纹 / EEE / PMIC / pinctrl -@）
  verify-image.sh           镜像自证（分区表 / DTB 逐字节 / 引导链三要素 / rootfs）
  console-rootfs-gate.py    挂根/控制台复合门禁（GG 仓同款，含 --selftest）
  gpt-fix.py                GPT 校验/修复/换 PARTUUID（三仓通用同一份）
refs/
  rk3588-dc-a588-fnos-official.dtb   飞牛官方真件 DTB（GB-FNNAS-A588-EMMC-20260903 BOOT 分区提取），
                                     对照基线，sha256 见 SHA256SUMS
docs/                       实机踩坑与配方记录
.github/workflows/          build-dtb.yml / build-fnos-dc-a588.yml
```

## 用法

```bash
# 1) 编 DTB（CI 里也这么跑）
bash build-dtb.sh                     # 产物 dist/rk3588-dc-a588.dtb

# 2) 装配镜像（BASE 用定昌官方飞牛母本）
BASE=/path/GB-FNNAS-A588-EMMC-*.img \
DTB=dist/rk3588-dc-a588.dtb \
OUT_DIR=out bash build-a588-fnos.sh

# 3) 自证
sudo -E DTB=dist/rk3588-dc-a588.dtb bash tools/verify-image.sh out/fnos_Dc-a588.img
```

## CI

- `Build DTB only`（`.github/workflows/build-dtb.yml`）：编 DTB + 全套硬门禁
  + 与官方真件 WiFi 链路语义对照 + 上传产物
- `Build fnOS DC-A588 Image`（`.github/workflows/build-fnos-dc-a588.yml`）：
  拉官方母本（输入/仓库变量 `BASE_IMAGE_URL`，GitHub 直连不稳自动走 ghfast.top /
  gh-proxy.com 镜像）→ 装配 → 自证 → 发 release

## 本板 DTB 必须包含的项（CI 门禁逐条断言）

- `model = "DCZTL DC A588"` + `compatible = dcztl,dc-a588`
- `/chosen` **无 bootargs**（2026-11-30 实机事故：继承的
  `root=PARTUUID=614e0000-0000` 让内核挂根失败进 initramfs 急救 shell）
- fiq-debugger **disabled** + uart2 **okay**（否则 ttyS2 不出现，串口无日志）
- WiFi AP6275P：`pcie@fe170000`(pcie2x1l0) okay + `reset-gpios=<&gpio1 RK_PB4>`
  + `rockchip,skip-scan-in-resume`
- PMIC rk806 + `rockchip,system-power-controller`（poweroff 真断电）
- `eee-broken-1000t`（RTL8211F + stmmac 静默丢包，H88K 同款坑）
- USB3 口 `dr_mode = "host"` + `extcon = <&u2phy0>`
- 蓝牙 **disabled**（有意裁定：无 BT 驱动配套，规格书对外串口另有安排）
- SoC 指纹：`rockchip,iommu-v2` ≥10 且无 `rockchip,rk3588-iommu`
  （vendor 6.1 树标志；出现后者 = 树用错成 unifreq）

## 刷写完必做：GPT 按目标盘适配（若母本是 GPT）

镜像只写到盘头部时，GPT 备份表仍指向镜像末尾 → 内核严格校验失败 →
`mmcblk1:` 后面不出 `p1 p2` → 卡死 `Waiting for root device`。刷完对目标盘跑：

```sh
python3 tools/gpt-fix.py /dev/sdX --apply --renew-partuuid=2
fdisk -l /dev/sdX                        # 必须能看到 p1 / p2
python3 tools/gpt-fix.py /dev/sdX        # 必须输出「GPT 全字段自洽」
```

（母本若是 MBR，`gpt-fix.py` 自动跳过；`--renew-partuuid=2` 是为了 TF 卡
与 eMMC 同源系统并存时不挂错根，`boot.cmd` 现场取 `part uuid`，不用改引导文件。）

## 已知边界

- 母本里 BootROM 只认 eMMC 启动顺序与出厂一致；换卡引导行为以官方母本为准。
- 本仓不解决 fnOS 应用层问题（存储池/应用中心等），只保证 DT 层与官方真件
  语义一致 + 引导链原样。
