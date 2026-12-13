#!/usr/bin/env bash
set -euo pipefail

mountpoint -q /mnt/ipados-build || mount -o loop /mnt/e/TaiShanPI-4M/EDK2-iPadOS/ipados-build.ext4 /mnt/ipados-build
mountpoint -q /mnt/tspi4m-armbian-main || mount -o loop /mnt/e/taishanpi-m4/local-build/official-armbian-20261207/armbian-native.ext4 /mnt/tspi4m-armbian-main

export PATH="/mnt/ipados-build/toolchain/bin:/mnt/ipados-build/cargo/bin:$PATH"
DEV=/mnt/ipados-build/UniXNU-TaishanPi4M-Desktop
EVB=/mnt/ipados-build/UniXNU-evb10
UNIXNU=/mnt/tspi4m-armbian-main/src/edk2-tspi-4m/UniXNU
OUT=/mnt/ipados-build/unixnu-out
ARMCPU=/mnt/ipados-build/ArmCpu-rk3588-pinned
FIRM=/mnt/e/TaiShanPI-4M/EDK2-iPadOS/firmware
SERVE=/mnt/e/TaiShanPI-4M/EDK2-iPadOS/serve/recovery

echo "=== [1/6] Integrate Rk3588Emmc into UniXNU-TaishanPi4M-Desktop ==="
rm -rf "$DEV/package/Rk3588Emmc"
cp -a "$EVB/package/Rk3588Emmc" "$DEV/package/Rk3588Emmc"
cp -f "$EVB/scripts/bind-emmc-storage.py" "$DEV/scripts/bind-emmc-storage.py"
mkdir -p "$DEV/scripts/data"
cp -f "$EVB/scripts/data/evb10-storage-interface-audit.json" "$DEV/scripts/data/evb10-storage-interface-audit.json"

python3 - <<'PYEOF'
from pathlib import Path

dev = Path("/mnt/ipados-build/UniXNU-TaishanPi4M-Desktop")

# 1. Patch NativeEmmc.cpp: allow nullptr/empty uuid in native_emmc_data_device -> match leaf writable IOMedia
emmc_cpp = dev / "package/Rk3588Emmc/NativeEmmc.cpp"
txt = emmc_cpp.read_text()

old_match = """    if (!entryUuid || !sameUuid(entryUuid->getCStringNoCopy(), uuid) || !entryMajor || !entryMinor || !bsdName) continue;"""
new_match = """    if (!entryUuid || !entryMajor || !entryMinor || !bsdName) continue;
    if (uuid && uuid[0]) {
      if (!sameUuid(entryUuid->getCStringNoCopy(), uuid)) continue;
    } else {
      OSBoolean *wholeFlag = OSDynamicCast(OSBoolean, entry->getProperty("Whole"));
      OSBoolean *leafFlag = OSDynamicCast(OSBoolean, entry->getProperty("Leaf"));
      if ((wholeFlag && wholeFlag->isTrue()) || (leafFlag && !leafFlag->isTrue())) continue;
    }"""
assert old_match in txt, "old_match not found in NativeEmmc.cpp"
txt = txt.replace(old_match, new_match, 1)

old_guard = """extern "C" int native_emmc_data_device(const char *uuid, int32_t *dev, char *path, size_t pathSize) {
  if (!uuid || !dev || !path || pathSize < 16) return 0;"""
new_guard = """extern "C" int native_emmc_data_device(const char *uuid, int32_t *dev, char *path, size_t pathSize) {
  if (!dev || !path || pathSize < 16) return 0;"""
assert old_guard in txt, "old_guard not found in NativeEmmc.cpp"
txt = txt.replace(old_guard, new_guard, 1)

old_log1 = """    IOLog("NativeEmmc: the Data RAM disk has no volume %s (waited %u s)\\n", uuid, seconds);"""
new_log1 = """    IOLog("NativeEmmc: the Data disk has no volume %s (waited %u s)\\n", (uuid && uuid[0]) ? uuid : "<any>", seconds);"""
txt = txt.replace(old_log1, new_log1, 1)
old_log2 = """    IOLog("NativeEmmc: Data volume %s (%s) is not writable: not offered\\n", uuid, name);"""
new_log2 = """    IOLog("NativeEmmc: Data volume %s (%s) is not writable: not offered\\n", (uuid && uuid[0]) ? uuid : "<any>", name);"""
txt = txt.replace(old_log2, new_log2, 1)
old_log3 = """  IOLog("NativeEmmc: Data volume %s is %s (device %u,%u), writable\\n", uuid, path, major, minor);"""
new_log3 = """  IOLog("NativeEmmc: Data volume %s is %s (device %u,%u), writable\\n", (uuid && uuid[0]) ? uuid : "<any>", path, major, minor);"""
txt = txt.replace(old_log3, new_log3, 1)
emmc_cpp.write_text(txt)
print("Patched NativeEmmc.cpp")

# 2. Add Rk3588Emmc to build-opi5plus-drivers.py
drv_py = dev / "scripts/build-opi5plus-drivers.py"
dtxt = drv_py.read_text()
if "'Rk3588Emmc'" not in dtxt:
    target = "COMPONENTS = {"
    insert = """COMPONENTS = {
    'Rk3588Emmc': (('kits/opi5plus/Rk3588Emmc/NativeEmmc.cpp',), 'rk3588-emmc',
                   ('build/storage-abi/include',), 'object'),"""
    assert target in dtxt
    dtxt = dtxt.replace(target, insert, 1)
    drv_py.write_text(dtxt)
print("Updated build-opi5plus-drivers.py")

# 3. Enable &emmc in dts/taishanpi4m.dts
dts = dev / "dts/taishanpi4m.dts"
dt = dts.read_text()
dt = dt.replace('&emmc { status = "disabled"; };', '&emmc { status = "okay"; };')
dts.write_text(dt)
print("Enabled &emmc in dts/taishanpi4m.dts")

# 4. Add libRk3588Emmc.a to both defconfigs
for cfg_name in ("taishanpi4m_defconfig", "taishanpi4m_display_defconfig"):
    cfg = dev / "configs" / cfg_name
    ct = cfg.read_text()
    if "libRk3588Emmc.a" not in ct:
        ct = ct.replace(
            "-Wl,-force_load,{tree}/build/native-sd/libNativeSd.a",
            "-Wl,-force_load,{tree}/build/rk3588-emmc/libRk3588Emmc.a -Wl,-force_load,{tree}/build/native-sd/libNativeSd.a"
        )
        cfg.write_text(ct)
print("Updated defconfigs with libRk3588Emmc.a")

# 5. Patch 0002-mount-data-volume.patch cleanly (only once)
p0002 = dev / "patches/xnu/0002-mount-data-volume.patch"
pt = p0002.read_text()
if "native_emmc_volume_device" not in pt:
    # Add weak stubs right after native_emmc_root_trusted
    anchor1 = """+__attribute__((weak)) int
+native_emmc_root_trusted(int32_t dev)
+{
+\t(void)dev;
+\treturn 0;
+}"""
    repl1 = anchor1 + """
+
+__attribute__((weak)) int
+native_emmc_volume_device(const char *uuid, int32_t *dev, char *path, size_t pathSize)
+{
+\t(void)uuid; (void)dev; (void)path; (void)pathSize;
+\treturn 0;
+}
+
+__attribute__((weak)) int
+native_emmc_data_device(const char *uuid, int32_t *dev, char *path, size_t pathSize)
+{
+\t(void)uuid; (void)dev; (void)path; (void)pathSize;
+\treturn 0;
+}
+
+__attribute__((weak)) volatile uint64_t native_emmc_block_requests = 0;
+__attribute__((weak)) volatile uint64_t native_emmc_block_failures = 0;
+__attribute__((weak)) volatile uint64_t native_emmc_read_blocks = 0;"""
    assert anchor1 in pt, "anchor1 missing"
    pt = pt.replace(anchor1, repl1, 1)

    # Check emmc-data-persist alongside sd-data-persist
    anchor2 = '+\t(void) PE_parse_boot_argn("sd-data-persist", &persist, sizeof(persist));'
    repl2 = ('+\t(void) PE_parse_boot_argn("sd-data-persist", &persist, sizeof(persist));\n'
             '+\tif (!persist) { (void) PE_parse_boot_argn("emmc-data-persist", &persist, sizeof(persist)); }')
    assert anchor2 in pt, "anchor2 missing"
    pt = pt.replace(anchor2, repl2, 1)

    # SystemOS lookup: try eMMC first, then SD
    anchor3 = """+\t\tif (!native_sd_volume_device("8846FE78-2910-4297-AF97-D59BB6F8FC16", device_path,
+\t\t    sizeof(device_path), &device)) {"""
    repl3 = """+\t\tif (!native_emmc_volume_device("8846FE78-2910-4297-AF97-D59BB6F8FC16", &device,
+\t\t    device_path, sizeof(device_path)) &&
+\t\t    !native_sd_volume_device("8846FE78-2910-4297-AF97-D59BB6F8FC16", device_path,
+\t\t    sizeof(device_path), &device)) {"""
    assert anchor3 in pt, "anchor3 missing"
    pt = pt.replace(anchor3, repl3, 1)

    # Data volume lookup: try eMMC first, then SD
    anchor4 = """+\tif (!native_sd_data_device(device_path, sizeof(device_path), &device)) {"""
    repl4 = """+\tif (!native_emmc_data_device(NULL, &device, device_path, sizeof(device_path)) &&
+\t    !native_sd_data_device(device_path, sizeof(device_path), &device)) {"""
    assert anchor4 in pt, "anchor4 missing"
    pt = pt.replace(anchor4, repl4, 1)

    # Heartbeat counters: sum eMMC + SD
    anchor5 = """+\t\topi5plus_pe_number(native_sd_block_requests);
+\t\topi5plus_pe_puts(", blocks ");
+\t\topi5plus_pe_number(native_sd_blocks_read);
+\t\topi5plus_pe_puts(", failures ");
+\t\topi5plus_pe_number(native_sd_block_failures);"""
    repl5 = """+\t\topi5plus_pe_number(native_emmc_block_requests + native_sd_block_requests);
+\t\topi5plus_pe_puts(", blocks ");
+\t\topi5plus_pe_number(native_emmc_read_blocks + native_sd_blocks_read);
+\t\topi5plus_pe_puts(", failures ");
+\t\topi5plus_pe_number(native_emmc_block_failures + native_sd_block_failures);"""
    assert anchor5 in pt, "anchor5 missing"
    pt = pt.replace(anchor5, repl5, 1)

    # Update unified diff hunk line counts cleanly!
    import re
    lines = pt.splitlines(keepends=True)
    out_lines = []
    i = 0
    while i < len(lines):
        m = re.match(r'^@@ -(\d+),(\d+) \+(\d+),(\d+) @@(.*)$', lines[i].rstrip('\r\n'))
        if m:
            old_start, _, new_start, _, rest = m.groups()
            j = i + 1
            old_c = 0
            new_c = 0
            while j < len(lines) and not lines[j].startswith('@@ ') and not lines[j].startswith('diff ') and not lines[j].startswith('--- '):
                if lines[j].startswith('+'):
                    new_c += 1
                elif lines[j].startswith('-'):
                    old_c += 1
                else:
                    old_c += 1
                    new_c += 1
                j += 1
            out_lines.append(f"@@ -{old_start},{old_c} +{new_start},{new_c} @@{rest}\n")
            out_lines.extend(lines[i+1:j])
            i = j
        else:
            out_lines.append(lines[i])
            i += 1
    p0002.write_text("".join(out_lines))
    print("Patched 0002-mount-data-volume.patch and fixed hunk headers")

# 6. Update board.toml with Rk3588Emmc archives and eMMC kernel_args
bt = dev / "board.toml"
btxt = bt.read_text()
if "bind-emmc-storage.py" not in btxt:
    btxt = btxt.replace(
        '"build-sd-driver.py NativeSd",',
        '"build-opi5plus-drivers.py Rk3588Emmc",\n  "bind-emmc-storage.py",\n  "build-sd-driver.py NativeSd",'
    )

# Replace kernel_args cleanly
import re
new_args = [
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
    "emmc=4",
    "emmc-root-trust=1",
    "emmc-data-ram=1",
    "emmc-data-persist=1",
    "sd=0",
    "sd-data-seed=1",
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
    "rk3588-vop-direct=1",
    "rk3588-vop-esmart=2",
    "rk3588-vop-vp=2",
    "rk3588-vop-fence=1",
    "opi5-gop-mirror=0",
    "sheng-aks=1",
    "offline-key-events=1",
    "opi5-hid=1",
    "opi5-hid-input=2",
    "opi5-usb=5",
    "mali=8",
    "mali-metal=1",
    "mali-sched-wait=2",
    "mali-pll=0",
    "mali-div=1",
    "opi5plus-bt=SpringBoard",
    "opi5plus-bt2=backboardd",
    "opi5plus-bt-secs=60",
    "panic_on_crash_disabled=1",
]
cmd_str = " ".join(new_args)
print(f"kernel_args length = {len(cmd_str)} bytes ({len(new_args)} args)")
assert len(cmd_str) <= 990, f"kernel_args too long: {len(cmd_str)}"

args_block = "kernel_args = [\n" + "".join(f'  "{a}",\n' for a in new_args) + "]"
btxt = re.sub(r'kernel_args\s*=\s*\[.*?\]', args_block, btxt, flags=re.S)
bt.write_text(btxt)
print("Updated board.toml")
PYEOF

echo "=== [2/6] Build 4 GiB persistent APFS Data seed (trimmed prefix) ==="
DATA_DIR=/mnt/ipados-build/out/data-seed-4g
mkdir -p "$DATA_DIR"
if [ ! -f "$DATA_DIR/data-seed-front4g.img" ]; then
  MKAPFS=/mnt/ipados-build/apfsprogs/mkapfs/mkapfs
  if [ ! -x "$MKAPFS" ]; then
    MKAPFS=$(find /mnt/ipados-build /mnt/tspi4m-armbian-main -name mkapfs -type f -executable 2>/dev/null | head -n 1)
  fi
  echo "Using mkapfs: $MKAPFS"
  truncate -s 4G "$DATA_DIR/raw4g.img"
  "$MKAPFS" -L OwnerData "$DATA_DIR/raw4g.img"
  python3 - "$DATA_DIR/raw4g.img" "$DATA_DIR/data-seed-front4g.img" <<'PYEOF'
import sys
src, dst = sys.argv[1], sys.argv[2]
chunk = 1024 * 1024
last_nz = 0
with open(src, "rb") as f:
    pos = 0
    while True:
        b = f.read(chunk)
        if not b:
            break
        if any(b):
            last_nz = pos + len(b)
        pos += len(b)
# Round up to 4 KiB + 64 KiB margin
trim_len = ((last_nz + 65535) // 4096) * 4096
with open(src, "rb") as f, open(dst, "wb") as o:
    rem = trim_len
    while rem > 0:
        d = f.read(min(chunk, rem))
        if not d:
            break
        o.write(d)
        rem -= len(d)
print(f"Trimmed 4 GiB APFS Data seed: last_nz={last_nz} -> {trim_len} bytes ({trim_len/1048576:.2f} MiB)")
PYEOF
  rm -f "$DATA_DIR/raw4g.img"
fi

echo "=== [3/6] Re-apply kernel patches & build Pass 1 (taishanpi4m_defconfig) ==="
cd "$UNIXNU"
# Ensure xnu tree gets our updated 0002 patch cleanly by removing stale stamp or letting unixnu re-patch
./unixnu defconfig taishanpi4m_defconfig -D "$DEV" --output-root "$OUT" \
  --local-module "driver:ArmCpu=$ARMCPU"
# Force XNU tree refresh so updated 0002-mount-data-volume.patch is cleanly applied
rm -rf "$OUT/taishanpi4m/xnu-src" "$OUT/taishanpi4m/build/rk3588-emmc" 2>/dev/null || true
./unixnu build kernel -D "$DEV" --output-root "$OUT" \
  --local-module "driver:ArmCpu=$ARMCPU"

echo "=== [4/6] Build Pass 2 (taishanpi4m_display_defconfig) ==="
./unixnu defconfig taishanpi4m_display_defconfig -D "$DEV" --output-root "$OUT" \
  --local-module "driver:ArmCpu=$ARMCPU"
./unixnu build kernel -D "$DEV" --output-root "$OUT" \
  --local-module "driver:ArmCpu=$ARMCPU"

echo "=== [5/6] Verify Rk3588Emmc + Display + Mali symbols in built kernel ==="
KERNEL_OUT=$(find "$OUT/taishanpi4m" -name "kernel*" -o -name "*.macho" 2>/dev/null | grep -E "macho|kernel\.development" | head -n 5 || true)
echo "Candidate kernels: $KERNEL_OUT"
KERNEL_BIN="$OUT/taishanpi4m/build/xnu/BUILD/obj/DEVELOPMENT_ARM64_BCM2837/kernel.development"
if [ ! -f "$KERNEL_BIN" ]; then
  KERNEL_BIN=$(ls -t "$OUT/taishanpi4m"/kernel*.macho "$OUT/taishanpi4m"/build/xnu/kernel* 2>/dev/null | head -n 1)
fi
echo "Checking $KERNEL_BIN"
llvm-nm "$KERNEL_BIN" 2>/dev/null | grep -E "native_emmc_root_trusted|native_emmc_volume_device|native_emmc_data_device|NativeEmmc|mali_start|NativeLegacyDisplay" | head -n 20 || true

echo "=== [6/6] Build 128 MiB payload with 4 GiB eMMC persistent Data + MaliMetal + ActivationStub ==="
./unixnu build payload -D "$DEV" --output-root "$OUT" \
  --local-module "driver:ArmCpu=$ARMCPU" \
  --unique-chip-id 0x000000004d353838 \
  --trust-cache /mnt/ipados-build/out/gpu-trust.bundle \
  --gpu-addon /mnt/ipados-build/out/native-plus-stub.addon \
  --data-ramdisk "$DATA_DIR/data-seed-front4g.img"

PAYLOAD_FAT="$OUT/taishanpi4m/payload.fat"
ls -lh "$PAYLOAD_FAT" "$KERNEL_BIN"
cp -f "$KERNEL_BIN" "$FIRM/xnu-taishanpi4m-emmc-desktop.macho"
cp -f "$PAYLOAD_FAT" "$FIRM/xnu-taishanpi4m-emmc-desktop.fat"
cp -f "$PAYLOAD_FAT" "$SERVE/payload.fat"
sha256sum "$FIRM/xnu-taishanpi4m-emmc-desktop.macho" "$FIRM/xnu-taishanpi4m-emmc-desktop.fat"
echo "EMMC_KERNEL_AND_PAYLOAD_DONE"
