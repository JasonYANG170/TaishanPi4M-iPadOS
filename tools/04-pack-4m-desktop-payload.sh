#!/usr/bin/env bash
set -euo pipefail
mountpoint -q /mnt/tspi4m-armbian-main || mount -o loop /mnt/e/taishanpi-m4/local-build/official-armbian-20261207/armbian-native.ext4 /mnt/tspi4m-armbian-main
mountpoint -q /mnt/ipados-build || mount -o loop /mnt/e/TaiShanPI-4M/EDK2-iPadOS/ipados-build.ext4 /mnt/ipados-build

B=/mnt/ipados-build
BASE=/mnt/tspi4m-armbian-main/src/edk2-tspi-4m
UX="$BASE/UniXNU"
OPI="$BASE/UniXNU-opi5plus"
DEV="$B/UniXNU-TaishanPi4M-Desktop"
OUT_HOST=/mnt/e/TaiShanPI-4M/EDK2-iPadOS

owner_uid=$(stat -c '%u' "$UX")
owner_gid=$(stat -c '%g' "$UX")

echo "=== [1/3] Build gpu-trust.bundle (Apple Static+SystemOS + MaliMetal + PanVK + ActivationStub) ==="
PY="$B/mesa-build/venv/bin/python"
MM="$B/src/MaliMetal"
CD_PLUGIN=$("$PY" "$MM/usertest/cdhash.py" "$MM/metal-plugin/out/NativeMaliMetal.bundle/NativeMaliMetal" | awk '{for(i=1;i<=NF;i++) if($i=="cdhash") print $(i+1)}')
CD_PANVK=$("$PY" "$MM/usertest/cdhash.py" "$MM/metal-plugin/out/NativeMaliMetal.bundle/libvulkan_panfrost.dylib" | awk '{for(i=1;i<=NF;i++) if($i=="cdhash") print $(i+1)}')
CD_ACT=$("$PY" "$MM/usertest/cdhash.py" "$B/out/mobileactivationd" | awk '{for(i=1;i<=NF;i++) if($i=="cdhash") print $(i+1)}')
printf "%s\n%s\n%s\n" "$CD_PLUGIN" "$CD_PANVK" "$CD_ACT" > "$B/out/owner-cdhashes.txt"
echo "cdhashes: plugin=$CD_PLUGIN panvk=$CD_PANVK act=$CD_ACT"

python3 "$OPI/scripts/build-gpu-trust-bundle.py" \
  "$BASE/4m-owner-policy/apple-trust.bundle" \
  --cdhash "$CD_PLUGIN" \
  --cdhash "$CD_PANVK" \
  --cdhash "$CD_ACT" \
  --out "$B/out/gpu-trust.bundle"

TRUST_SHA=$(sha256sum "$B/out/gpu-trust.bundle" | awk '{print $1}')
echo "gpu-trust.bundle sha256: $TRUST_SHA"

# Inject trust_cache_sha256 into $DEV/board.toml
python3 - "$DEV/board.toml" "$TRUST_SHA" <<'PY'
import re, sys
p, sha = sys.argv[1], sys.argv[2]
txt = open(p).read()
txt = re.sub(r'trust_cache_sha256\s*=\s*\[.*?\]\n?', '', txt, flags=re.S)
needle = 'panic_screen = false\n'
assert needle in txt
txt = txt.replace(needle, needle + f'trust_cache_sha256 = [\n  "{sha}",\n]\n', 1)
open(p, 'w').write(txt)
print("Updated board.toml with trust_cache_sha256.")
PY

mkdir -p "$B/unixnu-out/payload-inputs"
cp -f "$B/out/gpu-trust.bundle" "$B/unixnu-out/payload-inputs/gpu-trust.bundle"
cp -f "$B/out/native-plus-stub.addon" "$B/unixnu-out/payload-inputs/native-plus-stub.addon"
cp -f "$B/out/data-seed-front2g.img" "$B/unixnu-out/payload-inputs/data-seed-front2g.img"
chown -R "$owner_uid:$owner_gid" "$DEV" "$B/unixnu-out/payload-inputs"

echo "=== [2/3] Pack 128 MiB UniXNU RAM payload (xnu-taishanpi4m-desktop.fat) ==="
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
      --data-ramdisk /opt/unixnu-out/payload-inputs/data-seed-front2g.img
  '

echo "=== [3/3] Copy artifacts to E:\\TaiShanPI-4M\\EDK2-iPadOS\\firmware and serve/recovery ==="
KOUT_HOST="$B/unixnu-out/taishanpi4m/ipados-17.7.11-21H461/taishanpi4m_display"
PAY_HOST="$B/unixnu-out/taishanpi4m/ipados-17.7.11-21H461/taishanpi4m/payload"
# Check where payload.img landed
if [ -f "$KOUT_HOST/payload/payload.img" ]; then
    PAY_DIR="$KOUT_HOST/payload"
elif [ -f "$PAY_HOST/payload.img" ]; then
    PAY_DIR="$PAY_HOST"
else
    PAY_DIR=$(dirname "$(find "$B/unixnu-out/taishanpi4m" -name payload.img | head -n 1)")
fi
echo "Payload dir: $PAY_DIR"

cp -f "$KOUT_HOST/kernel/kernel.macho" "$OUT_HOST/firmware/xnu-taishanpi4m-desktop.macho"
cp -f "$KOUT_HOST/kernel/kernel.json" "$OUT_HOST/firmware/xnu-taishanpi4m-desktop-kernel.json"
cp -f "$PAY_DIR/payload.img" "$OUT_HOST/firmware/xnu-taishanpi4m-desktop.fat"
cp -f "$PAY_DIR/payload.json" "$OUT_HOST/firmware/xnu-taishanpi4m-desktop-payload.json"

mkdir -p "$OUT_HOST/serve/recovery"
cp -f "$OUT_HOST/source/rk3588-lckfb-tspi-4m.dtb" "$OUT_HOST/serve/recovery/board.dtb"
cp -f "$OUT_HOST/firmware/taishanpi-4m-unixnu-ramdisk.img" "$OUT_HOST/serve/recovery/Image-ramdisk"
cp -f "$PAY_DIR/payload.img" "$OUT_HOST/serve/recovery/payload.fat"

ls -lh "$OUT_HOST/serve/recovery/"
echo "PAYLOAD_4M_DESKTOP_DONE"
