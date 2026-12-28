# Project-Bourgogne

```text
  ____                                       _
 | __ )  ___  _   _ _ __ __ _  ___   __ _ _ __   ___
 |  _ \ / _ \| | | | '__/ _` |/ _ \ / _` | '_ \ / _ \
 | |_) | (_) | |_| | | | (_| | (_) | (_| | | | |  __/
 |____/ \___/ \__,_|_|  \__, |\___/ \__, |_| |_|\___|
                        |___/        |___/

  [ BOURGOGNE v0.1 // HOST: 172.30.1.8      OTG: OFF ]
  --------------------------------------------------------
   1 BadUSB - PC        (USB HID keyboard/macros)
   2 BadUSB - Mobile    (USB OTG / BLE HID tests)
   3 BLE Test           (Scan / GATT / security check)
   4 Wi-Fi Check        (AP list / IP & port checks)
   5 GPIO Inspect       (Pin levels / status summary)
   6 Scripts & Logs     (Payloads & log viewer)
   0 Exit
  --------------------------------------------------------
  Select [0-6] >
```
# Bourgogne

A standalone, SSH-CLI master menu for **Raspberry Pi Zero 2 W** designed around Flipper Zero-inspired workflows without external RF, NFC, RFID, or IR modules.

## Features (Standalone Pi Zero 2 W)

- **BadUSB - PC**: USB HID keyboard/macro scripts (desktop targets)
- **BadUSB - Mobile**: USB OTG / BLE HID test scripts (mobile targets)
- **BLE Check**: Nearby scan and advertising status checks
- **Wi-Fi Check**: AP listing, IP, and basic port/service checks
- **GPIO Inspect**: Read-only pin level and status summary
- **Scripts & Logs**: Payload listing and execution log viewer (`logs/bourgogne.log`)

## Quick Install

```bash
chmod +x install_bourgogne.sh
./install_bourgogne.sh
