#!/usr/bin/env python3
"""Boot TaiShanPi 4M into EDK2 -> UniXNU -> iPadOS 17.7.11 Desktop via U-Boot TFTP RAM boot.

Starts a local TFTP server on 192.168.5.113:69 serving serve/recovery/{board.dtb,Image-ramdisk,payload.fat},
triggers a clean reboot on the live board, interrupts U-Boot autoboot on COM3 (1500000 baud),
checks TF card presence (mmc dev 0 && mmc rescan), loads the 128 MiB iPadOS desktop RAM payload,
boots via booti, and captures the full live serial log to 12-ddr-to-ipados-desktop.log.
"""
import os
import re
import socket
import struct
import subprocess
import sys
import threading
import time
from pathlib import Path
import serial

HOST = "192.168.5.113"
BOARD = "192.168.5.229"
ROOT = Path(__file__).resolve().parent
SERVE = ROOT / "serve"
LOG_PATH = ROOT / "12-ddr-to-ipados-desktop.log"
ALLOWED = {"recovery/board.dtb", "recovery/Image-ramdisk", "recovery/payload.fat"}

stop_tftp = threading.Event()


def tftp_transfer(peer, request):
    fields = request[2:].rstrip(b"\0").split(b"\0")
    if len(fields) < 2:
        return
    name = fields[0].decode("ascii", errors="ignore").lstrip("/")
    if name not in ALLOWED or fields[1].lower() != b"octet":
        return
    path = SERVE / name
    if not path.is_file():
        print(f"[TFTP] Missing file: {path}", flush=True)
        return
    size = path.stat().st_size
    block_size = 512
    accepted = []
    for k, v in zip(fields[2::2], fields[3::2]):
        if k.lower() == b"blksize":
            block_size = min(int(v), 1468)
            accepted += [b"blksize", str(block_size).encode("ascii")]
        elif k.lower() == b"tsize":
            accepted += [b"tsize", str(size).encode("ascii")]
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as tr, path.open("rb") as src:
        tr.bind((HOST, 0))
        tr.settimeout(1.5)

        def exchange(pkt, blk):
            for _ in range(8):
                tr.sendto(pkt, peer)
                while True:
                    try:
                        ack, addr = tr.recvfrom(128)
                    except TimeoutError:
                        break
                    if addr == peer and len(ack) >= 4 and ack[:4] == struct.pack("!HH", 4, blk):
                        return
            raise TimeoutError(f"no ACK for block {blk}")

        try:
            print(f"[TFTP] Sending {name} ({size} bytes, blksize={block_size}) to {peer}...", flush=True)
            if accepted:
                exchange(b"\0\6" + b"\0".join(accepted) + b"\0", 0)
            blk = 1
            while True:
                chunk = src.read(block_size)
                exchange(struct.pack("!HH", 3, blk) + chunk, blk)
                if len(chunk) < block_size:
                    break
                blk = (blk + 1) % 65536
            print(f"[TFTP] Done {name}", flush=True)
        except Exception as e:
            print(f"[TFTP] Error on {name}: {e}", flush=True)


def run_tftp_server():
    with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
        s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        s.bind((HOST, 69))
        s.settimeout(1.0)
        print(f"[TFTP] Listening on {HOST}:69 serving {SERVE}", flush=True)
        while not stop_tftp.is_set():
            try:
                req, peer = s.recvfrom(2048)
            except TimeoutError:
                continue
            if peer[0] == BOARD and len(req) >= 6 and struct.unpack("!H", req[:2])[0] == 1:
                threading.Thread(target=tftp_transfer, args=(peer, req), daemon=True).start()


def main():
    wait_reset = "--wait-reset" in sys.argv
    xnu_reset = "--xnu-reset" in sys.argv
    com3_reboot = "--com3-reboot" in sys.argv
    args = [a for a in sys.argv[1:] if a not in ("--wait-reset", "--xnu-reset", "--com3-reboot")]
    duration = int(args[0]) if args else 600
    for f in ALLOWED:
        p = SERVE / f
        if not p.is_file():
            sys.exit(f"Missing serve file: {p}")

    tftp_thread = threading.Thread(target=run_tftp_server, daemon=True)
    tftp_thread.start()
    time.sleep(0.5)

    ser = serial.Serial("COM3", 1500000, timeout=0.05)
    ser.reset_input_buffer()

    log_file = LOG_PATH.open("wb")
    buf = bytearray()

    def pump(secs=0.2, print_lines=False):
        end = time.time() + secs
        while time.time() < end:
            data = ser.read(4096)
            if data:
                log_file.write(data)
                log_file.flush()
                buf.extend(data)
                if print_lines:
                    sys.stdout.write(data.decode("utf-8", errors="replace"))
                    sys.stdout.flush()

    if xnu_reset:
        print("[BOOT] Sending 0x1d (Ctrl-]) over COM3 to reset running XNU back to U-Boot...", flush=True)
        ser.write(b"\x1d")
        time.sleep(0.3)
        ser.write(b"\x1d")
    elif com3_reboot:
        print("[BOOT] Checking COM3 Linux shell / login prompt to trigger reboot...", flush=True)
        ser.write(b"\r\n")
        pump(0.6)
        tail = buf[-512:].decode("utf-8", errors="replace")
        if "login:" in tail:
            ser.write(b"steamos\n")
            pump(0.8)
            ser.write(b"steamos\n")
            pump(1.2)
        ser.write(b"sudo reboot\n")
    else:
        # Check if already at U-Boot prompt or Linux
        ser.write(b"\r")
        pump(0.4)
        tail = buf[-256:].decode("utf-8", errors="replace")
        if "=> " not in tail and not wait_reset:
            print("[BOOT] Triggering clean reboot via WSL SSH (fallback COM3)...", flush=True)
            p = subprocess.run(
                ["wsl", "-d", "Ubuntu", "-u", "root", "--", "python3",
                 "/mnt/e/TaiShanPI-4M/steamos/scripts/ssh_board.py", "sudo reboot"],
                capture_output=True, text=True, timeout=20
            )
            if p.returncode != 0:
                print("[BOOT] SSH reboot failed, sending reboot on COM3...", flush=True)
                ser.write(b"\x03\rsudo reboot\r")

    print("[BOOT] Waiting for U-Boot autoboot prompt on COM3...", flush=True)
    deadline = time.time() + (180 if wait_reset else 60)
    got_uboot = False
    while time.time() < deadline:
        pump(0.05)
        recent = buf[-2048:].decode("utf-8", errors="replace")
        if "Hit any key to stop autoboot" in recent or "Model: LCKFB Taishan Pi 4M" in recent:
            for _ in range(12):
                ser.write(b"\x03")
                time.sleep(0.05)
                pump(0.05)
                if "=> " in buf[-128:].decode("utf-8", errors="replace"):
                    got_uboot = True
                    break
            if got_uboot:
                break
        if recent.rstrip().endswith("=>"):
            got_uboot = True
            break

    if not got_uboot:
        print("[BOOT] ERROR: Did not catch U-Boot prompt!", flush=True)
        stop_tftp.set()
        ser.close()
        log_file.close()
        sys.exit(2)

    print("[BOOT] Caught U-Boot prompt! Checking eMMC partitions (mmc dev 1 || mmc dev 0)...", flush=True)
    ser.write(b"\r")
    pump(0.3)
    mark = len(buf)
    ser.write(b"mmc list; mmc dev 0 && part list mmc 0; mmc dev 1 && part list mmc 1\r")
    t0 = time.time()
    while time.time() - t0 < 5.0:
        pump(0.1)
        out = buf[mark:].decode("utf-8", errors="replace")
        if out.count("=> ") >= 1 and time.time() - t0 > 0.8:
            break
    mmc_out = buf[mark:].decode("utf-8", errors="replace")
    print(mmc_out, flush=True)

    cmd = (
        f"setenv ipaddr {BOARD}; setenv serverip {HOST}; setenv netmask 255.255.255.0; "
        f"setenv netretry once; setenv ethact ethernet@fe1c0000; "
        f"setenv fdt_high ffffffffffffffff; setenv initrd_high ffffffffffffffff; "
        f"if tftpboot 0x12000000 recovery/board.dtb && fdt addr 0x12000000 && fdt resize 0x4000 "
        f"&& tftpboot 0x0a000000 recovery/Image-ramdisk && tftpboot 0x30000000 recovery/payload.fat; "
        f"then booti 0x0a000000 0x30000000:${{filesize}} 0x12000000; fi\r"
    )
    print("[BOOT] Loading DTB + EDK2/UniXNU + 128 MiB iPadOS Desktop payload over Gigabit TFTP...", flush=True)
    ser.write(cmd.encode("ascii"))

    start_time = time.time()
    last_len = len(buf)
    milestones = [
        "DARWINBOOT: video",
        "NativeEmmc: all",
        "NativeEmmc: dma:",
        "NativeSd: published OS",
        "opi5plus: /private/var is the Data volume now",
        "opi5plus: addon: mounted over",
        "opi5plus: exec:",
        "Early boot complete",
        "mali:",
        "opi5: display",
        "SpringBoard",
        "backboardd",
        "panic(",
    ]
    seen = set()
    print(f"[BOOT] Streaming & watching milestones for up to {duration}s (full log -> {LOG_PATH})...", flush=True)
    while time.time() - start_time < duration:
        pump(0.25)
        if len(buf) > last_len:
            chunk_str = buf[last_len:].decode("utf-8", errors="replace")
            last_len = len(buf)
            for line in chunk_str.splitlines():
                ls = line.strip()
                if not ls:
                    continue
                if any(k in ls for k in [
                    "DARWINBOOT", "NativeEmmc:", "NativeSd:", "opi5plus:", "opi5:", "mali:", "rk3588:",
                    "Early boot complete", "panic(", "Debugger", "SpringBoard", "backboardd",
                    "IOMFB", "gop blit", "swap ok", "hid:", "Ignition", "libignition",
                    "TFTP", "Bytes transferred", "Starting kernel", "UNIXNU:",
                    "Synchronous Exception", "VOP VP", "HdptxPostEnable", "GraphicsConsole",
                    "seed:", "addon:", "exec:", "data-persist:", "flips "
                ]) and "ohci1" not in ls:
                    print(f"[{int(time.time()-start_time):4d}s] {ls}", flush=True)
                if "Synchronous Exception" in ls:
                    pump(3.0, print_lines=True)
                    stop_tftp.set()
                    ser.close()
                    log_file.close()
                    sys.exit(5)
                for m in milestones:
                    if m in ls and m not in seen:
                        seen.add(m)
                if "panic(" in ls:
                    print("[BOOT] KERNEL PANIC DETECTED — capturing 5s more and exiting.", flush=True)
                    pump(5.0)
                    stop_tftp.set()
                    ser.close()
                    log_file.close()
                    sys.exit(4)

    stop_tftp.set()
    ser.close()
    log_file.close()
    print(f"[BOOT] Capture finished ({duration}s). Seen milestones: {sorted(seen)}", flush=True)


if __name__ == "__main__":
    main()
