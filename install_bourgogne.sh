#!/usr/bin/env bash
set -euo pipefail

BASE="$HOME/flipper-pi"

echo "[1/4] Creating directory layout..."
mkdir -p "$BASE"/{bin,logs,modules}
mkdir -p "$BASE"/modules/badusb/{pc,mobile,shared}
mkdir -p "$BASE"/modules/{ble,wifi,gpio,scripts}

echo "[2/4] Installing base packages..."
sudo apt-get update -y
sudo apt-get install -y tmux git python3-venv

echo "[3/4] Setting up Python virtual environment..."
python3 -m venv "$BASE/.venv"
"$BASE/.venv/bin/pip" install --upgrade pip

echo "[4/4] Writing Bourgogne entry point..."
cat <<'PYEOF' > "$BASE/bin/bourgogne"
#!/usr/bin/env python3
from pathlib import Path
import os
import socket
import sys

BASE = Path.home() / "flipper-pi"
LOG_FILE = BASE / "logs" / "bourgogne.log"

BANNER = r"""
  ____                                       _
 | __ )  ___  _   _ _ __ __ _  ___   __ _ _ __   ___
 |  _ \ / _ \| | | | '__/ _` |/ _ \ / _` | '_ \ / _ \
 | |_) | (_) | |_| | | | (_| | (_) | (_| | | | |  __/
 |____/ \___/ \__,_|_|  \__, |\___/ \__, |_| |_|\___|
                        |___/        |___/
"""

MENU = [
    ("1", "BadUSB - PC", "USB HID keyboard/macros"),
    ("2", "BadUSB - Mobile", "USB OTG / BLE HID tests"),
    ("3", "BLE Check", "Nearby scan / advertising"),
    ("4", "Wi-Fi Check", "AP list / IP & port checks"),
    ("5", "GPIO Inspect", "Pin levels / status summary"),
    ("6", "Scripts & Logs", "Payloads & log viewer"),
]


def get_ip() -> str:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
            s.connect(("8.8.8.8", 80))
            return s.getsockname()[0]
    except OSError:
        return "offline"


def gadget_status() -> str:
    return "READY" if Path("/sys/kernel/config/usb_gadget").exists() else "OFF"


def log_event(action: str, detail: str = "") -> None:
    LOG_FILE.parent.mkdir(parents=True, exist_ok=True)
    with LOG_FILE.open("a", encoding="utf-8") as f:
        f.write(f"{action} | {detail}\n")


def submenu(title: str, target_dir: Path) -> None:
    target_dir.mkdir(parents=True, exist_ok=True)
    files = sorted(p.name for p in target_dir.iterdir() if p.is_file())
    print(f"\n=== {title} ({target_dir}) ===")
    if not files:
        print("No scripts or entries found.")
    else:
        for idx, name in enumerate(files, start=1):
            print(f"  {idx} {name}")
    log_event("OPEN", title)
    input("\nPress Enter to return to the main menu...")


def main() -> None:
    while True:
        os.system("clear")
        print(BANNER)
        print(f"  [ BOURGOGNE v0.1 // HOST: {get_ip():<15} OTG: {gadget_status()} ]")
        print("  " + "-" * 56)
        for key, label, desc in MENU:
            print(f"   {key} {label:<18} ({desc})")
        print("   0 Exit")
        print("  " + "-" * 56)

        choice = input("  Select [0-6] > ").strip()
        dispatch = {
            "1": ("BadUSB - PC", BASE / "modules/badusb/pc"),
            "2": ("BadUSB - Mobile", BASE / "modules/badusb/mobile"),
            "3": ("BLE Check", BASE / "modules/ble"),
            "4": ("Wi-Fi Check", BASE / "modules/wifi"),
            "5": ("GPIO Inspect", BASE / "modules/gpio"),
            "6": ("Scripts & Logs", BASE / "logs"),
        }
        if choice == "0":
            log_event("EXIT", "clean")
            sys.exit(0)
        if choice in dispatch:
            submenu(*dispatch[choice])
        else:
            print("  Invalid selection.")
            input("  Press Enter...")


if __name__ == "__main__":
    main()
PYEOF

chmod +x "$BASE/bin/bourgogne"
echo "Done. Run: $BASE/bin/bourgogne"
