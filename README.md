# Project-Bourgogne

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
