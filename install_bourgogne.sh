cat <<'EOF' > ~/install.sh
#!/usr/bin/env bash
set -euo pipefail

BASE="$HOME/flipper-pi"
BIN="$BASE/bin/bourgogne"
LINK="/usr/local/bin/bourgogne"
BADUSB_SHARED="$BASE/modules/badusb/shared"
PC_DIR="$BASE/modules/badusb/pc"
MOBILE_DIR="$BASE/modules/badusb/mobile"
BLE_DIR="$BASE/modules/ble"
LOG_DIR="$BASE/logs"

echo "[1/7] Preparing directories & backup..."
mkdir -p "$BASE/bin" "$PC_DIR" "$MOBILE_DIR" "$BADUSB_SHARED" "$BLE_DIR" "$LOG_DIR"
if [ -f "$BIN" ]; then
cp "$BIN" "${BIN}.bak.$(date +%s)"
fi

echo "[2/7] Checking dwc2 overlay & kernel modules..."
NEED_REBOOT=0
if [ -f /boot/firmware/config.txt ] && ! grep -q '^dtoverlay=dwc2' /boot/firmware/config.txt; then
echo 'dtoverlay=dwc2' | sudo tee -a /boot/firmware/config.txt >/dev/null
NEED_REBOOT=1
fi
printf 'dwc2\nlibcomposite\n' | sudo tee /etc/modules-load.d/bourgogne-hid.conf >/dev/null

echo "[3/7] Installing bluez, rfkill & boot BT recovery service..."
sudo apt-get update -y
sudo apt-get install -y bluez rfkill
sudo tee /etc/systemd/system/bourgogne-bt-fix.service >/dev/null <<'SEOF'
[Unit]
Description=Bourgogne Bluetooth unblock and HCI recovery
After=bluetooth.service
Wants=bluetooth.service

[Service]
Type=oneshot
ExecStart=/usr/sbin/rfkill unblock bluetooth
ExecStart=/bin/systemctl restart bluetooth
ExecStart=-/usr/bin/hciconfig hci0 up

[Install]
WantedBy=multi-user.target
SEOF
sudo systemctl daemon-reload
sudo systemctl enable bourgogne-bt-fix.service
sudo rfkill unblock bluetooth || true
sudo systemctl restart bluetooth || true
sudo hciconfig hci0 up || true

echo "[4/7] Writing BadUSB shared gadget & runners..."
cat <<'GEOF' > "$BADUSB_SHARED/hid_gadget.sh"
#!/usr/bin/env bash
set -euo pipefail

GADGET="/sys/kernel/config/usb_gadget/bourgogne_kbd"
DEV="/dev/hidg0"

up_gadget() {
sudo modprobe dwc2 libcomposite
if [ -d "$GADGET" ]; then
echo "[OK] Gadget already ON."
return 0
fi
sudo mkdir -p "$GADGET"
echo 0x1d6b | sudo tee "$GADGET/idVendor" >/dev/null
echo 0x0104 | sudo tee "$GADGET/idProduct" >/dev/null
echo 0x0100 | sudo tee "$GADGET/bcdDevice" >/dev/null
echo 0x0200 | sudo tee "$GADGET/bcdUSB" >/dev/null

sudo mkdir -p "$GADGET/strings/0x409"
echo "0123456789" | sudo tee "$GADGET/strings/0x409/serialnumber" >/dev/null
echo "Bourgogne" | sudo tee "$GADGET/strings/0x409/manufacturer" >/dev/null
echo "Bourgogne HID Keyboard" | sudo tee "$GADGET/strings/0x409/product" >/dev/null

sudo mkdir -p "$GADGET/configs/c.1/strings/0x409"
echo "Config 1: HID" | sudo tee "$GADGET/configs/c.1/strings/0x409/configuration" >/dev/null
echo 250 | sudo tee "$GADGET/configs/c.1/MaxPower" >/dev/null

sudo mkdir -p "$GADGET/functions/hid.usb0"
echo 1 | sudo tee "$GADGET/functions/hid.usb0/protocol" >/dev/null
echo 1 | sudo tee "$GADGET/functions/hid.usb0/subclass" >/dev/null
echo 8 | sudo tee "$GADGET/functions/hid.usb0/report_length" >/dev/null

printf '\x05\x01\x09\x06\xa1\x01\x05\x07\x19\xe0\x29\xe7\x15\x00\x25\x01\x75\x01\x95\x08\x81\x02\x95\x01\x75\x08\x81\x03\x95\x06\x75\x08\x15\x00\x25\x65\x05\x07\x19\x00\x29\x65\x81\x00\xc0' \
| sudo tee "$GADGET/functions/hid.usb0/report_desc" >/dev/null

sudo ln -sf "$GADGET/functions/hid.usb0" "$GADGET/configs/c.1/"

UDC=$(ls /sys/class/udc | head -n 1 || true)
if [ -z "$UDC" ]; then
echo "[ERR] No UDC found. Connect OTG data port or reboot after overlay setup." >&2
exit 1
fi
echo "$UDC" | sudo tee "$GADGET/UDC" >/dev/null
echo "[OK] Gadget ON ($UDC)."
}

down_gadget() {
if [ ! -d "$GADGET" ]; then
echo "[OK] Gadget already OFF."
return 0
fi
echo "" | sudo tee "$GADGET/UDC" >/dev/null 2>&1 || true
sudo rm -rf "$GADGET/configs/c.1/hid.usb0" 2>/dev/null || true
sudo rmdir "$GADGET/configs/c.1/strings/0x409" "$GADGET/configs/c.1" 2>/dev/null || true
sudo rmdir "$GADGET/functions/hid.usb0" 2>/dev/null || true
sudo rmdir "$GADGET/strings/0x409" "$GADGET" 2>/dev/null || true
echo "[OK] Gadget OFF."
}

status_gadget() {
if [ -e "$DEV" ]; then
echo "READY"
else
echo "OFF"
fi
}

case "${1:-status}" in
up) up_gadget ;;
down) down_gadget ;;
status) status_gadget ;;
*) echo "Usage: $0 {up|down|status}"; exit 1 ;;
esac
GEOF
chmod +x "$BADUSB_SHARED/hid_gadget.sh"

cat <<'PEOF' > "$PC_DIR/01_hello_notepad.txt"
DELAY 800
WIN_R
DELAY 400
STRING notepad
ENTER
DELAY 600
STRING Hello from Bourgogne!
ENTER
PEOF

cat <<'MEOF' > "$MOBILE_DIR/01_hello_notes.txt"
DELAY 800
SEARCH
DELAY 500
STRING notes
ENTER
DELAY 600
STRING Hello from Bourgogne Mobile!
ENTER
MEOF

cat <<'PCREOF' > "$BADUSB_SHARED/pc_runner.py"
#!/usr/bin/env python3
from pathlib import Path
import sys
import time

HID_DEV = Path("/dev/hidg0")
KEYMAP = {
**{chr(ord("a") + i): 0x04 + i for i in range(26)},
"1": 0x1E, "2": 0x1F, "3": 0x20, "4": 0x21, "5": 0x22,
"6": 0x23, "7": 0x24, "8": 0x25, "9": 0x26, "0": 0x27,
" ": 0x2C, "-": 0x2D, "=": 0x2E, "[": 0x2F, "]": 0x30,
"\\": 0x31, ";": 0x33, "'": 0x34, "`": 0x35, ",": 0x36,
".": 0x37, "/": 0x38, "!": (0x1E, 0x02), "@": (0x1F, 0x02),
"#": (0x20, 0x02), "$": (0x21, 0x02), "%": (0x22, 0x02),
"^": (0x23, 0x02), "&": (0x24, 0x02), "*": (0x25, 0x02),
"(": (0x26, 0x02), ")": (0x27, 0x02), "_": (0x2D, 0x02),
"+": (0x2E, 0x02), ":": (0x33, 0x02), '"': (0x34, 0x02),
"?": (0x38, 0x02),
}

def send_report(fh, mod: int, key: int) -> None:
fh.write(bytes([mod, 0x00, key, 0x00, 0x00, 0x00, 0x00, 0x00]))
fh.flush()
time.sleep(0.02)
fh.write(bytes(8))
fh.flush()
time.sleep(0.02)

def type_text(fh, text: str) -> None:
for ch in text:
    if ch.isupper():
        code = KEYMAP.get(ch.lower())
        if isinstance(code, int):
            send_report(fh, 0x02, code)
        continue
    mapped = KEYMAP.get(ch)
    if mapped is None:
        continue
    if isinstance(mapped, tuple):
        code, mod = mapped
        send_report(fh, mod, code)
    else:
        send_report(fh, 0x00, mapped)

def main() -> None:
if len(sys.argv) < 3:
    print("Usage: pc_runner.py <script_path> <dry|run>")
    sys.exit(1)
script_path = Path(sys.argv[1])
mode = sys.argv[2].lower()
steps = [l.strip() for l in script_path.read_text(encoding="utf-8").splitlines() if l.strip() and not l.strip().startswith("#")]
print(f"\n--- PC BadUSB ({mode.upper()}): {script_path.name} ---")
for s in steps:
    print(f"  {s}")
if mode != "run":
    print("\n[DRY-RUN] No HID reports sent.")
    return
if not HID_DEV.exists():
    print(f"\n[ERR] {HID_DEV} missing. Run 'g' in menu 1 first.")
    sys.exit(2)
with HID_DEV.open("r+b", buffering=0) as fh:
    for s in steps:
        if s.startswith("DELAY "):
            time.sleep(int(s.split()[1]) / 1000.0)
        elif s == "ENTER":
            send_report(fh, 0x00, 0x28)
        elif s == "WIN_R":
            send_report(fh, 0x08, 0x15)
        elif s.startswith("STRING "):
            type_text(fh, s[7:])
print("\n[OK] Payload sent.")

if __name__ == "__main__":
main()
PCREOF
chmod +x "$BADUSB_SHARED/pc_runner.py"

cat <<'MREOF' > "$BADUSB_SHARED/mobile_runner.py"
#!/usr/bin/env python3
from pathlib import Path
import sys
import time

HID_DEV = Path("/dev/hidg0")
KEYMAP = {
**{chr(ord("a") + i): 0x04 + i for i in range(26)},
"1": 0x1E, "2": 0x1F, "3": 0x20, "4": 0x21, "5": 0x22,
"6": 0x23, "7": 0x24, "8": 0x25, "9": 0x26, "0": 0x27,
" ": 0x2C, "-": 0x2D, "=": 0x2E, "[": 0x2F, "]": 0x30,
"\\": 0x31, ";": 0x33, "'": 0x34, "`": 0x35, ",": 0x36,
".": 0x37, "/": 0x38, "!": (0x1E, 0x02), "@": (0x1F, 0x02),
"#": (0x20, 0x02), "$": (0x21, 0x02), "%": (0x22, 0x02),
"^": (0x23, 0x02), "&": (0x24, 0x02), "*": (0x25, 0x02),
"(": (0x26, 0x02), ")": (0x27, 0x02), "_": (0x2D, 0x02),
"+": (0x2E, 0x02), ":": (0x33, 0x02), '"': (0x34, 0x02),
"?": (0x38, 0x02),
}

def send_report(fh, mod: int, key: int) -> None:
fh.write(bytes([mod, 0x00, key, 0x00, 0x00, 0x00, 0x00, 0x00]))
fh.flush()
time.sleep(0.03)
fh.write(bytes(8))
fh.flush()
time.sleep(0.03)

def type_text(fh, text: str) -> None:
for ch in text:
    if ch.isupper():
        code = KEYMAP.get(ch.lower())
        if isinstance(code, int):
            send_report(fh, 0x02, code)
        continue
    mapped = KEYMAP.get(ch)
    if mapped is None:
        continue
    if isinstance(mapped, tuple):
        code, mod = mapped
        send_report(fh, mod, code)
    else:
        send_report(fh, 0x00, mapped)

def main() -> None:
if len(sys.argv) < 3:
    print("Usage: mobile_runner.py <script_path> <dry|run>")
    sys.exit(1)
script_path = Path(sys.argv[1])
mode = sys.argv[2].lower()
steps = [l.strip() for l in script_path.read_text(encoding="utf-8").splitlines() if l.strip() and not l.strip().startswith("#")]
print(f"\n--- Mobile BadUSB ({mode.upper()}): {script_path.name} ---")
for s in steps:
    print(f"  {s}")
if mode != "run":
    print("\n[DRY-RUN] No HID reports sent.")
    return
if not HID_DEV.exists():
    print(f"\n[ERR] {HID_DEV} missing. Run 'g' in menu 2 first.")
    sys.exit(2)
with HID_DEV.open("r+b", buffering=0) as fh:
    for s in steps:
        if s.startswith("DELAY "):
            time.sleep(int(s.split()[1]) / 1000.0)
        elif s == "ENTER":
            send_report(fh, 0x00, 0x28)
        elif s == "TAB":
            send_report(fh, 0x00, 0x2B)
        elif s == "BACK":
            send_report(fh, 0x00, 0x29)
        elif s == "HOME":
            send_report(fh, 0x08, 0x0B)
        elif s == "SEARCH":
            send_report(fh, 0x08, 0x16)
        elif s.startswith("STRING "):
            type_text(fh, s[7:])
print("\n[OK] Mobile payload sent.")

if __name__ == "__main__":
main()
MREOF
chmod +x "$BADUSB_SHARED/mobile_runner.py"

echo "[5/7] Writing BLE Test module (ble_test.py)..."
python3 - <<'PY'
import pathlib, textwrap

ble_code = textwrap.dedent("""\
#!/usr/bin/env python3
from datetime import datetime
from pathlib import Path
import re
import shutil
import subprocess
import sys
import time

LOG_DIR = Path.home() / "flipper-pi/logs"
SCAN_LOG = LOG_DIR / "ble_scan_latest.log"
GATT_LOG = LOG_DIR / "ble_gatt_latest.log"
DEV_RE = re.compile(r"(?:Device|\\[NEW\\] Device)\\s+([0-9A-F:]{17})\\s+(.*)", re.IGNORECASE)
UUID_RE = re.compile(r"\\b([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\\b", re.IGNORECASE)
STD_16_PREFIXES = ("000018", "00002a", "000029")

def run_cmd(args, timeout=12):
    try:
        p = subprocess.run(args, capture_output=True, text=True, timeout=timeout, check=False)
        return p.returncode, ((p.stdout or "") + (p.stderr or "")).strip()
    except subprocess.TimeoutExpired:
        return 124, "[TIMEOUT]"
    except FileNotFoundError:
        return 127, f"[MISSING] {args[0]}"

def strip_ansi(text):
    return re.sub(r"\\x1b\\[[0-9;]*[A-Za-z]", "", text)

def recover_adapter():
    run_cmd(["sudo", "rfkill", "unblock", "bluetooth"], timeout=6)
    run_cmd(["sudo", "systemctl", "start", "bluetooth"], timeout=8)
    run_cmd(["sudo", "hciconfig", "hci0", "up"], timeout=6)

def adapter_status():
    sections = []
    for cmd, title in [
        (["rfkill", "list", "bluetooth"], "rfkill"),
        (["hciconfig", "-a"], "hciconfig"),
        (["bluetoothctl", "show"], "controller"),
    ]:
        if shutil.which(cmd[0]):
            _, out = run_cmd(cmd, timeout=6)
            sections.append(f"[{title}]\\n{out or '(empty)'}")
    return "\\n\\n".join(sections)

def parse_devices(raw):
    found = {}
    for line in strip_ansi(raw).splitlines():
        m = DEV_RE.search(line)
        if m:
            mac = m.group(1).upper()
            name = m.group(2).strip() or "(unknown)"
            if mac not in found or found[mac] == "(unknown)":
                found[mac] = name
    return sorted(found.items())

def scan_ble(seconds=10):
    if not shutil.which("bluetoothctl"):
        return [], "[ERR] bluetoothctl not found."
    def once(sec):
        proc = subprocess.Popen(
            ["bluetoothctl"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True, bufsize=1,
        )
        try:
            assert proc.stdin is not None
            proc.stdin.write("power on\\nscan on\\n")
            proc.stdin.flush()
            time.sleep(max(1, sec))
            proc.stdin.write("scan off\\ndevices\\nexit\\n")
            proc.stdin.flush()
            out, _ = proc.communicate(timeout=14)
            return out or ""
        except subprocess.TimeoutExpired:
            proc.kill()
            out, _ = proc.communicate()
            return (out or "") + "\\n[WARN] Scan timed out."
    raw = once(seconds)
    if "org.bluez.Error.NotReady" in raw or "org.bluez.Error.Failed" in raw:
        recover_adapter()
        time.sleep(1.5)
        raw = once(seconds)
    return parse_devices(raw), raw

def is_custom_uuid(uuid):
    u = uuid.lower()
    if not u.endswith("-0000-1000-8000-00805f9b34fb"):
        return True
    return not u.startswith(STD_16_PREFIXES)

def inspect_gatt(mac, wait_sec=5):
    if not shutil.which("bluetoothctl"):
        return "[ERR] bluetoothctl not found.", ""
    mac = mac.strip().upper()
    proc = subprocess.Popen(
        ["bluetoothctl"], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT, text=True, bufsize=1,
    )
    raw = ""
    try:
        assert proc.stdin is not None
        proc.stdin.write("power on\\n")
        proc.stdin.flush()
        time.sleep(1.0)
        proc.stdin.write(f"connect {mac}\\n")
        proc.stdin.flush()
        time.sleep(max(2, wait_sec))
        proc.stdin.write(f"menu gatt\\nlist-attributes\\nattribute-info\\nback\\ndisconnect {mac}\\nexit\\n")
        proc.stdin.flush()
        out, _ = proc.communicate(timeout=16)
        raw = out or ""
    except subprocess.TimeoutExpired:
        proc.kill()
        out, _ = proc.communicate()
        raw = (out or "") + "\\n[WARN] GATT inspection timed out."
    clean = strip_ansi(raw)
    connected = ("Connection successful" in clean) or ("Connected: yes" in clean)
    uuids = []
    for m in UUID_RE.finditer(clean):
        u = m.group(1).lower()
        if u not in uuids:
            uuids.append(u)
    attrs = [
        line.strip() for line in clean.splitlines()
        if any(k in line.lower() for k in ("primary service", "characteristic", "descriptor", "flags", "uuid"))
        and (UUID_RE.search(line) or "flags" in line.lower())
    ]
    lines = [f"TARGET: {mac}", f"CONNECTED: {'YES' if connected else 'NO'}"]
    if not connected:
        lines.append("GATT: UNKNOWN (connect failed; pairing or range check needed)")
        return "\\n".join(lines), raw
    lines.append(f"GATT: {'YES' if uuids else 'NO / EMPTY'} (UUID count: {len(uuids)})")
    if uuids:
        lines.append("\\n[UUID Classification]")
        for u in uuids[:25]:
            kind = "CUSTOM" if is_custom_uuid(u) else "STANDARD"
            lines.append(f"  - {u}  [{kind}]")
    flags_blob = " ".join(attrs).lower()
    lines.append("\\n[Capabilities & Security Summary]")
    lines.append(f"  Readable : {'YES' if 'read' in flags_blob else 'NO / UNDETECTED'}")
    lines.append(f"  Writable : {'YES' if ('write' in flags_blob or 'write-without-response' in flags_blob) else 'NO / UNDETECTED'}")
    lines.append(f"  Notify   : {'YES' if ('notify' in flags_blob or 'indicate' in flags_blob) else 'NO / UNDETECTED'}")
    sec = any(k in flags_blob for k in ("encrypt", "secure", "authenticated", "authoriz"))
    lines.append(f"  Secure   : {'LIKELY SECURE' if sec else 'NOT EXPLICITLY SECURE / CHECK PAIRING'}")
    return "\\n".join(lines), raw

def main():
    mode = (sys.argv[1] if len(sys.argv) > 1 else "status").lower()
    ts = datetime.now().isoformat(timespec="seconds")
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    if mode == "status":
        print(adapter_status())
    elif mode == "scan":
        sec = int(sys.argv[2]) if len(sys.argv) > 2 else 10
        devs, raw = scan_ble(sec)
        summary = "\\n".join(f"{mac}  {name}" for mac, name in devs) if devs else "(no BLE devices found)"
        SCAN_LOG.write_text(f"[{ts}] BLE SCAN {sec}s\\n{summary}\\n\\n--- RAW ---\\n{raw}\\n", encoding="utf-8")
        print(summary)
        print(f"\\n[SAVED] {SCAN_LOG}")
    elif mode == "connect":
        if len(sys.argv) < 3:
            print("Usage: ble_test.py connect <MAC>")
            sys.exit(1)
        report, raw = inspect_gatt(sys.argv[2])
        GATT_LOG.write_text(f"[{ts}] BLE GATT {sys.argv[2]}\\n{report}\\n\\n--- RAW ---\\n{raw}\\n", encoding="utf-8")
        print(report)
        print(f"\\n[SAVED] {GATT_LOG}")
    else:
        print("Usage: ble_test.py {status|scan [sec]|connect <MAC>}")
        sys.exit(1)

if __name__ == "__main__":
    main()
""")
p = pathlib.Path.home() / "flipper-pi/modules/ble/ble_test.py"
p.write_text(ble_code, encoding="utf-8")
p.chmod(0o755)
PY

echo "[6/7] Writing master CLI ~/flipper-pi/bin/bourgogne..."
cat <<'BEOF' > "$BIN"
#!/usr/bin/env python3
from datetime import datetime
from pathlib import Path
import re
import subprocess
import sys

BASE = Path.home() / "flipper-pi"
LOG_FILE = BASE / "logs/events.log"

def log_event(tag: str, detail: str) -> None:
LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
ts = datetime.now().isoformat(timespec="seconds")
with LOG_FILE.open("a", encoding="utf-8") as fh:
    fh.write(f"[{ts}] {tag}: {detail}\n")

def gadget_status() -> str:
return "READY" if Path("/dev/hidg0").exists() else "OFF"

def badusb_menu(kind: str) -> None:
sub = "pc" if kind == "pc" else "mobile"
title = "BadUSB - PC" if kind == "pc" else "BadUSB - Mobile"
runner = BASE / f"modules/badusb/shared/{kind}_runner.py"
gadget_sh = BASE / "modules/badusb/shared/hid_gadget.sh"
script_dir = BASE / f"modules/badusb/{sub}"
script_dir.mkdir(parents=True, exist_ok=True)
scripts = sorted(p for p in script_dir.iterdir() if p.is_file())

print(f"\n=== {title} ===")
print("  g  Gadget ON  (enable /dev/hidg0)")
print("  d  Gadget OFF (disable /dev/hidg0)")
for idx, sp in enumerate(scripts, start=1):
    print(f"  {idx}  {sp.name}")
print("  b  Back")
sel = input("Select > ").strip().lower()

if sel == "b":
    return
if sel in ("g", "d"):
    cmd = "up" if sel == "g" else "down"
    subprocess.run([str(gadget_sh), cmd], check=False)
    log_event(f"GADGET_{cmd.upper()}", f"badusb.{sub}")
    input("Press Enter...")
    return
if sel.isdigit() and 1 <= int(sel) <= len(scripts):
    sp = scripts[int(sel) - 1]
    mode = input("Mode [dry/run] (default dry) > ").strip().lower() or "dry"
    rc = subprocess.run(["python3", str(runner), str(sp), mode], check=False).returncode
    log_event(f"BADUSB_{sub.upper()}_{mode.upper()}", f"{sp.name} rc={rc}")
    input("Press Enter...")

def ble_test_menu() -> None:
runner = BASE / "modules/ble/ble_test.py"
scan_log = BASE / "logs/ble_scan_latest.log"
gatt_log = BASE / "logs/ble_gatt_latest.log"

print("\n=== BLE Test ===")
print("  1  Adapter status")
print("  2  BLE Scan (10s)")
print("  3  BLE Connect (GATT / R-W / Custom / Security)")
print("  4  Last scan & GATT log")
print("  b  Back")
sel = input("Select > ").strip().lower()

if sel == "b":
    return
if sel == "1":
    rc = subprocess.run(["python3", str(runner), "status"], check=False).returncode
    log_event("BLE_STATUS", f"rc={rc}")
    input("Press Enter...")
elif sel == "2":
    rc = subprocess.run(["python3", str(runner), "scan", "10"], check=False).returncode
    log_event("BLE_SCAN_10S", f"rc={rc}")
    input("Press Enter...")
elif sel == "3":
    macs = []
    if scan_log.exists():
        for line in scan_log.read_text(encoding="utf-8").splitlines():
            m = re.match(r"^([0-9A-F:]{17})\s+(.*)$", line.strip(), re.IGNORECASE)
            if m:
                macs.append((m.group(1).upper(), m.group(2).strip()))
    if macs:
        print("\nRecent scanned devices:")
        for idx, (mac, name) in enumerate(macs, start=1):
            print(f"  {idx}  {mac}  {name}")
    target = input("Enter index or MAC > ").strip()
    mac = macs[int(target) - 1][0] if (target.isdigit() and 1 <= int(target) <= len(macs)) else target.upper()
    if not re.match(r"^[0-9A-F:]{17}$", mac):
        print("Invalid MAC address.")
        input("Press Enter...")
        return
    rc = subprocess.run(["python3", str(runner), "connect", mac], check=False).returncode
    log_event("BLE_CONNECT_GATT", f"{mac} rc={rc}")
    input("Press Enter...")
elif sel == "4":
    for lp in (scan_log, gatt_log):
        if lp.exists():
            print(f"\n--- {lp.name} ---")
            print(lp.read_text(encoding="utf-8")[-1500:])
    input("Press Enter...")

def placeholder_menu(title: str) -> None:
print(f"\n=== {title} ===")
print("  Not implemented yet.")
input("Press Enter...")

def main() -> None:
menus = [
    ("1", "BadUSB - PC", "On-demand HID gadget + payload"),
    ("2", "BadUSB - Mobile", "On-demand HID gadget + mobile payload"),
    ("3", "BLE Test", "Scan / GATT / security check"),
    ("4", "Wi-Fi Check", "Reserved"),
    ("5", "RF/NFC Stub", "Reserved"),
    ("6", "Logs", "Recent events"),
]
while True:
    print("\n================ BOURGOGNE ================")
    print(f"  HID Gadget: {gadget_status()}")
    for k, name, desc in menus:
        print(f"  {k}  {name:<16} {desc}")
    print("  0  Exit")
    print("-------------------------------------------")
    choice = input("Select [0-6] > ").strip().lower()
    if choice == "0":
        sys.exit(0)
    elif choice == "1":
        badusb_menu("pc")
    elif choice == "2":
        badusb_menu("mobile")
    elif choice == "3":
        ble_test_menu()
    elif choice == "6":
        if LOG_FILE.exists():
            print("\n" + LOG_FILE.read_text(encoding="utf-8")[-1500:])
        else:
            print("\nNo events yet.")
        input("Press Enter...")
    elif choice in ("4", "5"):
        placeholder_menu(dict((k, n) for k, n, _ in menus)[choice])

if __name__ == "__main__":
main()
BEOF
chmod +x "$BIN"
sudo ln -sf "$BIN" "$LINK"

echo "[7/7] Syntax check..."
python3 -m py_compile "$BIN" "$BADUSB_SHARED/pc_runner.py" "$BADUSB_SHARED/mobile_runner.py" "$BLE_DIR/ble_test.py"
echo "[OK] Bourgogne full install complete."
if [ "$NEED_REBOOT" -eq 1 ]; then
echo "[WARN] dtoverlay=dwc2 added. Run 'sudo reboot' before using HID gadget."
fi
EOF
chmod +x ~/install.sh && ~/install.sh
