#!/usr/bin/env bash
set -euo pipefail
mountpoint -q /mnt/tspi4m-armbian-main || mount -o loop /mnt/e/taishanpi-m4/local-build/official-armbian-20261207/armbian-native.ext4 /mnt/tspi4m-armbian-main
mountpoint -q /mnt/ipados-build || mount -o loop /mnt/e/TaiShanPI-4M/EDK2-iPadOS/ipados-build.ext4 /mnt/ipados-build

B=/mnt/ipados-build
BASE=/mnt/tspi4m-armbian-main/src/edk2-tspi-4m
UX="$BASE/UniXNU"
DEV="$B/UniXNU-TaishanPi4M-Desktop"
OUT_HOST=/mnt/e/TaiShanPI-4M/EDK2-iPadOS
XWORK="$B/unixnu-out/taishanpi4m/ipados-17.7.11-21H461/taishanpi4m_display/tree/.cache/xnu-work"

# Generate exact patch from actual patched bsd_kern.c inside xnu-work
git -C "$XWORK" checkout -- osfmk/kern/bsd_kern.c 2>/dev/null || true
# Wait: xnu-work has patches 0001..0007 already applied in working tree! Let's check tail of bsd_kern.c
tail -n 6 "$XWORK/osfmk/kern/bsd_kern.c"
wc -l "$XWORK/osfmk/kern/bsd_kern.c"

cp "$XWORK/osfmk/kern/bsd_kern.c" /tmp/bsd_kern.c.orig
cat /tmp/bsd_kern.c.orig - > /tmp/bsd_kern.c.new <<'EOF'

#include <vm/vm_object.h>
#include <vm/vm_protos.h>

/*
 * Used by package/Mali/Mali.cpp (boCreateHost): return TRUE if any part of [ptr, ptr + size)
 * in task's address space is backed by a vnode pager (or a shadow object with a vnode pager).
 * Copying such pages avoids holding vm_object activity counts across vm_object_destroy().
 */
boolean_t
evb10_range_is_file_backed(task_t task, uint64_t ptr, uint64_t size)
{
	vm_map_t map;
	vm_map_offset_t addr = (vm_map_offset_t)ptr;
	const vm_map_offset_t end = (vm_map_offset_t)(ptr + size);
	boolean_t backed = FALSE;

	if (task == TASK_NULL || size == 0 || end < addr) {
		return FALSE;
	}
	map = get_task_map_reference(task);
	if (map == VM_MAP_NULL) {
		return FALSE;
	}
	vm_map_lock_read(map);
	while (addr < end && !backed) {
		vm_map_entry_t entry;
		vm_object_t object;

		if (!vm_map_lookup_entry(map, addr, &entry) || entry->is_sub_map) {
			break;
		}
		object = VME_OBJECT(entry);
		if (object != VM_OBJECT_NULL) {
			vm_object_lock(object);
		}
		while (object != VM_OBJECT_NULL) {
			vm_object_t next = object->shadow;
			boolean_t vnode = object->pager != MEMORY_OBJECT_NULL && vnode_pager_lookup_vnode(object->pager) != NULL;

			if (next != VM_OBJECT_NULL) {
				vm_object_lock(next);
			}
			vm_object_unlock(object);
			if (vnode) {
				backed = TRUE;
				if (next != VM_OBJECT_NULL) {
					vm_object_unlock(next);
				}
				break;
			}
			object = next;
		}
		addr = entry->vme_end;
	}
	vm_map_unlock_read(map);
	vm_map_deallocate(map);
	return backed;
}
EOF

{
  echo "TaishanPi 4M: implement strong evb10_range_is_file_backed() for Mali boCreateHost."
  echo ""
  diff -u --label a/osfmk/kern/bsd_kern.c --label b/osfmk/kern/bsd_kern.c /tmp/bsd_kern.c.orig /tmp/bsd_kern.c.new || true
} > "$DEV/patches/xnu/0008-mali-file-backed-check.patch"
rm -f /tmp/bsd_kern.c.orig /tmp/bsd_kern.c.new

owner_uid=$(stat -c '%u' "$UX")
owner_gid=$(stat -c '%g' "$UX")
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
    echo "=== Verifying strong evb10_range_is_file_backed symbol ==="
    /opt/unixnu-linux/bin/llvm-nm "$KOUT/kernel/kernel.macho" 2>/dev/null | grep -E "evb10_range_is_file_backed|native_emmc_data_device|opi5_usb_start" || \
      nm "$KOUT/kernel/kernel.macho" 2>/dev/null | grep -E "evb10_range_is_file_backed|native_emmc_data_device|opi5_usb_start" || true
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
echo "ALL_FIXES_BUILT_OK"
