#!/usr/bin/env bash
set -euo pipefail
mountpoint -q /mnt/tspi4m-armbian-main || mount -o loop /mnt/e/taishanpi-m4/local-build/official-armbian-20261207/armbian-native.ext4 /mnt/tspi4m-armbian-main
mountpoint -q /mnt/ipados-build || mount -o loop /mnt/e/TaiShanPI-4M/EDK2-iPadOS/ipados-build.ext4 /mnt/ipados-build

B=/mnt/ipados-build
BASE=/mnt/tspi4m-armbian-main/src/edk2-tspi-4m
UX="$BASE/UniXNU"
DEV="$B/UniXNU-TaishanPi4M-Desktop"
OUT_HOST=/mnt/e/TaiShanPI-4M/EDK2-iPadOS

owner_uid=$(stat -c '%u' "$UX")
owner_gid=$(stat -c '%g' "$UX")

python3 - <<'PYEOF'
from pathlib import Path

dev = Path("/mnt/ipados-build/UniXNU-TaishanPi4M-Desktop")

# 1. Force-insert libRk3588Emmc.a into CONFIG_XNU_EXTRA_LD_ARCHIVES in both defconfigs
for name in ("taishanpi4m_defconfig", "taishanpi4m_display_defconfig"):
    p = dev / "configs" / name
    lines = p.read_text().splitlines(keepends=True)
    out = []
    changed = False
    for ln in lines:
        if ln.startswith("CONFIG_XNU_EXTRA_LD_ARCHIVES=") and "libRk3588Emmc.a" not in ln:
            ln = ln.replace(
                "-Wl,-force_load,{tree}/build/native-sd/libNativeSd.a",
                "-Wl,-force_load,{tree}/build/rk3588-emmc/libRk3588Emmc.a -Wl,-force_load,{tree}/build/native-sd/libNativeSd.a"
            )
            changed = True
        out.append(ln)
    p.write_text("".join(out))
    print(f"{name}: changed={changed}")

# 2. Check if NativeSd.cpp defines native_emmc_root_trusted strongly -> make it weak so NativeEmmc wins
sd_cpp = dev / "package/NativeSd/NativeSd.cpp"
st = sd_cpp.read_text()
if 'extern "C" int native_emmc_root_trusted' in st:
    st = st.replace('extern "C" int native_emmc_root_trusted', 'extern "C" __attribute__((weak)) int native_emmc_root_trusted')
    sd_cpp.write_text(st)
    print("Made NativeSd.cpp native_emmc_root_trusted weak")
else:
    print("NativeSd.cpp does not define native_emmc_root_trusted strongly")
PYEOF

grep -n "^CONFIG_XNU_EXTRA_LD_ARCHIVES=" "$DEV/configs/taishanpi4m_defconfig" "$DEV/configs/taishanpi4m_display_defconfig"
chown -R "$owner_uid:$owner_gid" "$DEV"

mountpoint -q "$BASE/xnu-host/opt/unixnu-armcpu-pinned" || mount --bind "$B/src/ArmCpu-rk3588-clean" "$BASE/xnu-host/opt/unixnu-armcpu-pinned"
mountpoint -q "$BASE/xnu-host/opt/unixnu-4m-desktop" || mount --bind "$DEV" "$BASE/xnu-host/opt/unixnu-4m-desktop"
mountpoint -q "$BASE/xnu-host/opt/unixnu-out" || mount --bind "$B/unixnu-out" "$BASE/xnu-host/opt/unixnu-out"
mountpoint -q "$BASE/xnu-host/proc" || mount -t proc proc "$BASE/xnu-host/proc"
mountpoint -q "$BASE/xnu-host/opt/unixnu-workspace" || mount --bind "$UX" "$BASE/xnu-host/opt/unixnu-workspace"

echo "=== Relink Pass 2 (taishanpi4m_display_defconfig) with libRk3588Emmc.a force-loaded ==="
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
    ./unixnu kernel -D /opt/unixnu-4m-desktop \
      --local-module driver:ArmCpu=/opt/unixnu-armcpu-pinned \
      --kernelcache /opt/unixnu-out/ipsw/21H461/kernelcache.decompressed -j 10
    KOUT=/opt/unixnu-out/taishanpi4m/ipados-17.7.11-21H461/taishanpi4m_display
    ./unixnu payload -D /opt/unixnu-4m-desktop \
      --local-module driver:ArmCpu=/opt/unixnu-armcpu-pinned \
      --kernel "$KOUT/kernel/kernel.macho" \
      --owner-trust-cache /opt/unixnu-out/payload-inputs/gpu-trust.bundle \
      --gpu-addon /opt/unixnu-out/payload-inputs/native-plus-stub.addon \
      --data-ramdisk /opt/unixnu-out/payload-inputs/data-seed-front4g.img
  '

KOUT_HOST="$B/unixnu-out/taishanpi4m/ipados-17.7.11-21H461/taishanpi4m_display"
cp -f "$KOUT_HOST/kernel/kernel.macho" "$OUT_HOST/firmware/xnu-taishanpi4m-emmc-desktop.macho"
cp -f "$KOUT_HOST/payload/payload.img" "$OUT_HOST/firmware/xnu-taishanpi4m-emmc-desktop.fat"
cp -f "$KOUT_HOST/payload/payload.json" "$OUT_HOST/firmware/xnu-taishanpi4m-emmc-desktop-payload.json"
cp -f "$KOUT_HOST/payload/payload.img" "$OUT_HOST/serve/recovery/payload.fat"

echo "=== VERIFY NativeEmmc IS NOW LINKED ==="
/mnt/ipados-build/toolchain/bin/llvm-nm "$OUT_HOST/firmware/xnu-taishanpi4m-emmc-desktop.macho" | grep -E "NativeEmmc|native_emmc_root_trusted|native_emmc_volume_device|native_emmc_data_device|mali_start" | head -n 25
sha256sum "$OUT_HOST/firmware/xnu-taishanpi4m-emmc-desktop.macho" "$OUT_HOST/serve/recovery/payload.fat"
echo "EMMC_RELINK_VERIFIED_DONE"
