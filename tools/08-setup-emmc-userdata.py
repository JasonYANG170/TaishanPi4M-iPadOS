import serial, time, sys

SCRIPT = r"""cat << 'EOF' > /tmp/prep-emmc-userdata.sh
#!/usr/bin/env bash
set -euo pipefail
cd /

echo "=== [1/6] Disable SteamOS home auto-expand & stop GUI ==="
systemctl disable --now steamos-tspi4m-expand-home.service 2>/dev/null || true
systemctl stop sddm.service 2>/dev/null || true
systemctl stop user@1000.service 2>/dev/null || true
sleep 2
fuser -km /home 2>/dev/null || true
sleep 1

echo "=== [2/6] Unmount /home safely ==="
if mountpoint -q /home; then
  umount /home
fi
mountpoint -q /home && { echo "ERROR: /home still mounted"; exit 1; }

echo "=== [3/6] Offline e2fsck + shrink /dev/mmcblk0p3 to 180G ==="
e2fsck -fy /dev/mmcblk0p3 || [ $? -le 2 ]
resize2fs /dev/mmcblk0p3 180G

echo "=== [4/6] Repartition GPT: shrink p3 to 186.45 GiB, create 32 GiB p4 (userdata) ==="
# Preserve p3 UUID & type, set p3 end=421460991, create p4 421460992..488570846 name=userdata
if command -v sgdisk >/dev/null 2>&1; then
  P3_GUID=$(sgdisk -i 3 /dev/mmcblk0 | awk '/Partition unique GUID:/ {print $4}')
  P3_TYPE=$(sgdisk -i 3 /dev/mmcblk0 | awk '/Partition GUID code:/ {print $4}')
  echo "Preserving p3 GUID=$P3_GUID TYPE=$P3_TYPE"
  sgdisk -d 3 \
    -n 3:30441472:421460991 -t 3:"$P3_TYPE" -u 3:"$P3_GUID" -c 3:"STEAMOS_HOME" \
    -n 4:421460992:488570846 -t 4:0700 -c 4:"userdata" \
    /dev/mmcblk0
else
  # Fallback using sfdisk
  parted -s /dev/mmcblk0 ---pretend-input-tty resizepart 3 421460991s Yes
  parted -s /dev/mmcblk0 unit s mkpart userdata 421460992s 488570846s
fi
partprobe /dev/mmcblk0 || partx -u /dev/mmcblk0
udevadm settle
sleep 1

echo "=== [5/6] Expand ext4 to exact p3 boundary, fsck & remount /home ==="
resize2fs /dev/mmcblk0p3
e2fsck -fy /dev/mmcblk0p3 || [ $? -le 2 ]
mount /home
df -h / /home
parted -s /dev/mmcblk0 unit GiB print

echo "=== [6/6] Copy 8960 MiB iPadOS root image from TF (/dev/mmcblk1p1) -> eMMC (/dev/mmcblk0p4) ==="
test -b /dev/mmcblk1p1
test -b /dev/mmcblk0p4
dd if=/dev/mmcblk1p1 of=/dev/mmcblk0p4 bs=4M count=2240 conv=fsync status=progress
sync
echo "=== Verify SHNGROOT header on /dev/mmcblk0p4 ==="
head -c 32 /dev/mmcblk0p4 | xxd
cmp -n 1048576 /dev/mmcblk1p1 /dev/mmcblk0p4 && echo "HEADER_1M_MATCH_OK"
echo "EMMC_USERDATA_32G_READY"
EOF
chmod +x /tmp/prep-emmc-userdata.sh
cd / && sudo bash /tmp/prep-emmc-userdata.sh
"""

s = serial.Serial("COM3", 1500000, timeout=0.3)
s.reset_input_buffer()
s.write(b"\r\n")
time.sleep(0.4)
init = s.read(4096).decode("utf-8", errors="replace")
if "login:" in init:
    s.write(b"steamos\n")
    time.sleep(0.8)
    s.write(b"steamos\n")
    time.sleep(1.2)
    s.read(4096)

# Send script line by line gently so UART FIFO doesn't drop chars
for line in SCRIPT.splitlines():
    s.write((line + "\n").encode())
    time.sleep(0.03)

t0 = time.time()
buf = b""
done = False
while time.time() - t0 < 600:
    ch = s.read(4096)
    if not ch:
        continue
    buf += ch
    while b"\n" in buf:
        ln, buf = buf.split(b"\n", 1)
        txt = ln.decode("utf-8", errors="replace").rstrip("\r")
        if txt.strip():
            print(f"[+{int(time.time()-t0):3d}s] {txt}", flush=True)
        if "EMMC_USERDATA_32G_READY" in txt:
            done = True
            break
    if done:
        break
s.close()
if not done:
    print("[ERROR] Did not see EMMC_USERDATA_32G_READY", flush=True)
    sys.exit(1)
