# uboot/ — DC-A588 u-boot 前 16MiB 载荷

## dc-a588-first16m.bin

来源：dc-a588-20261130-r35 固件镜像引导区（bytes [17408, 16MiB)，sha256 见 SHA256SUMS）。

- r35 固件在 DC-A588 实机验证过启动 —— DDR 初始化板级专属，这是唯一可靠来源
- 布局：RKNS@0x8000、FIT@0x800000（在整镜像坐标；本文件已含 17408B 偏移）
- 注入目标：官方 fnOS 基镜像 bytes [17408, 16MiB) —— 起点 = LBA34
  （GPT 分区项区结束处，不碰母本分区表）；止点 16MiB = 母本 p1 BOOT 之前
- 能力核对（字符串在位）：boot.scr / booti / scan_dev_for_boot / boot_targets /
  ext4 / efi / GPT
- 已知风险：非 bootflow 命令形态的 distro_bootcmd；首刷用串口观察
  scan_dev_for_boot 阶段，失败按 lyw-hk「u-boot 打点法」定位
