#!/usr/bin/env bash
set -euo pipefail
mountpoint -q /mnt/tspi4m-armbian-main || mount -o loop /mnt/e/taishanpi-m4/local-build/official-armbian-20261207/armbian-native.ext4 /mnt/tspi4m-armbian-main
mountpoint -q /mnt/ipados-build || mount -o loop /mnt/e/TaiShanPI-4M/EDK2-iPadOS/ipados-build.ext4 /mnt/ipados-build

B=/mnt/ipados-build
BASE=/mnt/tspi4m-armbian-main/src/edk2-tspi-4m
OPI="$BASE/UniXNU-opi5plus"
UX="$BASE/UniXNU"
DEV="$B/UniXNU-TaishanPi4M-Desktop"

echo "=== [1/4] Assemble UniXNU-TaishanPi4M-Desktop device tree ==="
rm -rf "$DEV"
mkdir -p "$DEV"
# Copy opi5plus (excluding .git and evidence to stay super clean and fast)
rsync -a --exclude='.git' --exclude='evidence' --exclude='build' "$OPI/" "$DEV/"

# Copy Hange777/Mali into package/Mali and Mali-G610 CSF firmware into .cache/firmware/
rm -rf "$DEV/package/Mali"
rsync -a --exclude='.git' "$B/src/Mali/" "$DEV/package/Mali/"
mkdir -p "$DEV/.cache/firmware"
cp -f "$B/out/firmware/mali_csffw.bin" "$DEV/.cache/firmware/mali_csffw.bin"

# Create TaiShanPi 4M DTS (32 GiB high bank memory@400000000 + uart2 + sdmmc@fe2c0000 + vop + hdmi0/1)
cat > "$DEV/dts/taishanpi4m.dts" <<'EOF'
/dts-v1/;
/include/ "rk3588.dtsi"

/ {
	model = "LCKFB Taishan Pi 4M V1";
	compatible = "lckfb,tspi-4m-rk3588", "rockchip,rk3588";

	// 4 GiB contiguous window inside the 16 GiB high bank (0x400000000..0x7FFFFFFFF)
	// reported Available by the 32 GiB TaiShanPi 4M UEFI memory map.
	memory@400000000 {
		device_type = "memory";
		reg = <4 0x00000000 1 0x00000000>;
	};
};

&uart2 { status = "okay"; };
&emmc { status = "disabled"; };

&{/soc} {
	sd: mmc@fe2c0000 {
		compatible = "rockchip,rk3588-dw-mshc", "rockchip,rk3288-dw-mshc";
		unixnu,adt-name = "sdmmc";
		reg = <0 0xfe2c0000 0 0x4000>;
		status = "okay";
	};

	vop: vop@fdd90000 {
		compatible = "rockchip,rk3588-vop";
		reg = <0 0xfdd90000 0 0x4200>, <0 0xfdd95000 0 0x1000>;
		status = "disabled";
	};

	hdmi0: hdmi@fde80000 {
		compatible = "rockchip,rk3588-dw-hdmi";
		reg = <0 0xfde80000 0 0x10000>, <0 0xfde90000 0 0x10000>;
		status = "disabled";
	};
};
EOF

# Rename defconfigs for taishanpi4m
cp "$DEV/configs/opi5plus_defconfig" "$DEV/configs/taishanpi4m_defconfig"
cp "$DEV/configs/opi5plus_display_defconfig" "$DEV/configs/taishanpi4m_display_defconfig"

# Update pass-1 lookup path in build-opi5plus-display.py and build-display-abi.py
sed -i "s|'opi5plus' / 'kernel'|'taishanpi4m' / 'kernel'|g" \
  "$DEV/scripts/build-opi5plus-display.py" \
  "$DEV/scripts/build-display-abi.py"

# Write clean TaiShanPi 4M board.toml
cat > "$DEV/board.toml" <<'EOF'
schema_version = 2

[board]
name = "taishanpi4m"
soc = "RK3588"
soc_source = "rk3588"
os_profile = "ipados-17.7.11-21H461"
description = "LCKFB Taishan Pi 4M V1 (RK3588, 32 GiB, TF root, HDMI GOP + Mali-G610 Metal)"
kit = "opi5plus"

[userdata]
first_lba = 0
last_lba = 25165823
lba_bytes = 512
windows = [
  { name = "OS", component = "OS" },
  { name = "SystemOS", component = "Cryptex1,SystemOS" },
]

[kernel]
defconfig = "taishanpi4m_defconfig"
config_fragments = ["arch:configs/common.config", "soc:configs/rk3588.config", "os:configs/ipados.config"]
patch_series = ["arch:patches/xnu/series", "soc:patches/xnu/series", "os:patches/xnu/series", "device:patches/xnu/series"]
archives = [
  "build-link-stubs.py",
  "build-mockfs-fixture.py",
  "build-libpthread-kernel.py",
  "build-corecrypto-14.py",
  "build-corecrypto-14.py --namespace",
  "component:ArmDTPlatform",
  "apply-armcpu-patches.py",
  "component:ArmCpu",
  "component:AppleKeyStoreState",
  "component:SoftwareAES",
  "build-software-aes-bindings.py",
  "build-sd-driver.py NativeSd",
  "bind-sd-storage.py",
  "build-rk3588-vop-direct.py",
  "build-opi5plus-usb.py",
  "build-opi5plus-display.py",
  "build-mali-firmware.py",
  "build-opi5plus-drivers.py Mali",
]

[device_tree]
source = "device:dts/taishanpi4m.dts"
include_dirs = ["soc:dts"]

[components]
include = ["ArmDTPlatform", "ArmCpu", "SoftwareAES", "GopFramebuffer", "AppleKeyStoreState", "XnuPrelink", "DarwinBoot"]

[payload]
volume = "TSPI4MESP"
size_mib = 128
loader = "firmware"
title = "UniXNU Taishan Pi 4M (iPadOS 17.7.11)"
dram_size = "0x100000000"
panic_screen = false
kernel_args = [
  "-v",
  "serial=1",
  "debug=0x10014e",
  "sheng-smp=1",
  "armcpu-self-ipi=1",
  "armcpu-mmio-sgi=0",
  "cpumask=31",
  "sched-slowcpus=240",
  "offline-apfs-load=1",
  "offline-mobile-graphics-load=1",
  "sd-data-seed=1",
  "sd=4",
  "sd-root-trust=1",
  "sd-data-ram=1",
  "sd-data-persist=0",
  "sd-ps=300",
  "sd-exit=1",
  "sd-watchdog=15",
  "sheng-no-lc=1",
  "offline-legacy-register=1",
  "offline-legacy-phase=4",
  "offline-legacy-gop=1",
  "offline-legacy-unit-scale=2",
  "offline-legacy-pm=1",
  "offline-legacy-validate=1",
  "offline-legacy-transfer=1",
  "offline-legacy-cpu-present=1",
  "offline-legacy-default-surface=0",
  "offline-legacy-adopt-surface=1",
  "sheng-vsync=60",
  "rk3588-vop-direct=0",
  "opi5-gop-mirror=1",
  "sheng-aks=1",
  "offline-key-events=1",
  "opi5-hid=1",
  "opi5-hid-input=2",
  "opi5-usb=5",
  "mali=8",
  "mali-metal=1",
  "mali-sched-wait=2",
  "opi5plus-bt=SpringBoard",
  "opi5plus-bt2=backboardd",
  "opi5plus-bt-secs=60",
  "panic_on_crash_disabled=1",
]

[payload.adt]
chip_id = "0x1"
unique_chip_id = "required"
owned_memory_size = "0xF8000000"
packed_data_ramdisk = false
root_match_volume_uuid = "04769D26-2CA0-4825-B443-E2E5F88300F2"

[adt]
[adt.defaults]
[adt.defaults.u32]
sleep-disabled = 1
vmm-present = 1

[adt.product]
[adt.product.string]
model = "lckfb,tspi-4m-rk3588"
[adt.product.u32]
thin-bezel = 1

[adt.buttons]
[adt.buttons.string]
compatible = "buttons"
device_type = "buttons"
[adt.buttons.strings]
button-names = ["hold", "voldown", "volup"]
[adt.buttons.u32]
home-button-type = 2
EOF

echo "=== [2/4] Prepare bind mounts into xnu-host ==="
owner_uid=$(stat -c '%u' "$UX")
owner_gid=$(stat -c '%g' "$UX")
chown -R "$owner_uid:$owner_gid" "$DEV"

mkdir -p "$B/unixnu-out" "$BASE/xnu-host/opt/unixnu-4m-desktop" "$BASE/xnu-host/opt/unixnu-out"
chown "$owner_uid:$owner_gid" "$B/unixnu-out"
ln -sfn /opt/unixnu-workspace/out/feeds "$B/unixnu-out/feeds"
ln -sfn /opt/unixnu-workspace/out/ipsw "$B/unixnu-out/ipsw"

mountpoint -q "$BASE/xnu-host/opt/unixnu-4m-desktop" || mount --bind "$DEV" "$BASE/xnu-host/opt/unixnu-4m-desktop"
mountpoint -q "$BASE/xnu-host/opt/unixnu-out" || mount --bind "$B/unixnu-out" "$BASE/xnu-host/opt/unixnu-out"
# Ensure /proc and /dev/null inside xnu-host
mountpoint -q "$BASE/xnu-host/proc" || mount -t proc proc "$BASE/xnu-host/proc"
mountpoint -q "$BASE/xnu-host/opt/unixnu-workspace" || mount --bind "$UX" "$BASE/xnu-host/opt/unixnu-workspace"

echo "=== [3/4] Pass 1: Build display-less kernel (taishanpi4m_defconfig) ==="
chroot --userspec="$owner_uid:$owner_gid" "$BASE/xnu-host" /usr/bin/env \
  HOME=/opt/unixnu-home \
  UNIXNU_TOOLCHAIN=/opt/unixnu-linux \
  UNIXNU_OUT=/opt/unixnu-out \
  UNIXNU_UNIQUE_CHIP_ID=0x4d35882026121101 \
  CCC_OVERRIDE_OPTIONS='# +-Wno-missing-designated-field-initializers +-Wno-unused-but-set-global' \
  /bin/bash -c '
    set -euo pipefail
    cd /opt/unixnu-workspace
    ./unixnu defconfig taishanpi4m_defconfig -D /opt/unixnu-4m-desktop
    ./unixnu kernel -D /opt/unixnu-4m-desktop --kernelcache /opt/unixnu-out/ipsw/21H461/kernelcache.decompressed -j 10
  '

echo "=== [4/4] Pass 2: Build display + Mali + HID + USB kernel (taishanpi4m_display_defconfig) ==="
chroot --userspec="$owner_uid:$owner_gid" "$BASE/xnu-host" /usr/bin/env \
  HOME=/opt/unixnu-home \
  UNIXNU_TOOLCHAIN=/opt/unixnu-linux \
  UNIXNU_OUT=/opt/unixnu-out \
  UNIXNU_UNIQUE_CHIP_ID=0x4d35882026121101 \
  CCC_OVERRIDE_OPTIONS='# +-Wno-missing-designated-field-initializers +-Wno-unused-but-set-global' \
  /bin/bash -c '
    set -euo pipefail
    cd /opt/unixnu-workspace
    ./unixnu defconfig taishanpi4m_display_defconfig -D /opt/unixnu-4m-desktop
    ./unixnu kernel -D /opt/unixnu-4m-desktop --kernelcache /opt/unixnu-out/ipsw/21H461/kernelcache.decompressed -j 10
  '

ls -lh "$B/unixnu-out/taishanpi4m/ipados-17.7.11-21H461/taishanpi4m_display/kernel/kernel.macho"
echo "KERNEL_4M_DISPLAY_DONE"
