echo "=========================================================="
echo " Booting iPadOS 17.7.11 (21H461) from eMMC (TaiShanPi 4M)"
echo " (SteamOS: load mmc 1:1 0x00500000 boot.scr.steamos && source 0x00500000)"
echo "=========================================================="
setenv fdt_high ffffffffffffffff
setenv initrd_high ffffffffffffffff
if test -z "${devtype}"; then setenv devtype mmc; fi
if test -z "${devnum}"; then setenv devnum 1; fi
if test -z "${distro_bootpart}"; then setenv distro_bootpart 1; fi
if load ${devtype} ${devnum}:${distro_bootpart} 0x12000000 ipados/board.dtb && fdt addr 0x12000000 && fdt resize 0x4000 && load ${devtype} ${devnum}:${distro_bootpart} 0x0a000000 ipados/Image-ramdisk && load ${devtype} ${devnum}:${distro_bootpart} 0x30000000 ipados/payload.fat; then
    echo "Loaded iPadOS payload (${filesize} bytes), launching EDK2 -> UniXNU..."
    booti 0x0a000000 0x30000000:${filesize} 0x12000000
else
    echo "iPadOS load failed, falling back to SteamOS..."
    load ${devtype} ${devnum}:${distro_bootpart} 0x00500000 boot.scr.steamos && source 0x00500000
fi
