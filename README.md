# ADB Super Tool

**Android control, backup and screen toolkit for Windows — one clean menu instead of scattered batch files.**

[![Platform](https://img.shields.io/badge/platform-Windows%2010%20%7C%2011-0078D6?style=flat-square)](#requirements)
[![PowerShell](https://img.shields.io/badge/PowerShell-5.1%2B-5391FE?style=flat-square)](#requirements)
[![Version](https://img.shields.io/badge/version-2.0.0-0E7C66?style=flat-square)](CHANGELOG.md)
[![License](https://img.shields.io/badge/license-MIT-BC8B2D?style=flat-square)](LICENSE)

**Read this guide in Arabic:** [README.ar.md](README.ar.md)

---

## Overview

ADB Super Tool is a free, open-source Windows utility that puts the most useful
`adb` and `scrcpy` tasks behind one friendly console menu. It is a ground-up
rewrite of three overlapping batch scripts, built for reliability and safety:

- **No bundled binaries.** `Setup.bat` downloads the official Android Platform
  Tools from Google and the latest scrcpy release from GitHub, or you can point
  the tool at an existing `adb.exe` / `scrcpy.exe`.
- **No hardcoded paths.** Works from any folder, user account, or drive.
- **No silent destructive actions.** Tweaks save a per-device snapshot before
  changing anything; cleanup moves files to a recoverable trash; permanent
  deletion needs an explicit typed `DELETE`.
- **No device required to try it.** `--doctor`, `--help`, `--version`, and the
  automated test suite work without a phone connected.

## Features

| Menu | What you get |
| --- | --- |
| **[1] Device & Diagnostics** | Device overview (model, Android version, battery, RAM, storage), full status report, top-15 largest files, top memory/CPU processes, installed-apps export, saved Wi-Fi networks. |
| **[2] Backup & Export** | Photos, videos, audio, documents/Downloads, contacts, call log, and SMS exported to your PC, plus a one-click **Full Backup** with `backup_info.txt`. |
| **[3] Performance & Battery** | Animation scales `0.5x`, battery-friendly settings (Wi-Fi scanning, 30 s screen timeout, mobile-data-always-on), and Cloudflare **Private DNS over TLS** (`one.one.one.one`). |
| **[4] App Manager** | List/export packages, disable or re-enable any package, curated **Xiaomi / Redmi / POCO** and **Samsung** debloat presets, extract base + split APKs, and launch apps. |
| **[5] Storage & Cleanup** | Trim app caches, move Download clutter (PDF/DOC/XLS/PPT/TXT/APK) to a **recoverable on-device trash**, restore the last batch, empty trash, or use the separate permanent-delete menu with preview counts. |
| **[6] Screen & Recording** | Mirror the phone with scrcpy, record the screen with no mirror window, mirror + record together (with device audio on Android 11+ or microphone), and take screenshots. |
| **[7] Interface & Extras** | Hide/show status bar clock and battery icons (merging with existing blacklist entries), set and restore music volume, toggle Do Not Disturb, and open an ADB command prompt. |
| **[8] Reset / Restore** | See exactly what the tool has changed for the connected device and undo any or all of it. |
| **[D] Doctor** | One-shot environment check: PowerShell, ADB, scrcpy, output folder writability, data folder, and device readiness. |
| **[S] Switch device** | Choose the active device when more than one phone is connected. |

### Reversible by design

Every setting changed by the tool is stored with its original value in a
per-device JSON state file (`%LOCALAPPDATA%\ADB-Super-Tool\state\`). Disabled
packages, animation scales, battery settings, Private DNS, status bar icons,
and music volume can all be restored from **[8] Reset / Restore** — even after
closing and reopening the tool.

## Quick Start

1. **Get the tool**

   ```powershell
   git clone https://github.com/shakerwork1/ADB-Super-Tool.git
   cd ADB-Super-Tool
   ```

   Or download the ZIP from the GitHub page and extract it anywhere.

2. **Install the Android tools (first time only)**

   Double-click **`Setup.bat`**. It downloads:
   - Android Platform Tools (`adb.exe` + DLLs) from Google into `tools\platform-tools\`
   - The latest 64-bit scrcpy into `tools\scrcpy\`

   Already have `adb.exe` / `scrcpy.exe` in the parent folder (for example
   `platform-tools\`), or on your `PATH`? Setup and the launcher detect them
   automatically and skip the download.

3. **Prepare your phone**
   - Enable **Developer options** (tap *Build number* seven times).
   - Enable **USB debugging** and connect the phone with a data cable.
   - Unlock the phone and accept the **Allow USB debugging** prompt.

4. **Start the tool**

   Double-click **`ADB-Super-Tool.bat`**.

5. **Check everything is ready**

   ```bat
   ADB-Super-Tool.bat --doctor
   ```

   Example output with no phone connected:

   ```text
   DOCTOR - ENVIRONMENT CHECK
   [OK] PowerShell: 5.1.26100.10248 on Microsoft Windows NT 10.0.26300.0
   [OK] ADB: 37.0.0 (C:\Users\you\platform-tools\adb.exe)
   [OK] scrcpy: 3.3.4 (C:\Users\you\platform-tools\scrcpy.exe)
   [OK] Output folder: C:\Users\you\Desktop\ADB-Super-Tool
   [OK] Data folder: C:\Users\you\AppData\Local\ADB-Super-Tool
   [INFO] Device: No device connected (connect a phone with USB debugging enabled).
   ```

## Command-Line Options

```text
ADB-Super-Tool.bat                 Start the interactive menu
ADB-Super-Tool.bat --doctor        Check ADB, scrcpy, folders and device
ADB-Super-Tool.bat --version       Print the version
ADB-Super-Tool.bat --help          Show help
```

| Option | Description |
| --- | --- |
| `--adb <path>` | Use a specific `adb.exe` (or set `ADB_SUPER_TOOL_ADB`). |
| `--scrcpy <path>` | Use a specific `scrcpy.exe` (or set `ADB_SUPER_TOOL_SCRCPY`). |
| `--output <dir>` | Change the output root (or set `ADB_SUPER_TOOL_OUTPUT_DIR`). |
| `--data <dir>` | Change the state/log folder (or set `ADB_SUPER_TOOL_DATA_DIR`). |
| `--no-clear` | Keep previous console output between menus. |

**Tool discovery order**

1. Command-line option or environment variable
2. `tools\platform-tools\adb.exe` and `tools\scrcpy\scrcpy.exe` (installed by `Setup.bat`)
3. The tool folder and its parent folder (e.g. an existing `platform-tools` folder)
4. System `PATH`

Exit codes: `0` success, `1` doctor failure or runtime error, `2` invalid
command-line option.

## Where Your Files Go

Default output root: `Desktop\ADB-Super-Tool\`

| Folder | Contents |
| --- | --- |
| `Backups\` | Photos, videos, audio, documents, contacts/SMS exports, full backups |
| `Reports\` | Full device status reports (`DeviceReport_*.txt`) |
| `Exports\` | Installed-apps lists and other text exports |
| `Recordings\` | Screen recordings captured with scrcpy (`Record_*.mp4`) |
| `Screenshots\` | PNG screenshots pulled from the device |
| `APKs\` | Extracted APKs (base + split APKs) |

Default state and logs: `%LOCALAPPDATA%\ADB-Super-Tool\`

| Folder | Contents |
| --- | --- |
| `state\` | Per-device snapshots (`device_<serial>.json`) and trash manifests (`trash_<serial>.json`) |
| `logs\` | Timestamped session logs with every adb/scrcpy call for troubleshooting |

## Safety Model

- **Snapshot before change.** Performance, battery, DNS, status-bar, volume,
  and package changes are recorded first so they can be undone.
- **Safe cleanup first.** "Clean Download clutter" moves matching files into
  `/sdcard/.ADB-Super-Tool/Trash/<batch>/` and writes a manifest; the last
  batch can be restored with one menu option.
- **Permanent deletion is separate and deliberate.** It shows preview counts,
  requires choosing a category, and asks you to type `DELETE` (case-sensitive).
- **Input validation.** Backup folder names are checked as safe Windows file
  names, package names must be valid Android package identifiers, and remote
  shell paths are single-quoted for the device shell.
- **No telemetry.** Nothing is uploaded anywhere; logs stay on your PC.

> [!WARNING]
> Private DNS (`one.one.one.one`) uses DNS-over-TLS. On networks that block
> DoT, internet access may stop until you reset it from **[8] Reset / Restore**.
> Debloating system packages can remove features you use; everything disabled
> by the tool can be re-enabled from the same menu.

## Backup Notes

- Media and documents are copied with `adb pull`, including files from
  `/sdcard/DCIM/Camera`, `Pictures`, `Movies`, `Music`, `Download`,
  `Documents`, `VoiceRecorder`, and related folders when present.
- Contacts, call log, and SMS are exported to readable text files through the
  Android content providers. Some manufacturers restrict these providers; in
  that case the exported file explains why it is empty and the rest of the
  backup continues.
- Re-running a backup into the same folder **merges** files without nesting
  folders such as `Camera\Camera`.
- Full **app data** backup (as with the deprecated `adb backup`) is not
  included, because modern Android versions and most vendors no longer support
  it reliably. Use the built-in Android cloud/local backup for app data.

## Requirements

- **Windows 10 or Windows 11** (64-bit)
- **Windows PowerShell 5.1** (built into Windows; PowerShell 7 is not required)
- **Android Platform Tools** (`adb`) — installed by `Setup.bat` or auto-detected
- **scrcpy** *(optional)* — required only for mirroring and screen recording
- An Android phone with **USB debugging** enabled for device features

## Testing

The repository ships with a dependency-free test runner and in-process fake
ADB/scrcpy scripts, so the full suite runs without a phone or downloads.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests\Run-Tests.ps1
```

Current status:

- **29 / 29 test groups pass** on Windows PowerShell 5.1.
- Syntax and ASCII-only checks cover every `.ps1` and `.bat` source file.
- Coverage includes: tool discovery and versions, device-line parsing and
  multi-device selection, unauthorized/offline handling, validators,
  per-device state, doctor report, all backup categories and merge behavior,
  tweaks apply/reset snapshots, Private DNS regression (`one.one.one.one`),
  status-bar merge/cleanup, volume + legacy fallback, DND, package
  disable/enable + `pm install-existing` fallback, debloat presets, split-APK
  extraction, app launch fallbacks, scrcpy argument builders, headless and
  mirror recording, screenshots, cache trimming, recoverable trash + restore,
  permanent-delete guards, and launcher smoke tests (`--version`, `--help`,
  unknown option, `--doctor`).
- Manual smoke tests were also run against real `adb 37.0.0` and
  `scrcpy 3.3.4`, including launching the interactive menu.

> **Device testing note:** No physical Android device was attached to the build
> environment, so hardware end-to-end flows (USB authorization, real media
> pulls, real screen mirroring) were validated against the fakes and real tool
> startup/doctor checks only. Please report device-specific issues on GitHub.

## Project Structure

```text
ADB-Super-Tool/
├─ ADB-Super-Tool.bat     Launcher (interactive menu + CLI options)
├─ Setup.bat              Double-click installer wrapper
├─ setup.ps1              Downloads platform-tools and scrcpy into tools\
├─ src\
│  ├─ AdbSuperTool.ps1    Entry point, argument parsing, main menu
│  ├─ Core.ps1            Discovery, ADB wrapper, devices, state, doctor
│  ├─ Ui.ps1              Console UI, input helpers, logging helpers
│  ├─ Device.ps1          Parsers, overview, reports, storage/process/Wi-Fi
│  ├─ Backup.ps1          Media pulls and contacts/call log/SMS export
│  ├─ Tweaks.ps1          Reversible performance, battery, DNS, UI tweaks
│  ├─ Apps.ps1            Package manager, debloat presets, APK, launch
│  ├─ Screen.ps1          scrcpy mirror/record and screenshots
│  └─ Storage.ps1         Cache trim, safe trash, permanent delete
├─ tests\
│  ├─ Run-Tests.ps1       Test runner (29 groups)
│  ├─ FakeAdb.ps1         In-process fake adb with state and logging
│  └─ FakeScrcpy.ps1      In-process fake scrcpy with state and logging
├─ README.md / README.ar.md
├─ CHANGELOG.md
└─ LICENSE
```

`tools\` is created by `Setup.bat` and is ignored by Git; binaries are never
committed.

## Troubleshooting

| Problem | What to do |
| --- | --- |
| `ADB: Not found` in Doctor | Run `Setup.bat`, or place `adb.exe` and its DLLs in the parent folder / `PATH`. |
| `unauthorized` device | Unlock the phone and tap **Allow** on the USB debugging prompt. If no prompt appears, revoke USB debugging authorizations in Developer options and reconnect. |
| `offline` device | Reconnect the USB cable, or run `adb kill-server` then `adb start-server` in a terminal. |
| Multiple devices | Press **[S]** in the menu, or choose a device when a feature asks. Every adb call uses the selected serial. |
| scrcpy missing | Mirroring and recording are disabled; run `Setup.bat` or use `--scrcpy <path>`. |
| No internal audio in recording | Internal audio requires Android 11+ and scrcpy 2.0+. Choose **Microphone** as a fallback. |
| Internet stops after enabling Private DNS | Your network blocks DNS-over-TLS. Open **[8] Reset / Restore → [3] Reset Private DNS**. |
| Arabic names look wrong in old consoles | Use Windows 10/11 with a TrueType console font (for example Cascadia Mono or Consolas); the tool switches console output to UTF-8. |
| Need details for a bug report | Attach the newest log from `%LOCALAPPDATA%\ADB-Super-Tool\logs\` (check it for personal data first). |

## Credits

- [Android Platform Tools](https://developer.android.com/tools/releases/platform-tools) by Google (Apache-2.0)
- [scrcpy](https://github.com/Genymobile/scrcpy) by Genymobile and contributors (Apache-2.0)

ADB Super Tool only downloads and invokes these tools; it is not affiliated
with Google or Genymobile.

## License

[MIT](LICENSE) © 2026 Ahmed_Al-Aroury_Factory

---

## ملخص بالعربية

**ADB Super Tool** أداة ويندوز مجانية ومفتوحة المصدر تجمع أشهر مهام `adb` و`scrcpy` في قائمة واحدة
واضحة، وهي إعادة كتابة كاملة لسكربتات BAT القديمة بطريقة آمنة ومنظمة.

- **التثبيت:** شغّل `Setup.bat` لتحميل Android Platform Tools وscrcpy رسميًا، أو استخدم `adb.exe` و`scrcpy.exe` الموجودين بجانب المجلد.
- **التشغيل:** انقر `ADB-Super-Tool.bat` ثم اختر من القائمة، أو استخدم `--doctor` للفحص و`--help` للمساعدة.
- **المزايا:** تشخيص الجهاز، نسخ احتياطي للصور والفيديو والصوت والملفات وجهات الاتصال والرسائل، تحسينات أداء وبطارية وDNS خاصة قابلة للتراجع، إدارة التطبيقات وإزالة تطبيقات النظام المزعجة (Debloat)، استخراج APK، تنظيف آمن للذاكرة، تسجيل الشاشة عبر scrcpy، ولقطات شاشة.
- **الأمان:** كل تعديل يُحفظ مع قيمته الأصلية ويمكن التراجع عنه من **[8] Reset / Restore**، وحذف الملفات الدائم منفصل ويتطلب كتابة `DELETE` يدويًا.
- **الاختبارات:** 29 مجموعة اختبار ناجحة بالكامل باستخدام ADB وscrcpy وهميين، مع اختبارات تشغيل حقيقية لأدوات ADB 37.0.0 وscrcpy 3.3.4 (لم يُوصَل هاتف فعلي أثناء البناء).

اقرأ الدليل العربي الكامل هنا: **[README.ar.md](README.ar.md)**
