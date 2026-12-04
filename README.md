# TheKit

A portable, zero-install Windows diagnostic, slowness-fix, and disk-rescue toolkit written in PowerShell + C#. Built to live on a USB drive (works great alongside [Ventoy](https://www.ventoy.net/)) or run directly on any Windows 10/11 PC.

## Features

- **System & Disk Health** — Hardware overview, BIOS/Serial, OEM Windows license & activation status, BitLocker status, battery wear & cycle count, and SSD/NVMe SMART telemetry (temperature, wear %, read errors, power-on hours).
- **Slow PC Scan & Fix** — Scans RAM pressure, low `C:\` space, HDD boot bottlenecks, Power Saver throttling, startup bloat, pending reboots/uptime, UI transparency, and temp/cache buildup — then lets you run the fix directly from the results.
- **Space Hunter** — Splits disk usage into:
  - **Safe Junk** with exact-byte cleanup (Temp, Recycle Bin, all Chrome/Edge/Brave/Firefox profiles, dev caches, shader/crash dumps, Windows Update cache, abandoned downloads).
  - **Large Files & Folders** (`>= 100 MB` quick scan, plus **`F` Full Drive Scan** using a fast C# walker for any drive) with direct **Move**, **Open in Explorer**, and **Delete** actions (`C:\Windows` and `C:\Program Files` are protected).
- **Crash & Disk Logs** — 14-day triage of `C:\Windows\Minidump`, Kernel-Power (`41`), BugCheck (`1001`), unexpected shutdowns (`6008`), disk/NTFS I/O errors (`7/11/51/55/153/154`), and app crashes (`1000`).
- **Network Tools** — Live adapter speed, gateway/Cloudflare/Google ping & packet loss, DNS checks, active external connections, open listening ports, Wi-Fi profiles, 1-click DNS switcher, and full Winsock/IP/DNS stack reset.
- **Startup & Processes** — Top RAM/CPU processes with kill option, registry startup viewer/remover (auto-backs up removed entries), and installed apps search.
- **Windows Repair & Drivers** — `DISM RestoreHealth` + `SFC /scannow`, 3rd-party driver export to USB, `chkdsk` scheduling, WinSxS cleanup, and System Restore Point creation.
- **USB & Android (ADB / Fastboot)** — Scans USB/mobile devices, pulls Android device info/battery/storage, reboots to recovery/bootloader/fastbootd, installs APKs, and dumps `logcat`.
- **Virus, Malware & Memory-Hog Scanner (`V`)** — Runs Windows Defender Quick/Full/Custom scans alongside a heuristic trojan/PUA/double-extension & startup persistence scanner, explains in plain English what each detected threat does to the PC, flags high-RAM and unsigned/suspicious running processes (with 1-click kill), and lets you **Quarantine** (reversible safe vault with restore/purge) or **Delete** threats and export a text report.
- **Standalone HTML Report** — Exports a self-contained dark-mode HTML diagnostic report into `Reports/`.

## Quick Start

### Run directly
1. Clone or download this repository:
   ```powershell
   git clone https://github.com/cabreltech/TheKit.git
   cd TheKit
   ```
2. Double-click **`Start-TheKit.bat`** (or run `powershell -ExecutionPolicy Bypass -File .\TheKit.ps1`).
3. Press **`A`** inside the menu whenever you need Administrator privileges for repair/driver/network-reset actions.

### Optional: Bundle portable `adb` & `fastboot`
Third-party binaries are not committed to this repository. To enable the Android ADB/Fastboot tools offline on your USB drive, run:
```powershell
.\Get-Tools.ps1
```
This downloads the official Google `platform-tools` into `Bin\platform-tools\`.

## Requirements

- Windows 10 or Windows 11 (Windows PowerShell 5.1+ built in — no extra runtime required)

## License

Copyright (C) 2026 Cabrel ([@cabreltech](https://github.com/cabreltech))

This project is licensed under the **GNU General Public License v3.0** — see [LICENSE](LICENSE) for details.
