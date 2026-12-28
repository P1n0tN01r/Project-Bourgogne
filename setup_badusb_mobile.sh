#!/usr/bin/env bash
set -euo pipefail

BASE="$HOME/flipper-pi"
SHARED="$BASE/modules/badusb/shared"
MOBILE_DIR="$BASE/modules/badusb/mobile"
BIN="$BASE/bin/bourgogne"

echo "[1/4] Checking hid_gadget.sh & mobile directories..."
mkdir -p "$MOBILE_DIR" "$SHARED"
if [ ! -x "$SHARED/hid_gadget.sh" ]; then
  echo "[ERR] $SHARED/hid_gadget.sh not found. Run ~/setup_badusb_pc.sh first." >&2
  exit 1
fi

echo "[2/4] Writing sample mobile payload..."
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

echo "[3/4] Writing mobile_runner.py..."
cat <<'RREOF' > "$SHARED/mobile_runner.py"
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
    steps = [
        l.strip()
        for l in script_path.read_text(encoding="utf-8").splitlines()
        if l.strip() and not l.strip().startswith("#")
    ]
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
                send_report(fh, 0x00, 0x29)  # ESC / back fallback
            elif s == "HOME":
                send_report(fh, 0x08, 0x0B)  # GUI + h
            elif s == "SEARCH":
                send_report(fh, 0x08, 0x16)  # GUI + s / spotlight
            elif s.startswith("STRING "):
                type_text(fh, s[7:])
    print("\n[OK] Mobile payload sent.")

if __name__ == "__main__":
    main()
RREOF
chmod +x "$SHARED/mobile_runner.py"

echo "[4/4] Patching bourgogne menu 2..."
if [ ! -f "$BIN" ]; then
  echo "[ERR] $BIN not found. Run install_bourgogne.sh first." >&2
  exit 1
fi

python3 - <<'PY'
from pathlib import Path

p = Path.home() / "flipper-pi/bin/bourgogne"
src = p.read_text(encoding="utf-8")

if "def badusb_mobile_menu(" not in src:
    src = src.replace(
        '        if choice == "1":\n            badusb_pc_menu()\n            continue',
        '        if choice == "1":\n            badusb_pc_menu()\n            continue\n        if choice == "2":\n            badusb_mobile_menu()\n            continue',
        1,
    )
    menu_fn = '''
def badusb_mobile_menu() -> None:
    import subprocess
    mobile_dir = BASE / "modules/badusb/mobile"
    gadget_sh = BASE / "modules/badusb/shared/hid_gadget.sh"
    runner = BASE / "modules/badusb/shared/mobile_runner.py"
    mobile_dir.mkdir(parents=True, exist_ok=True)
    scripts = sorted(p for p in mobile_dir.iterdir() if p.is_file())

    print("\\n=== BadUSB - Mobile ===")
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
        log_event(f"GADGET_{cmd.upper()}", "badusb.mobile")
        input("Press Enter...")
        return
    if sel.isdigit() and 1 <= int(sel) <= len(scripts):
        sp = scripts[int(sel) - 1]
        mode = input("Mode [dry/run] (default dry) > ").strip().lower() or "dry"
        rc = subprocess.run(["python3", str(runner), str(sp), mode], check=False).returncode
        log_event(f"BADUSB_MOBILE_{mode.upper()}", f"{sp.name} rc={rc}")
        input("Press Enter...")
'''
    src = src.replace('def main() -> None:', menu_fn + '\n\ndef main() -> None:', 1)

p.write_text(src, encoding="utf-8")
PY

echo "Done. Test with: bourgogne -> 2"

