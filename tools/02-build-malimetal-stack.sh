#!/usr/bin/env bash
set -euo pipefail
mountpoint -q /mnt/tspi4m-armbian-main || mount -o loop /mnt/e/taishanpi-m4/local-build/official-armbian-20261207/armbian-native.ext4 /mnt/tspi4m-armbian-main
mountpoint -q /mnt/ipados-build || mount -o loop /mnt/e/TaiShanPI-4M/EDK2-iPadOS/ipados-build.ext4 /mnt/ipados-build

B=/mnt/ipados-build
BASE=/mnt/tspi4m-armbian-main/src/edk2-tspi-4m
OPI="$BASE/UniXNU-opi5plus"
MM="$B/src/MaliMetal"

export J=20
export RUSTUP_HOME="$B/rustup"
export CARGO_HOME="$B/cargo"
export PATH="$CARGO_HOME/bin:$PATH"
export PROFILE_EXTRA=$'lto = "thin"'

echo "=== [1/9] build-llvm.sh (LLVM 20.1.8 host X86) ==="
[ -x "$B/mesa-build/prefix/bin/llvm-config" ] || bash "$MM/mesa-build/build-llvm.sh"

echo "=== [2/9] build-spirv-glslang.sh ==="
[ -x "$B/mesa-build/prefix/bin/glslangValidator" ] || bash "$MM/mesa-build/build-spirv-glslang.sh"

echo "=== [3/9] build-clc.sh ==="
[ -x "$B/mesa-build/prefix/bin/llvm-spirv" ] || bash "$MM/mesa-build/build-clc.sh"

echo "=== [4/9] build-libdrm.sh ==="
[ -f "$B/mesa-build/prefix/lib/x86_64-linux-gnu/pkgconfig/libdrm.pc" ] || [ -f "$B/mesa-build/prefix/lib/pkgconfig/libdrm.pc" ] || bash "$MM/mesa-build/build-libdrm.sh"

echo "=== [5/9] prepare-mesa-src.sh ==="
[ -f "$B/mesa-build/src/mesa/meson.build" ] || bash "$MM/mesa-build/prepare-mesa-src.sh"

echo "=== [6/9] build-mesa-host.sh ==="
[ -x "$B/mesa-build/prefix/mesa-host/bin/mesa_clc" ] || bash "$MM/mesa-build/build-mesa-host.sh"

echo "=== [7/9] build-mesa-ios.sh (libvulkan_panfrost.dylib) ==="
[ -f "$B/mesa-build/build/mesa-ios/src/panfrost/vulkan/libvulkan_panfrost.dylib" ] || bash "$MM/mesa-build/build-mesa-ios.sh"

echo "=== [8/9] build-bridge.sh (libnative_metal_bridge.a) ==="
[ -f "$B/bridge-out/target/aarch64-apple-ios/release/libnative_metal_bridge.a" ] || bash "$MM/metal-plugin/build-bridge.sh"

echo "=== [9/9] build-plugin.sh + make-exec-stub-addon.py ==="
bash "$MM/metal-plugin/build-plugin.sh"

cp -f "$MM/metal-plugin/out/NativeMaliMetal.addon" "$B/out/NativeMaliMetal.addon"
python3 "$OPI/scripts/make-exec-stub-addon.py" \
  "$B/out/NativeMaliMetal.addon" \
  "$B/out/mobileactivationd" \
  "$B/out/native-plus-stub.addon"

echo "=== Collecting cdhashes ==="
PY="$B/mesa-build/venv/bin/python"
CD_PLUGIN=$("$PY" "$MM/usertest/cdhash.py" "$MM/metal-plugin/out/NativeMaliMetal.bundle/NativeMaliMetal" | awk '{print $NF}')
CD_PANVK=$("$PY" "$MM/usertest/cdhash.py" "$MM/metal-plugin/out/NativeMaliMetal.bundle/libvulkan_panfrost.dylib" | awk '{print $NF}')
CD_ACT=$("$PY" "$MM/usertest/cdhash.py" "$B/out/mobileactivationd" | awk '{print $NF}')
echo "CD_PLUGIN=$CD_PLUGIN"
echo "CD_PANVK=$CD_PANVK"
echo "CD_ACT=$CD_ACT"
printf "%s\n%s\n%s\n" "$CD_PLUGIN" "$CD_PANVK" "$CD_ACT" > "$B/out/owner-cdhashes.txt"

ls -lh "$B/out/native-plus-stub.addon" "$B/out/data-seed-front2g.img" "$B/out/mobileactivationd"
echo "MALIMETAL_STACK_ALL_DONE"
