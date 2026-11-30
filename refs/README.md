# refs/ — 对照基线

## rk3588-dc-a588-fnos-official.dtb

来源：GG-DTB 真值库 `05_fnOS_Armbian_20260903`（整盘镜像
`GB-FNNAS-A588-EMMC-20260903-120645.img` 的 BOOT 分区
`/dtb/rockchip/rk3588-dc-a588.dtb`，官方飞牛固件实机验证可启动、WiFi 正常）。

- sha256：`6380e0df5ddaad3931e20884f2905b6f3c8496cdf763d0f69f5f5e00d13390f3`
- 内核树家族指纹：`rockchip,iommu-v2` ×21、`rockchip,rk3588-iommu` ×0
  → **vendor 6.1（RK SDK）家族**（不是 unifreq 6.18，与 lyw-hk 的 H88K 不同）
- 用途：CI 里与本仓编译产物做 WiFi PCIe 等关键链路的**语义对照**
  （phandle 编号差异非语义，不作逐字节对比）。

反编译：

```sh
dtc -I dtb -O dts rk3588-dc-a588-fnos-official.dtb -o official.dts
```
