# vendor-baseline — vendor 6.1 版 DTS 留档（2026-11-30 废弃）

- rk3588-dc-a588-vendor.dts / .dtsi：从 GG 仓 `factory/` 基线同步的厂商版 DTS
  （定昌 vendor 6.1 SDK 树的交付件，与厂商魔改飞牛固件 GB-FNNAS-A588 配套）。
  **注意**：GG 仓是另一套系统（iNextOS/Armbian + vendor 6.1），本仓是官方飞牛
  （unifreq 6.18）；这里只借同一块板的 DTS 原文作对照，不代表两仓同源。
- 废弃原因（用户裁定）：魔改固件内核不是官方飞牛内核、不能在线更新、
  GPU 驱动装不上；GF 目标改为移植官方飞牛内核（unifreq/linux-6.18.y）。
- 仅作对照参考，不参与构建。
