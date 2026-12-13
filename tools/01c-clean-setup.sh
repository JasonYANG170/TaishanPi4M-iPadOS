#!/usr/bin/env bash
set -euo pipefail
mountpoint -q /mnt/tspi4m-armbian-main || mount -o loop /mnt/e/taishanpi-m4/local-build/official-armbian-20261207/armbian-native.ext4 /mnt/tspi4m-armbian-main

IMG=/mnt/e/TaiShanPI-4M/EDK2-iPadOS/ipados-build.ext4
MNT=/mnt/ipados-build
mkdir -p "$MNT"
mountpoint -q "$MNT" || mount -o loop "$IMG" "$MNT"

B="$MNT"
BASE=/mnt/tspi4m-armbian-main/src/edk2-tspi-4m
OPI="$BASE/UniXNU-opi5plus"
UX="$BASE/UniXNU"
mkdir -p "$B/dl/debs" "$B/out/firmware" "$B/src" "$B/sdk" "$B/sysroot" "$B/toolchain/bin" "$B/mesa-build" "$B/bridge-out" "$B/rustup" "$B/cargo"

git config --global core.fsync none

echo "=== [1/8] clang-21 + lld-21 + llvm-21 ==="
if [ ! -x "$B/sysroot/usr/lib/llvm-21/bin/clang" ]; then
    cd "$B/dl/debs"
    apt-get download clang-21 lld-21 llvm-21 libllvm21 libclang-cpp21 libclang-common-21-dev libclang-rt-21-dev liblld-21 libz3-4 >/dev/null
    for deb in *.deb; do dpkg-deb -x "$deb" "$B/sysroot"; done
fi
for tool in lld ld.lld ld64.lld llvm-ar llvm-ranlib llvm-strip llvm-as llvm-objcopy llvm-nm llvm-readobj; do
    cat > "$B/toolchain/bin/$tool" <<EOF
#!/bin/sh
export LD_LIBRARY_PATH="$B/sysroot/usr/lib/x86_64-linux-gnu:$B/sysroot/usr/lib/llvm-21/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
exec "$B/sysroot/usr/lib/llvm-21/bin/$tool" "\$@"
EOF
    chmod 0755 "$B/toolchain/bin/$tool"
done
for tool in clang clang++ clang-20; do
    target="$tool"
    [ "$tool" = "clang-20" ] && target="clang"
    cat > "$B/toolchain/bin/$tool" <<EOF
#!/bin/sh
export LD_LIBRARY_PATH="$B/sysroot/usr/lib/x86_64-linux-gnu:$B/sysroot/usr/lib/llvm-21/lib\${LD_LIBRARY_PATH:+:\$LD_LIBRARY_PATH}"
exec "$B/sysroot/usr/lib/llvm-21/bin/$target" -resource-dir "$B/sysroot/usr/lib/llvm-21/lib/clang/21" "\$@"
EOF
    chmod 0755 "$B/toolchain/bin/$tool"
done
"$B/toolchain/bin/clang-20" --version | head -n 1

echo "=== [2/8] iPhoneOS16.5.sdk ==="
if [ ! -d "$B/sdk/iPhoneOS16.5.sdk/System" ]; then
    curl -fsSL -C - --retry 5 -o "$B/dl/iPhoneOS16.5.sdk.tar.xz" \
      https://github.com/theos/sdks/releases/download/master-146e41f/iPhoneOS16.5.sdk.tar.xz
    tar -xJf "$B/dl/iPhoneOS16.5.sdk.tar.xz" -C "$B/sdk"
fi

echo "=== [3/8] Mali-G610 CSF firmware + ActivationStub + mkapfs Data seed ==="
if [ ! -f "$B/out/firmware/mali_csffw.bin" ]; then
    curl -fsSL -o "$B/out/firmware/mali_csffw.bin" \
      https://raw.githubusercontent.com/JeffyCN/mirrors/libmali/firmware/g610/mali_csffw.bin
fi
if [ ! -f "$B/out/mobileactivationd" ]; then
    LLVM_BIN="$B/toolchain/bin" IOS_SDK="$B/sdk/iPhoneOS16.5.sdk" \
      python3 "$OPI/scripts/build-activation-stub.py"
    cp -f "$OPI/build/activation-stub/mobileactivationd" "$B/out/mobileactivationd"
fi
if [ ! -f "$B/out/data-seed-front2g.img" ]; then
    [ -d "$B/src/apfsprogs" ] || git clone --depth 1 https://github.com/linux-apfs/apfsprogs.git "$B/src/apfsprogs"
    make -C "$B/src/apfsprogs/mkapfs" -j"$(nproc)" >/dev/null
    rm -f "$B/out/data-seed-2g-full.img"
    truncate -s 2G "$B/out/data-seed-2g-full.img"
    "$B/src/apfsprogs/mkapfs/mkapfs" -L OwnerData "$B/out/data-seed-2g-full.img"
    python3 - "$B/out/data-seed-2g-full.img" "$B/out/data-seed-front2g.img" <<'PY'
import sys
src, dst = sys.argv[1], sys.argv[2]
blk = 4096
last_nz = 0
with open(src, 'rb') as f:
    off = 0
    while True:
        chunk = f.read(1024 * 1024)
        if not chunk: break
        if any(chunk):
            for i in range(len(chunk) - blk, -1, -blk):
                if any(chunk[i:i+blk]):
                    last_nz = off + i + blk
                    break
        off += len(chunk)
print(f"data-seed-front2g.img: {last_nz} bytes")
with open(src, 'rb') as fi, open(dst, 'wb') as fo:
    rem = last_nz
    while rem > 0:
        d = fi.read(min(rem, 1024*1024))
        fo.write(d)
        rem -= len(d)
PY
    rm -f "$B/out/data-seed-2g-full.img"
fi

echo "=== [4/8] Clone Mali, MaliMetal, metal2vulkan (720ef1ce) ==="
cd "$B/src"
[ -d Mali ] || git clone --depth 1 https://github.com/Hange777/Mali.git Mali
[ -d MaliMetal ] || git clone --depth 1 https://github.com/Ken-u/MaliMetal.git MaliMetal
if [ ! -d metal2vulkan ]; then
    git clone https://github.com/UniXNU/metal2vulkan.git metal2vulkan
fi
git config --global --add safe.directory "$B/src/metal2vulkan"
git -C "$B/src/metal2vulkan" checkout -q -f 720ef1ce

echo "=== [5/8] Download & extract Mesa 875160ed tarball ==="
if [ ! -f "$B/src/mesa-orig/meson.build" ]; then
    curl -fsSL -C - --retry 5 -o "$B/dl/mesa-875160ed.tar.gz" \
      https://github.com/LineageOS/android_external_mesa3d/archive/875160ed32cc5bc32777fa04870a0a57ed38c987.tar.gz
    mkdir -p "$B/src/mesa-orig"
    tar -xzf "$B/dl/mesa-875160ed.tar.gz" -C "$B/src/mesa-orig" --strip-components=1
fi
ls -lh "$B/src/mesa-orig/meson.build"

echo "=== [6/8] Rustup 1.98.0 + aarch64-apple-ios ==="
export RUSTUP_HOME="$B/rustup"
export CARGO_HOME="$B/cargo"
export PATH="$CARGO_HOME/bin:$PATH"
if [ ! -x "$CARGO_HOME/bin/rustup" ]; then
    curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path --default-toolchain 1.98.0 --profile minimal
fi
rustup target add aarch64-apple-ios --toolchain 1.98.0
rustc +1.98.0 --version

echo "=== [7/8] Configure MaliMetal .env & venv ==="
MM="$B/src/MaliMetal"
git config --global --add safe.directory "$UX/drivers/AdrenoMetal"
if ! git -C "$UX/drivers/AdrenoMetal" rev-parse --verify d6ca655 >/dev/null 2>&1; then
    [ -d "$B/src/AdrenoMetal" ] || git clone https://github.com/UniXNU/AdrenoMetal.git "$B/src/AdrenoMetal"
    git config --global --add safe.directory "$B/src/AdrenoMetal"
    ADRENO_UNIXNU="$B/src/unixnu-adreno-shim"
    mkdir -p "$ADRENO_UNIXNU/drivers"
    ln -sfn "$B/src/AdrenoMetal" "$ADRENO_UNIXNU/drivers/AdrenoMetal"
    ln -sfn "$UX/scripts" "$ADRENO_UNIXNU/scripts"
    UNIXNU_ENV="$ADRENO_UNIXNU"
else
    UNIXNU_ENV="$UX"
fi

cat > "$MM/.env" <<EOF
LLVM_BIN=$B/toolchain/bin
LLVM_BIN_NEW=$B/toolchain/bin
IOS_SDK=$B/sdk/iPhoneOS16.5.sdk
MESA_BUILD=$B/mesa-build
M2V=$B/src/metal2vulkan
BRIDGE_OUT=$B/bridge-out
UNIXNU=$UNIXNU_ENV
DEVICE_DIR=$BASE/UniXNU-TaishanPi4M
UEFI_EVB10_DIR=$BASE/UniXNU-opi5plus
MALI_DIR=$B/src/Mali
MESA_SRC_ORIG=$B/src/mesa-orig
EOF

if [ ! -x "$B/mesa-build/venv/bin/meson" ]; then
    python3 -m venv "$B/mesa-build/venv"
    "$B/mesa-build/venv/bin/pip" install -q meson mako pyyaml packaging ply
fi
sed -i 's/patch -p1 -s -d/patch -p1 --fuzz=3 -s -d/' "$MM/mesa-build/prepare-mesa-src.sh"

echo "=== [8/8] Fetch LLVM 20.1.8 + SPIRV + glslang & apply metal2vulkan patches ==="
bash "$MM/mesa-build/fetch.sh"
bash "$MM/metal-plugin/m2v-patches/apply.sh"
echo "CLEAN_SETUP_ALL_DONE"
