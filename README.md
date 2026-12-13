# TaishanPi4M-iPadOS

立创泰山派 4M 的 EDK2、UniXNU 与 iPadOS 17.7.11（`21H461`）HDMI 桌面移植，包含板级 UEFI RAM 启动器、eMMC ADMA2 驱动、Mali-G610 Metal 适配、内核补丁和 eMMC 持久化自启脚本。

## 设备信息

| 项目 | 配置 |
| --- | --- |
| 开发板 | 立创泰山派 4M，Rockchip RK3588，32 GiB LPDDR5，233 GiB HS400 eMMC |
| 系统 | iPadOS 17.7.11（`21H461` / `iPad7,1`），XNU `10063.141.1`，ARM64 |
| 引导 | 4M U-Boot `v2026.10` → EDK2 RAM 启动器（HDMI1 VP2/Esmart2 `1920x1080p60` GOP）→ UniXNU `0.1.0` |
| 存储 | eMMC `p4` 32 GiB `userdata`（前 8.95 GiB 为只读 `OS`+`SystemOS`，尾 4 GiB 为持久化可写 APFS `OwnerData`） |
| 图形与输入 | Mali-G610（`594 MHz`，PanVK + `NativeMaliMetal`），VOP2 零拷贝直出，`ohci0` 直连 USB 键鼠 |

## 本地构建

在 Linux 或 WSL Ubuntu 中准备 `edk2-rk3588`、UniXNU 工具链、ARM64 交叉编译器、`dtc`、`u-boot-tools` 和 Python 3。Apple iPadOS 17.7.11（`21H461`）IPSW 及相关专有组件需由构建者自行准备。

### EDK2 RAM 启动器

将 `edk2/Lckfb/TaishanPi4M`、`edk2/firmware-integration` 和 `edk2/ramdisk-firmware` 接入 `edk2-rk3588` 构建树，编译带 HDMI1 GOP 与只读内存盘支持的 RAM 启动器。

```bash
bash tools/build-debug-edk2.sh
```

### XNU 内核与桌面载荷

`unixnu/` 为 4M 桌面版完整板级配置与补丁树，包含：

- 低 4 GiB 写合并非缓存 ADMA2 弹跳窗口（`0x62100000`，解决 4M XNU 托管内存位于 4 GiB 以上的问题）。 [NativeEmmc.cpp](unixnu/package/Rk3588Emmc/NativeEmmc.cpp)
- 强符号 `evb10_range_is_file_backed()`，避免 Mali 钉住 vnode 文件映射页导致 `backboardd` 在应用启动时于 `vm_object_destroy()` 死锁。 [0008-mali-file-backed-check.patch](unixnu/patches/xnu/0008-mali-file-backed-check.patch)
- `board.toml` 启动参数（含 `no-lc=1`、`emmc=4`、`emmc-data-persist=1`、`rk3588-vop-direct=1`、`mali=8`）。 [board.toml](unixnu/board.toml)
- `ohci1` 板载 CH334R Hub 忽略修复与开机一次性自动上滑解锁。 [NativeUsb.cpp](unixnu/package/Opi5plusUsb/NativeUsb.cpp) · [NativeHidInput.cpp](unixnu/package/Opi5plusHid/NativeHidInput.cpp)

```bash
bash tools/01c-clean-setup.sh
bash tools/02-build-malimetal-stack.sh
bash tools/07-build-emmc-desktop-kernel.sh
bash tools/07e-enable-low4g-emmc-dma.sh
bash tools/07g-fix-freeze-and-usb.sh
```

完整构建产物的校验和记录于 [SHA256SUMS](checksums/SHA256SUMS)。

## 部署与启动

板载 233 GiB eMMC 可保留原有 SteamOS（`p1 STEAMOS_BOOT`、`p2 STEAMOS_ROOT`、`p3 STEAMOS_HOME`），在尾部划出 32 GiB GPT 分区 `p4 userdata` 写入 `SHNGROOT` 根卷镜像：

```bash
python3 tools/08-setup-emmc-userdata.py
```

将 `board.dtb`、`Image-ramdisk`、`payload.fat` 和编译后的 `boot.scr`（由 [boot.cmd](boot/boot.cmd) 生成）写入 eMMC `p1`（`/boot/ipados/`）即可实现脱离电脑、无 TFTP 的持久化本地自启：

```bash
python3 tools/09b-push-ipados-boot-to-emmc.py
```

- 默认开机或重启自动从 eMMC 进入 iPadOS 17.7.11 HDMI 桌面；载荷加载失败时自动回退至 `boot.scr.steamos`。
- 单次切回 SteamOS 可在 U-Boot 串口中断后执行 `load mmc 1:1 0x00500000 boot.scr.steamos && source 0x00500000`；在 SteamOS 内可执行 `switch-to-steamos` / `switch-to-ipados` 切换默认启动项。
- 宿主机 TFTP RAM 调试启动使用 `python3 tools/05-boot-4m-ipados-desktop.py 360`（运行中的 XNU 可加 `--xnu-reset` 通过串口 `Ctrl-]` 热复位）。

## 实机状态

实机已通过 eMMC 持久化自启进入 iPadOS 17.7.11 HDMI 桌面并完成鼠标交互验证。串口日志确认 `Rk3588Emmc` ADMA2 DMA 读取速率 `32.5 MiB/s`（`0` 错误），4 GiB 持久化 `OwnerData` 正常挂载，Mali-G610（`594 MHz`）累计渲染 `1,095` 帧（`vkpipe failed=0`，平均帧完成 `12.7 ms`），`vop direct` 零拷贝翻转 `1,030` 帧（`0` 超时），`ohci0` 直连 USB 鼠标移动、点击与滚轮累计 `1,094+` 份报告零掉线。 [EDK2 Shell 日志](logs/01-power-on-to-edk2-shell.log) · [完整桌面渲染与鼠标交互日志](logs/12-ddr-to-ipados-desktop.log) · [无电脑独立 eMMC 自启日志](logs/13-standalone-emmc-ipados-boot.log)

## 源码来源

本仓库不含 Apple 专有 IPSW、内核缓存、信任缓存或固件二进制文件。 [edk2-rk3588](https://github.com/edk2-porting/edk2-rk3588) · [uefi-orangepi5](https://github.com/Ken-u/uefi-orangepi5) · [UniXNU](https://github.com/UniXNU/UniXNU) · [UniXNU-opi5plus](https://github.com/Hange777/UniXNU-opi5plus) · [UniXNU-evb10](https://github.com/Ken-u/UniXNU-evb10) · [Rk3588Emmc](https://github.com/Ken-u/Rk3588Emmc)
