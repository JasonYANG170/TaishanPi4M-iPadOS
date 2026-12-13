#!/usr/bin/env python3
"""Push iPadOS eMMC boot files + boot.scr to TaiShanPi 4M /boot (mmcblk0p1) over SSH/SCP and verify SHA256."""
import os
import pty
import select
import sys
import time

HOST = "steamos@192.168.5.231"
PW = "steamos"
SSH_OPTS = ["-o", "StrictHostKeyChecking=no", "-o", "UserKnownHostsFile=/dev/null", "-o", "ConnectTimeout=10"]
SRC_DIR = "/mnt/e/TaiShanPI-4M/EDK2-iPadOS/serve/recovery"
FILES = ["board.dtb", "Image-ramdisk", "payload.fat", "boot.cmd", "boot.scr", "ipados-boot.sha256"]


def run_pw(argv, timeout=120):
    pid, fd = pty.fork()
    if pid == 0:
        os.execvp(argv[0], argv)
    buf = b""
    pw_sent = 0
    deadline = time.time() + timeout
    while time.time() < deadline:
        r, _, _ = select.select([fd], [], [], 0.5)
        if not r:
            wpid, status = os.waitpid(pid, os.WNOHANG)
            if wpid == pid:
                os.close(fd)
                return os.waitstatus_to_exitcode(status), buf.decode("utf-8", errors="replace")
            continue
        try:
            chunk = os.read(fd, 8192)
        except OSError:
            break
        if not chunk:
            break
        buf += chunk
        tail = buf[-256:].lower()
        if (b"password:" in tail or b"password for" in tail) and pw_sent < 3:
            # Avoid sending twice for the exact same prompt
            if not tail.rstrip().endswith(b"\n"):
                os.write(fd, (PW + "\n").encode())
                pw_sent += 1
                time.sleep(0.3)
    try:
        _, status = os.waitpid(pid, 0)
        rc = os.waitstatus_to_exitcode(status)
    except ChildProcessError:
        rc = 0
    os.close(fd)
    return rc, buf.decode("utf-8", errors="replace")


def ssh(cmd, timeout=60):
    return run_pw(["ssh", *SSH_OPTS, HOST, cmd], timeout=timeout)


print("1) Checking SSH connectivity and /boot free space...", flush=True)
rc, out = ssh("df -h /boot; ls -la /boot /boot/extlinux; mkdir -p /tmp/ipados-stage")
print(out, flush=True)
if rc != 0:
    sys.exit(f"SSH check failed (rc={rc})")

print("2) Pushing 133.5 MiB iPadOS boot files over Gigabit Ethernet (SCP)...", flush=True)
src_paths = [os.path.join(SRC_DIR, f) for f in FILES]
rc, out = run_pw(["scp", *SSH_OPTS, *src_paths, f"{HOST}:/tmp/ipados-stage/"], timeout=120)
print(out, flush=True)
if rc != 0:
    sys.exit(f"SCP failed (rc={rc})")

print("3) Verifying checksums, installing onto /boot (eMMC p1), backing up SteamOS boot config...", flush=True)
install_cmd = r"""echo steamos | sudo -S bash -euo pipefail -c '
cd /tmp/ipados-stage
sha256sum -c ipados-boot.sha256

mkdir -p /boot/ipados
cp -f board.dtb Image-ramdisk payload.fat /boot/ipados/
cp -f ipados-boot.sha256 /boot/ipados/

# Preserve SteamOS original boot scripts (never overwrite existing .steamos backups)
[ -f /boot/extlinux/extlinux.conf.steamos ] || cp -a /boot/extlinux/extlinux.conf /boot/extlinux/extlinux.conf.steamos
[ -f /boot/boot.cmd.steamos ] || cp -a /boot/boot.cmd /boot/boot.cmd.steamos
[ -f /boot/boot.scr.steamos ] || cp -a /boot/boot.scr /boot/boot.scr.steamos

# Switch default eMMC boot to /boot/boot.scr (iPadOS 17.7.11) by moving extlinux.conf aside
rm -f /boot/extlinux/extlinux.conf
cp -f boot.cmd /boot/boot.cmd.ipados
cp -f boot.scr /boot/boot.scr.ipados
cp -f boot.cmd /boot/boot.cmd
cp -f boot.scr /boot/boot.scr

# Install convenient dual-boot switcher scripts inside SteamOS
cat > /usr/local/bin/switch-to-ipados <<EOS
#!/usr/bin/env bash
set -euo pipefail
sudo rm -f /boot/extlinux/extlinux.conf
sudo cp -f /boot/boot.cmd.ipados /boot/boot.cmd
sudo cp -f /boot/boot.scr.ipados /boot/boot.scr
sync
echo "Default eMMC boot switched to iPadOS 17.7.11. Rebooting..."
sudo reboot
EOS
chmod +x /usr/local/bin/switch-to-ipados

cat > /usr/local/bin/switch-to-steamos <<EOS
#!/usr/bin/env bash
set -euo pipefail
sudo cp -a /boot/extlinux/extlinux.conf.steamos /boot/extlinux/extlinux.conf
sudo cp -f /boot/boot.cmd.steamos /boot/boot.cmd
sudo cp -f /boot/boot.scr.steamos /boot/boot.scr
sync
echo "Default eMMC boot switched to SteamOS 0.6.0."
EOS
chmod +x /usr/local/bin/switch-to-steamos

rm -rf /tmp/ipados-stage
sync

echo "=== Verifying files written to eMMC /boot ==="
(cd /boot/ipados && sha256sum board.dtb Image-ramdisk payload.fat)
sha256sum /boot/boot.cmd /boot/boot.scr
df -h /boot
ls -la /boot /boot/ipados /boot/extlinux
echo "INSTALL_EMMC_BOOT_OK"
'"""

rc, out = ssh(install_cmd, timeout=90)
print(out, flush=True)
if rc != 0 or "INSTALL_EMMC_BOOT_OK" not in out:
    sys.exit(f"Install failed (rc={rc})")

print("4) Triggering standalone eMMC reboot (NO TFTP, NO PC intervention)...", flush=True)
ssh("echo steamos | sudo -S reboot", timeout=15)
print("REBOOT_TRIGGERED_OK", flush=True)
