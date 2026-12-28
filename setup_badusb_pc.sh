#!/usr/bin/env bash
set -euo pipefail

BASE="$HOME/flipper-pi"
SHARED="$BASE/modules/badusb/shared"
PC_DIR="$BASE/modules/badusb/pc"
BIN="$BASE/bin/bourgogne"

echo "[1/5] Checking dwc2 overlay & module autoload..."
NEED_REBOOT=0
if ! grep -q '^dtoverlay=dwc2' /boot/firmware/config.txt; then
  echo 'dtoverlay=dwc2' | sudo tee -a /boot/firmware/config.txt >/dev/null
  NEED_REBOOT=1
fi
printf 'dwc2\nlibcomposite\n' | sudo tee /etc/modules-load.d/bourgogne-hid.conf >/dev/null

echo "[2/5] Creating BadUSB directories..."
mkdir -p "$PC_DIR" "$BASE/modules/badusb/mobile" "$SHARED"

echo "[3/5] Writing hid_gadget.sh (up / down / status)..."
cat <<'GEOF' > "$SHARED/hid_gadget.sh"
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
chmod +x "$SHARED/hid_gadget.sh"

echo "[4/5] Writing sample payload & pc_runner.py..."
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

cat <<'REOF' > "$SHARED/pc_runner.py"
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
REOF
chmod +x "$SHARED/pc_runner.py"

echo "[5/5] Patching bourgogne menu 1..."
if [ ! -f "$BIN" ]; then
  echo "[ERR] $BIN not found. Run install_bourgogne.sh first." >&2
  exit 1
fi

python3 - <<'PY'
from pathlib import Path

p = Path.home() / "flipper-pi/bin/bourgogne"
src = p.read_text(encoding="utf-8")

src = src.replace(
    'return "READY" if Path("/sys/kernel/config/usb_gadget").exists() else "OFF"',
    'return "READY" if Path("/dev/hidg0").exists() else "OFF"',
    1,
)

if "def badusb_pc_menu(" not in src:
    src = src.replace(
        '        if choice in dispatch:\n            submenu(*dispatch[choice])',
        '        if choice == "1":\n            badusb_pc_menu()\n            continue\n        if choice in dispatch:\n            submenu(*dispatch[choice])',
        1,
    )
    menu_fn = '''
def badusb_pc_menu() -> None:
    import subprocess
    pc_dir = BASE / "modules/badusb/pc"
    gadget_sh = BASE / "modules/badusb/shared/hid_gadget.sh"
    runner = BASE / "modules/badusb/shared/pc_runner.py"
    pc_dir.mkdir(parents=True, exist_ok=True)
    scripts = sorted(p for p in pc_dir.iterdir() if p.is_file())

    print("\\n=== BadUSB - PC ===")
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
        log_event(f"GADGET_{cmd.upper()}", "badusb.pc")
        input("Press Enter...")
        return
    if sel.isdigit() and 1 <= int(sel) <= len(scripts):
        sp = scripts[int(sel) - 1]
        mode = input("Mode [dry/run] (default dry) > ").strip().lower() or "dry"
        rc = subprocess.run(["python3", str(runner), str(sp), mode], check=False).returncode
        log_event(f"BADUSB_PC_{mode.upper()}", f"{sp.name} rc={rc}")
        input("Press Enter...")
'''
    src = src.replace('def main() -> None:', menu_fn + '\n\ndef main() -> None:', 1)

p.write_text(src, encoding="utf-8")
PY

echo "Done."
if [ "$NEED_REBOOT" -eq 1 ]; then
  echo "[WARN] dtoverlay=dwc2 was added. Run 'sudo reboot' before using 'g' (Gadget ON)."
fi

