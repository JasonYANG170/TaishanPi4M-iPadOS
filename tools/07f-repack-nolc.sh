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
p = Path("/mnt/ipados-build/UniXNU-TaishanPi4M-Desktop/board.toml")
txt = p.read_text()
assert '"sheng-no-lc=1",' in txt
txt = txt.replace('"sheng-no-lc=1",', '"no-lc=1",', 1)
p.write_text(txt)
print("Replaced sheng-no-lc=1 -> no-lc=1 in board.toml")
PYEOF

chown "$owner_uid:$owner_gid" "$DEV/board.toml"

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
  /bin/bash -c '
    set -euo pipefail
    cd /opt/unixnu-workspace
    KOUT=/opt/unixnu-out/taishanpi4m/ipados-17.7.11-21H461/taishanpi4m_display
    ./unixnu payload -D /opt/unixnu-4m-desktop \
      --local-module driver:ArmCpu=/opt/unixnu-armcpu-pinned \
      --kernel "$KOUT/kernel/kernel.macho" \
      --owner-trust-cache /opt/unixnu-out/payload-inputs/gpu-trust.bundle \
      --gpu-addon /opt/unixnu-out/payload-inputs/native-plus-stub.addon \
      --data-ramdisk /opt/unixnu-out/payload-inputs/data-seed-front4g.img
  '

KOUT_HOST="$B/unixnu-out/taishanpi4m/ipados-17.7.11-21H461/taishanpi4m_display"
cp -f "$KOUT_HOST/payload/payload.img" "$OUT_HOST/firmware/xnu-taishanpi4m-emmc-desktop.fat"
cp -f "$KOUT_HOST/payload/payload.json" "$OUT_HOST/firmware/xnu-taishanpi4m-emmc-desktop-payload.json"
cp -f "$KOUT_HOST/payload/payload.img" "$OUT_HOST/serve/recovery/payload.fat"
sha256sum "$OUT_HOST/serve/recovery/payload.fat"
echo "REPACK_NOLC_DONE"
