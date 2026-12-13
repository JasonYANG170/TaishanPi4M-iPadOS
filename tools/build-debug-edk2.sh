#!/usr/bin/env bash
set -euo pipefail
mountpoint -q /mnt/tspi4m-armbian-main || mount -o loop /mnt/e/taishanpi-m4/local-build/official-armbian-20261207/armbian-native.ext4 /mnt/tspi4m-armbian-main

echo "=== 1. Resolve hdmi0 & hdmi1 pinctrl phandles in rk3588-lckfb-tspi-4m.dtb ==="
if command -v dtc >/dev/null 2>&1; then
  dtc -q -I dtb -O dts /mnt/e/TaiShanPI-4M/EDK2-iPadOS/source/rk3588-lckfb-tspi-4m.dtb 2>/dev/null | python3 - <<'PY' || true
import re, sys
s = sys.stdin.read()
for ph in ('0x12c', '0x12d', '0x12e', '0x12f', '0x1d2', '0x1d3', '0x1d4', '0x1d5'):
    m = re.search(r'([A-Za-z0-9_@/-]+)\s*\{[^{}]*phandle\s*=\s*<' + ph + r'>;[^{}]*\}', s)
    if m:
        print(f"=== {ph}: {m.group(1)} ===")
        print(m.group(0).strip())
PY
fi

echo "=== 2. Build Debug EDK2 RAM launcher (verbose DXE/HDMI/exception diagnostics) ==="
root=/mnt/tspi4m-armbian-main/src/edk2-tspi-4m
out=/mnt/e/TaiShanPI-4M/EDK2-iPadOS
cd "$root/edk2-rk3588"
export CROSS_COMPILE="$PWD/toolchain-gcc13/aarch64-linux-gnu-"
./build.sh --device taishanpi-4m-xnu-ramdisk --release Debug --open-tfa false --edk2-flags '-D RK_NOR_FLASH_ENABLE=FALSE'

fv="$PWD/workspace/Build/TaishanPi4MUniXNURamDisk/DEBUG_GCC/FV/BL33_AP_UEFI.Fv"
ls -lh "$fv"
stub="$root/uefi-orangepi5/tools/stub"
entry=$(python3 "$stub/fv-entry.py" "$fv" --verbose)
work=$(mktemp -d "$root/unixnu-ramdisk-debug-XXXXXX")
trap 'rm -rf "$work"' EXIT
cp "$fv" "$work/fv.bin"
cd "$work"
aarch64-linux-gnu-gcc-13 -ffreestanding -nostdlib -fno-pic -c -DLAUNCHER_WDT=0 -DFV_ENTRY_OFFSET="$entry" "$stub/launcher.S" -o launcher.o
aarch64-linux-gnu-ld --build-id=none -N -T "$stub/launcher.ld" -o launcher.elf launcher.o
aarch64-linux-gnu-objcopy -O binary launcher.elf "$out/firmware/taishanpi-4m-unixnu-ramdisk-debug.img"
cp -f "$out/firmware/taishanpi-4m-unixnu-ramdisk-debug.img" "$out/serve/recovery/Image-ramdisk"
ls -lh "$out/serve/recovery/Image-ramdisk"
echo "DEBUG_EDK2_DONE"
