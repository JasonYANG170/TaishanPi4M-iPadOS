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
p = Path("/mnt/ipados-build/UniXNU-TaishanPi4M-Desktop/package/Rk3588Emmc/NativeEmmc.cpp")
txt = p.read_text()

if "ml_io_map_wcomb" not in txt:
    # Declare ml_io_map_wcomb right before dmaWindow()
    target = "const emmc::DmaWindow *dmaWindow() {"
    decl = 'extern "C" vm_offset_t ml_io_map_wcomb(vm_offset_t phys_addr, vm_size_t size);\n\nconst emmc::DmaWindow *dmaWindow() {'
    assert target in txt
    txt = txt.replace(target, decl, 1)

    old_fail = """  if (!memory) {
    IOLog("NativeEmmc: dma: no contiguous memory below 4 GiB for the bounce window\\n");
    return nullptr;
  }"""
    new_fb = """  if (!memory) {
    // TaiShanPi 4M puts XNU managed RAM above 4 GiB; carve a 64 KiB-aligned write-combining NC bounce window
    // in free System RAM (< 4GB), matching NativeUsb's proven 0x62000000/0x62010000 pool layout.
    constexpr uint64_t kLowBouncePhys = 0x62100000ull;
    uint8_t *virt = reinterpret_cast<uint8_t *>(ml_io_map_wcomb(static_cast<vm_offset_t>(kLowBouncePhys), bytes));
    if (!virt) {
      IOLog("NativeEmmc: dma: ml_io_map_wcomb(0x%llx, %zu) failed\\n", static_cast<unsigned long long>(kLowBouncePhys), bytes);
      return nullptr;
    }
    bzero(virt, bytes);
    dmaFlush(virt, bytes);
    gDmaWindow.data = virt;
    gDmaWindow.dataBus = static_cast<uint32_t>(kLowBouncePhys);
    gDmaWindow.table = virt + emmc::kMaxRunBytes;
    gDmaWindow.tableBus = static_cast<uint32_t>(kLowBouncePhys + emmc::kMaxRunBytes);
    gDmaWindow.flush = dmaFlush;
    IOLog("NativeEmmc: dma: low-4G bounce window at bus %#llx, kernel %p, %zu bytes (write-combining NC)\\n",
          static_cast<unsigned long long>(kLowBouncePhys), static_cast<void *>(virt), bytes);
    return &gDmaWindow;
  }"""
    assert old_fail in txt, "old_fail not found"
    txt = txt.replace(old_fail, new_fb, 1)
    p.write_text(txt)
    print("Patched NativeEmmc.cpp with low-4G write-combining ADMA2 bounce window at 0x62100000")
else:
    print("NativeEmmc.cpp already patched")
PYEOF

chown -R "$owner_uid:$owner_gid" "$DEV"

mountpoint -q "$BASE/xnu-host/opt/unixnu-armcpu-pinned" || mount --bind "$B/src/ArmCpu-rk3588-clean" "$BASE/xnu-host/opt/unixnu-armcpu-pinned"
mountpoint -q "$BASE/xnu-host/opt/unixnu-4m-desktop" || mount --bind "$DEV" "$BASE/xnu-host/opt/unixnu-4m-desktop"
mountpoint -q "$BASE/xnu-host/opt/unixnu-out" || mount --bind "$B/unixnu-out" "$BASE/xnu-host/opt/unixnu-out"
mountpoint -q "$BASE/xnu-host/proc" || mount -t proc proc "$BASE/xnu-host/proc"
mountpoint -q "$BASE/xnu-host/opt/unixnu-workspace" || mount --bind "$UX" "$BASE/xnu-host/opt/unixnu-workspace"

chroot --userspec="$owner_uid:$owner_gid" "$BASE/xnu-host" /usr/bin/env \
  HOME=/opt/unixnu-home \
  UNIXNU_TOOLCHAIN=/opt/unixnu-linux \
  UNIXNU_OUT=/opt/unixnu-out \
  UNIXNU_UNIQUE_CHIP_ID=0x4d35882026121101 \
  CCC_OVERRIDE_OPTIONS='# +-Wno-missing-designated-field-initializers +-Wno-unused-but-set-global' \
  /bin/bash -c '
    set -euo pipefail
    cd /opt/unixnu-workspace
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

sha256sum "$OUT_HOST/firmware/xnu-taishanpi4m-emmc-desktop.macho" "$OUT_HOST/serve/recovery/payload.fat"
echo "EMMC_LOW4G_DMA_DONE"
