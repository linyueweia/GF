# vendor-baseline — vendor 6.1 版 DTS 留档（2026-11-30 废弃）

- rk3588-dc-a588-vendor.dts / .dtsi：GG 仓同步来的厂商版 DTS
  （vendor 6.1 SDK 树编译，与厂商魔改飞牛固件 GB-FNNAS-A588 配套）。
- 废弃原因（用户裁定）：魔改固件内核不是官方飞牛内核、不能在线更新、
  GPU 驱动装不上；GF 目标改为移植官方飞牛内核（unifreq/linux-6.18.y）。
- 仅作对照参考，不参与构建。
