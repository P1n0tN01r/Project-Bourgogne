cat <<'EOF' > ~/flipper-pi/install.sh
#!/usr/bin/env bash
set -euo pipefail

BASE_DIR="$HOME/flipper-pi"
BIN_DIR="$BASE_DIR/bin"
BLE_DIR="$BASE_DIR/modules/ble"
USB_DIR="$BASE_DIR/modules/usb"
LOG_DIR="$BASE_DIR/logs"
SNAP_DIR="$LOG_DIR/snapshots"
BAK_DIR="$BASE_DIR/backups/$(date +%Y%m%d_%H%M%S)"

mkdir -p "$BIN_DIR" "$BLE_DIR" "$USB_DIR" "$LOG_DIR" "$SNAP_DIR" "$BAK_DIR"

# Backup existing files before replacing
for f in "$BIN_DIR/bourgogne" "$BLE_DIR/ble_test.py" "$USB_DIR/badusb_status.sh" "$USB_DIR/usb_gadget.sh" "$USB_DIR/hid_test.py"; do
  [[ -f "$f" ]] && cp -a "$f" "$BAK_DIR/" || true
done

# 1. Bluetooth recovery service
sudo tee /etc/systemd/system/bourgogne-bt-fix.service >/dev/null <<'UNIT'
[Unit]
Description=Bourgogne Bluetooth Recovery Guard
After=bluetooth.service
Wants=bluetooth.service

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'rfkill unblock bluetooth || true; hciconfig hci0 up || true; bluetoothctl --timeout 3 power on || true'

[Install]
WantedBy=multi-user.target
UNIT

sudo systemctl daemon-reload
sudo systemctl enable bourgogne-bt-fix.service >/dev/null 2>&1 || true

# 2. BLE module (scan, r-rescan, snapshot diff, Key/UUID summary, GATT, PAIR+RETRY, btmon)
cat <<'PY' > "$BLE_DIR/ble_test.py"
#!/usr/bin/env python3
from pathlib import Path
import datetime
import re
import subprocess
import sys
import time

LOG_DIR = Path.home() / "flipper-pi/logs"
SNAP_DIR = LOG_DIR / "snapshots"
SCAN_LOG = LOG_DIR / "ble_scan_latest.log"
GATT_LOG = LOG_DIR / "ble_gatt_latest.log"
BTMON_LOG = LOG_DIR / "btmon_capture.bts"

ANSI_RE = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")
MAC_RE = re.compile(r"\b([0-9A-F]{2}(?::[0-9A-F]{2}){5})\b", re.I)


def strip_ansi(text: str) -> str:
    return ANSI_RE.sub("", text)


def run_btctl(commands: list[str], sleep_between: float = 1.0, timeout: int = 18) -> str:
    proc = subprocess.Popen(
        ["bluetoothctl"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        bufsize=1,
    )
    raw = ""
    try:
        assert proc.stdin is not None
        for cmd in commands:
            proc.stdin.write(cmd + "\n")
            proc.stdin.flush()
            time.sleep(sleep_between)
        proc.stdin.write("exit\n")
        proc.stdin.flush()
        out, _ = proc.communicate(timeout=timeout)
        raw = out or ""
    except subprocess.TimeoutExpired:
        proc.kill()
        out, _ = proc.communicate()
        raw = (out or "") + "\n[WARN] bluetoothctl timed out."
    return raw


def status_report() -> str:
    hciconf = subprocess.run(["hciconfig", "-a"], capture_output=True, text=True).stdout
    rfk = subprocess.run(["rfkill", "list", "bluetooth"], capture_output=True, text=True).stdout
    svc = subprocess.run(["systemctl", "is-active", "bluetooth"], capture_output=True, text=True).stdout.strip()
    lines = [f"BLUETOOTH_SERVICE: {svc or 'unknown'}"]
    for ln in rfk.splitlines():
        if "blocked" in ln.lower():
            lines.append(ln.strip())
    for ln in hciconf.splitlines():
        if any(k in ln for k in ("hci0:", "BD Address:", "UP RUNNING", "DOWN")):
            lines.append(ln.strip())
    return "\n".join(lines)


def scan_ble(duration: int = 10) -> tuple[list[tuple[str, str, str]], str]:
    proc = subprocess.Popen(
        ["bluetoothctl"],
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        text=True,
        bufsize=1,
    )
    raw = ""
    try:
        assert proc.stdin is not None
        proc.stdin.write("power on\nscan off\nscan on\n")
        proc.stdin.flush()
        time.sleep(max(3, duration))
        proc.stdin.write("scan off\ninfo\nexit\n")
        proc.stdin.flush()
        out, _ = proc.communicate(timeout=duration + 12)
        raw = out or ""
    except subprocess.TimeoutExpired:
        proc.kill()
        out, _ = proc.communicate()
        raw = (out or "") + "\n[WARN] Scan timed out."

    clean = strip_ansi(raw)
    devices: dict[str, list[str]] = {}
    for line in clean.splitlines():
        m = MAC_RE.search(line)
        if not m:
            continue
        mac = m.group(1).upper()
        rssi = ""
        rm = re.search(r"RSSI:\s*(-?\d+|0x[0-9a-fA-F]+)", line)
        if rm:
            rssi = rm.group(1)
        name = ""
        parts = line.split(mac, 1)[-1].strip()
        if "RSSI:" not in parts and parts:
            name = parts
        entry = devices.setdefault(mac, ["", ""])
        if name and not entry[0]:
            entry[0] = name
        if rssi:
            entry[1] = rssi

    rows = [(mac, v[0] or "Unknown", v[1] or "-") for mac, v in sorted(devices.items())]
    return rows, clean


def inspect_gatt(mac: str) -> tuple[str, str]:
    mac = mac.strip().upper()
    raw = run_btctl(
        ["power on", "scan off", f"connect {mac}", f"info {mac}"],
        sleep_between=2.0,
        timeout=20,
    )
    clean = strip_ansi(raw)
    connected = ("Connection successful" in clean) or ("Connected: yes" in clean)
    report = "\n".join(
        [
            f"TARGET: {mac}",
            f"CONNECTED: {'YES' if connected else 'NO'}",
            f"GATT: {'AVAILABLE' if connected else 'UNKNOWN (connect failed; pairing or range check needed)'}",
        ]
    )
    return report, clean


def pair_and_retry_gatt(mac: str) -> tuple[str, str]:
    mac = mac.strip().upper()
    raw = run_btctl(
        [
            "power on",
            "scan off",
            "agent NoInputNoOutput",
            "default-agent",
            f"trust {mac}",
            f"pair {mac}",
            f"connect {mac}",
            f"info {mac}",
        ],
        sleep_between=2.5,
        timeout=26,
    )
    clean = strip_ansi(raw)
    connected = ("Connection successful" in clean) or ("Connected: yes" in clean)
    paired = "Paired: yes" in clean
    trusted = "Trusted: yes" in clean
    report = "\n".join(
        [
            f"TARGET: {mac} (PAIR+RETRY)",
            f"CONNECTED: {'YES' if connected else 'NO'}",
            f"PAIRED: {'YES' if paired else 'NO'} | TRUSTED: {'YES' if trusted else 'NO'}",
        ]
    )
    return report, clean


def print_err_tail(log_path: Path) -> None:
    if not log_path.exists():
        return
    txt = log_path.read_text(encoding="utf-8", errors="replace")
    errs = [
        ln.strip()
        for ln in txt.splitlines()
        if any(k in ln.lower() for k in ("error", "failed", "denied", "timeout", "inprogress", "not available"))
    ]
    tail = txt.splitlines()[-25:]
    print(f"\n--- [CONNECTED: NO] {log_path.name} (errors & tail) ---")
    print("[ERR LINES]")
    for ln in errs[-12:]:
        print(ln)
    print("[TAIL]")
    for ln in tail:
        print(ln)


def save_snapshot(label: str, rows: list[tuple[str, str, str]], raw: str) -> Path:
    SNAP_DIR.mkdir(parents=True, exist_ok=True)
    stamp = datetime.datetime.now().strftime("%Y%m%d_%H%M%S")
    path = SNAP_DIR / f"snap_{stamp}_{label}.log"
    summary = "\n".join(f"{m}\t{n}\t{r}" for m, n, r in rows)
    path.write_text(summary + "\n--- RAW ---\n" + raw + "\n", encoding="utf-8")
    return path


def adv_summary() -> str:
    paths = [p for p in (SCAN_LOG, GATT_LOG) if p.exists()]
    if not paths:
        return "[INFO] No BLE logs found."
    out = []
    for p in paths:
        txt = p.read_text(encoding="utf-8", errors="replace")
        matches = re.findall(
            r"(Device [0-9A-F:]+.*|Name:.*|UUID:.*|ManufacturerData\.Key:.*|ManufacturerData\.Value:.*|AdvertisingFlags:.*)",
            txt,
            re.I,
        )
        out.append(f"=== {p.name} ===")
        out.extend(matches[-30:] or ["(no adv fields)"])
    return "\n".join(out)


def btmon_summary() -> str:
    if not BTMON_LOG.exists():
        return "[INFO] No btmon_capture.bts found."
    res = subprocess.run(["btmon", "-r", str(BTMON_LOG)], capture_output=True, text=True)
    lines = [
        ln.strip()
        for ln in res.stdout.splitlines()
        if re.search(r"connect|disconnect|att |smp |status:|error", ln, re.I)
    ]
    return "\n".join(lines[-30:] or ["(no matching HCI events)"])


def interactive_scan_and_connect() -> None:
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    while True:
        rows, raw = scan_ble(10)
        ts = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")
        header = [f"[{ts}] BLE SCAN (10s)"] + [f"{i+1:2d}  {m}  {n}  (RSSI {r})" for i, (m, n, r) in enumerate(rows)]
        SCAN_LOG.write_text("\n".join(header) + "\n\n--- RAW ---\n" + raw + "\n", encoding="utf-8")
        print("\n" + "\n".join(header))
        print(f"[SAVED] {SCAN_LOG}")

        choice = input("\nEnter index or MAC (r rescan, b cancel) > ").strip()
        if not choice or choice.lower() == "b":
            return
        if choice.lower() == "r":
            continue

        if choice.isdigit():
            idx = int(choice) - 1
            if idx < 0 or idx >= len(rows):
                print("[ERR] Index out of range.")
                continue
            mac = rows[idx][0]
        else:
            mac = choice.upper()

        report, raw_g = inspect_gatt(mac)
        GATT_LOG.write_text(f"[{ts}] BLE GATT {mac}\n{report}\n\n--- RAW ---\n{raw_g}\n", encoding="utf-8")
        print("\n" + report)
        print(f"[SAVED] {GATT_LOG}")

        if "CONNECTED: NO" in report:
            ans = input("\nTry trust + pair + reconnect? [y/N] > ").strip().lower()
            if ans == "y":
                r2, raw2 = pair_and_retry_gatt(mac)
                with GATT_LOG.open("a", encoding="utf-8") as fh:
                    fh.write(f"\n[{ts}] PAIR+RETRY {mac}\n{r2}\n--- RAW2 ---\n{raw2}\n")
                print("\n" + r2)
            print_err_tail(GATT_LOG)
        return


def main() -> None:
    LOG_DIR.mkdir(parents=True, exist_ok=True)
    mode = sys.argv[1] if len(sys.argv) > 1 else "status"
    ts = datetime.datetime.now().strftime("%Y-%m-%d %H:%M:%S")

    if mode == "status":
        print(status_report())
    elif mode == "scan":
        dur = int(sys.argv[2]) if len(sys.argv) > 2 else 10
        rows, raw = scan_ble(dur)
        out = [f"[{ts}] BLE SCAN ({dur}s)"] + [f"{i+1:2d}  {m}  {n}  (RSSI {r})" for i, (m, n, r) in enumerate(rows)]
        SCAN_LOG.write_text("\n".join(out) + "\n\n--- RAW ---\n" + raw + "\n", encoding="utf-8")
        print("\n".join(out))
        print(f"[SAVED] {SCAN_LOG}")
    elif mode == "snapshot":
        label = sys.argv[2] if len(sys.argv) > 2 else "snap"
        rows, raw = scan_ble(8)
        p = save_snapshot(label, rows, raw)
        print(f"[SAVED] {p} ({len(rows)} devices)")
        snaps = sorted(SNAP_DIR.glob("snap_*.log"))
        if len(snaps) >= 2:
            a = set(snaps[-2].read_text(encoding="utf-8").split("--- RAW ---")[0].splitlines())
            b = set(snaps[-1].read_text(encoding="utf-8").split("--- RAW ---")[0].splitlines())
            print("--- DIFF (added / removed) ---")
            for x in sorted(b - a):
                print("+ " + x)
            for x in sorted(a - b):
                print("- " + x)
    elif mode == "adv-summary":
        print(adv_summary())
    elif mode == "btmon-summary":
        print(btmon_summary())
    elif mode == "interactive":
        interactive_scan_and_connect()
    elif mode == "connect":
        if len(sys.argv) < 3:
            print("Usage: ble_test.py connect <MAC>")
            sys.exit(1)
        mac = sys.argv[2].strip().upper()
        report, raw_g = inspect_gatt(mac)
        GATT_LOG.write_text(f"[{ts}] BLE GATT {mac}\n{report}\n\n--- RAW ---\n{raw_g}\n", encoding="utf-8")
        print(report)
        print(f"\n[SAVED] {GATT_LOG}")
        if "CONNECTED: NO" in report:
            try:
                ans = input("\nTry trust + pair + reconnect? [y/N] > ").strip().lower()
            except EOFError:
                ans = ""
            if ans == "y":
                r2, raw2 = pair_and_retry_gatt(mac)
                with GATT_LOG.open("a", encoding="utf-8") as fh:
                    fh.write(f"\n[{ts}] PAIR+RETRY {mac}\n{r2}\n--- RAW2 ---\n{raw2}\n")
                print("\n" + r2)
            print_err_tail(GATT_LOG)
    elif mode == "btmon":
        print(f"[INFO] Capturing HCI to {BTMON_LOG} (Ctrl+C to stop)...")
        subprocess.run(["sudo", "btmon", "-w", str(BTMON_LOG)], check=False)
    else:
        print("Usage: ble_test.py [status|scan|snapshot|adv-summary|btmon-summary|interactive|connect <MAC>|btmon]")


if __name__ == "__main__":
    main()
PY
chmod +x "$BLE_DIR/ble_test.py"

# 3. USB / BadUSB status, gadget switcher (hid / rndis / off), and HID test
cat <<'SH' > "$USB_DIR/badusb_status.sh"
#!/usr/bin/env bash
set -euo pipefail
echo "=== USB GADGET / OTG ==="
ls -la /sys/kernel/config/usb_gadget 2>/dev/null || echo "configfs usb_gadget not mounted"
ls -la /dev/hidg* 2>/dev/null || echo "no /dev/hidg* device"
lsusb || true
SH
chmod +x "$USB_DIR/badusb_status.sh"

cat <<'SH' > "$USB_DIR/usb_gadget.sh"
#!/usr/bin/env bash
set -euo pipefail

GADGET="/sys/kernel/config/usb_gadget/bourgogne"
MODE="${1:-status}"

udc_name() {
  ls /sys/class/udc 2>/dev/null | head -n 1 || true
}

gadget_off() {
  if [[ -d "$GADGET" ]]; then
    echo "" | sudo tee "$GADGET/UDC" >/dev/null 2>&1 || true
    sudo rm -rf "$GADGET/configs/c.1/functions/"* "$GADGET/configs/c.1/strings/"* "$GADGET/functions/"* "$GADGET/strings/"* "$GADGET/configs/c.1" "$GADGET" 2>/dev/null || true
  fi
  sudo modprobe -r g_ether libcomposite 2>/dev/null || true
  echo "[OK] USB gadget stopped."
}

gadget_hid() {
  local udc
  udc="$(udc_name)"
  [[ -n "$udc" ]] || { echo "[ERR] No UDC controller found (check dtoverlay=dwc2)." >&2; exit 1; }
  gadget_off
  sudo modprobe libcomposite
  sudo mkdir -p "$GADGET/strings/0x409" "$GADGET/configs/c.1/strings/0x409" "$GADGET/functions/hid.usb0"
  echo 0x1d6b | sudo tee "$GADGET/idVendor" >/dev/null
  echo 0x0104 | sudo tee "$GADGET/idProduct" >/dev/null
  echo "Bourgogne HID" | sudo tee "$GADGET/strings/0x409/product" >/dev/null
  echo "Config 1" | sudo tee "$GADGET/configs/c.1/strings/0x409/configuration" >/dev/null
  echo 1 | sudo tee "$GADGET/functions/hid.usb0/protocol" >/dev/null
  echo 1 | sudo tee "$GADGET/functions/hid.usb0/subclass" >/dev/null
  echo 8 | sudo tee "$GADGET/functions/hid.usb0/report_length" >/dev/null
  printf '\x05\x01\x09\x06\xa1\x01\x05\x07\x19\xe0\x29\xe7\x15\x00\x25\x01\x75\x01\x95\x08\x81\x02\x95\x01\x75\x08\x81\x03\x95\x05\x75\x01\x05\x08\x19\x01\x29\x05\x91\x02\x95\x01\x75\x03\x91\x03\x95\x06\x75\x08\x15\x00\x25\x65\x05\x07\x19\x00\x29\x65\x81\x00\xc0' | sudo tee "$GADGET/functions/hid.usb0/report_desc" >/dev/null
  sudo ln -sf "$GADGET/functions/hid.usb0" "$GADGET/configs/c.1/"
  echo "$udc" | sudo tee "$GADGET/UDC" >/dev/null
  echo "[OK] HID gadget active on /dev/hidg0."
}

gadget_rndis() {
  gadget_off
  sudo modprobe g_ether || { echo "[ERR] Failed to load g_ether." >&2; exit 1; }
  echo "[OK] RNDIS/Ethernet gadget (g_ether) active."
}

case "$MODE" in
  hid) gadget_hid ;;
  rndis) gadget_rndis ;;
  off) gadget_off ;;
  status) bash "$USB_DIR/badusb_status.sh" ;;
  *) echo "Usage: usb_gadget.sh [status|hid|rndis|off]" >&2; exit 1 ;;
esac
SH
chmod +x "$USB_DIR/usb_gadget.sh"

cat <<'PY' > "$USB_DIR/hid_test.py"
#!/usr/bin/env python3
from pathlib import Path
import sys
import time

DEV = Path("/dev/hidg0")
KEYMAP = {
    "a": 0x04, "b": 0x05, "c": 0x06, "d": 0x07, "e": 0x08, "f": 0x09, "g": 0x0A,
    "h": 0x0B, "i": 0x0C, "j": 0x0D, "k": 0x0E, "l": 0x0F, "m": 0x10, "n": 0x11,
    "o": 0x12, "p": 0x13, "q": 0x14, "r": 0x15, "s": 0x16, "t": 0x17, "u": 0x18,
    "v": 0x19, "w": 0x1A, "x": 0x1B, "y": 0x1C, "z": 0x1D,
    "1": 0x1E, "2": 0x1F, "3": 0x20, "4": 0x21, "5": 0x22, "6": 0x23, "7": 0x24,
    "8": 0x25, "9": 0x26, "0": 0x27, " ": 0x2C, "\n": 0x28,
}

def main() -> None:
    if not DEV.exists():
        print("[ERR] /dev/hidg0 not found. Switch OTG gadget to HID first.")
        sys.exit(1)
    text = " ".join(sys.argv[1:]) if len(sys.argv) > 1 else "hello"
    with DEV.open("wb", buffering=0) as fh:
        for ch in text.lower():
            code = KEYMAP.get(ch)
            if code is None:
                continue
            fh.write(bytes([0, 0, code, 0, 0, 0, 0, 0]))
            time.sleep(0.02)
            fh.write(bytes(8))
            time.sleep(0.02)
    print(f"[OK] Sent HID keystrokes: {text!r}")

if __name__ == "__main__":
    main()
PY
chmod +x "$USB_DIR/hid_test.py"

# 4. Master CLI: bourgogne (0-6 menu)
cat <<'SH' > "$BIN_DIR/bourgogne"
#!/usr/bin/env bash
set -euo pipefail

BASE_DIR="$HOME/flipper-pi"
BLE_PY="$BASE_DIR/modules/ble/ble_test.py"
USB_SH="$BASE_DIR/modules/usb/badusb_status.sh"
GADGET_SH="$BASE_DIR/modules/usb/usb_gadget.sh"
HID_PY="$BASE_DIR/modules/usb/hid_test.py"
LOG_DIR="$BASE_DIR/logs"

get_ip() {
  hostname -I 2>/dev/null | awk '{print $1}'
}

get_otg_state() {
  if [[ -d /sys/kernel/config/usb_gadget/bourgogne ]] && [[ -n "$(cat /sys/kernel/config/usb_gadget/bourgogne/UDC 2>/dev/null || true)" ]]; then
    echo "HID"
  elif lsmod 2>/dev/null | grep -q "^g_ether"; then
    echo "RNDIS"
  else
    echo "STANDBY"
  fi
}

banner() {
  clear
  local ip otg
  ip="$(get_ip)"; ip="${ip:-N/A}"
  otg="$(get_otg_state)"
  cat <<EOF
  ____                        _
 | __ )  ___  _   _ _ __ __ _| | _____  _ __   ___
 |  _ \ / _ \| | | | '__/ _\` | |/ _ \| '_ \ / _ \
 | |_) | (_) | |_| | | | (_| | | (_) | | | |  __/
 |____/ \___/ \__,_|_|  \__, |_|\___/|_| |_|\___|
                        |___/        BOURGOGNE v0.1
  HOST IP: ${ip}   |   OTG: ${otg}
  ---------------------------------------------------
  [0] Exit
  [1] System & BT Guard Status
  [2] BadUSB / OTG (Status / HID / RNDIS / Keystroke)
  [3] BLE Test (Scan / Rescan / Connect / Pair+Retry)
  [4] BLE btmon HCI Capture
  [5] View Logs (Scan / GATT / Adv Key+UUID / btmon)
  [6] Run BT Recovery Guard (bt-fix)
EOF
}

usb_menu() {
  while true; do
    echo ""
    echo "--- BADUSB / OTG ---"
    echo "[1] OTG Status"
    echo "[2] Switch Gadget: HID (/dev/hidg0)"
    echo "[3] Switch Gadget: RNDIS (g_ether)"
    echo "[4] Stop Gadget (off)"
    echo "[5] Send HID Keystroke Test"
    echo "[0] Back"
    read -r -p "Select [0-5] > " sub
    case "$sub" in
      1) bash "$USB_SH"; read -r -p "Please Enter..." _ ;;
      2) bash "$GADGET_SH" hid; read -r -p "Please Enter..." _ ;;
      3) bash "$GADGET_SH" rndis; read -r -p "Please Enter..." _ ;;
      4) bash "$GADGET_SH" off; read -r -p "Please Enter..." _ ;;
      5)
        read -r -p "Text to type > " txt
        python3 "$HID_PY" "$txt"
        read -r -p "Please Enter..." _
        ;;
      0) return ;;
      *) echo "Invalid option." ;;
    esac
  done
}

ble_menu() {
  while true; do
    echo ""
    echo "--- BLE TEST ---"
    echo "[1] BT Status"
    echo "[2] 10s Scan"
    echo "[3] Scan & Connect (r rescan, PAIR+RETRY)"
    echo "[4] Snapshot & Diff (before/after)"
    echo "[0] Back"
    read -r -p "Select [0-4] > " sub
    case "$sub" in
      1) python3 "$BLE_PY" status; read -r -p "Please Enter..." _ ;;
      2) python3 "$BLE_PY" scan 10; read -r -p "Please Enter..." _ ;;
      3) python3 "$BLE_PY" interactive; read -r -p "Please Enter..." _ ;;
      4)
        read -r -p "Snapshot label (e.g. open/close) > " lbl
        python3 "$BLE_PY" snapshot "${lbl:-snap}"
        read -r -p "Please Enter..." _
        ;;
      0) return ;;
      *) echo "Invalid option." ;;
    esac
  done
}

while true; do
  banner
  read -r -p "Select [0-6] > " opt
  case "$opt" in
    0) exit 0 ;;
    1)
      python3 "$BLE_PY" status
      uptime
      read -r -p "Please Enter..." _
      ;;
    2) usb_menu ;;
    3) ble_menu ;;
    4)
      python3 "$BLE_PY" btmon
      read -r -p "Please Enter..." _
      ;;
    5)
      ls -lh "$LOG_DIR" 2>/dev/null || true
      echo "--- ADV KEY / UUID SUMMARY ---"
      python3 "$BLE_PY" adv-summary
      echo "--- BTMON SUMMARY ---"
      python3 "$BLE_PY" btmon-summary
      read -r -p "Please Enter..." _
      ;;
    6)
      sudo systemctl start bourgogne-bt-fix.service
      python3 "$BLE_PY" status
      read -r -p "Please Enter..." _
      ;;
    *)
      echo "Invalid option."
      sleep 1
      ;;
  esac
done
SH
chmod +x "$BIN_DIR/bourgogne"

sudo ln -sf "$BIN_DIR/bourgogne" /usr/local/bin/bourgogne

python3 -m py_compile "$BLE_PY" "$HID_PY"
bash -n "$BIN_DIR/bourgogne" "$USB_SH" "$USB_DIR/usb_gadget.sh" "$BASE_DIR/install.sh"
echo "[OK] Bourgogne full install complete. Backups: $BAK_DIR"
EOF
chmod +x ~/flipper-pi/install.sh
~/flipper-pi/install.sh
