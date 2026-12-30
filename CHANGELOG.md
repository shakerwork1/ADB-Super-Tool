# Changelog

All notable changes to **ADB Super Tool** are documented in this file.
The format follows [Keep a Changelog](https://keepachangelog.com/en/1.1.0/)
and the project uses [Semantic Versioning](https://semver.org/).

## [2.0.0] - 2026-12-30

First public release. Version 2.0.0 is a complete rewrite of the earlier
collection of overlapping batch scripts (`sphone.bat`, `phon cc.bat` and
`phone control.bat`) as one structured, testable PowerShell 5.1 application
with a thin `.bat` launcher.

### Added

- **Single entry point** (`ADB-Super-Tool.bat`) with a unified menu:
  Device & Diagnostics, Backup & Export, Performance & Battery, App Manager,
  Storage & Cleanup, Screen & Recording, Interface & Extras, Reset / Restore.
- **Command-line interface**: `--help`, `--version`, `--doctor`, `--no-clear`,
  `--adb <path>`, `--scrcpy <path>`, `--output <dir>`, `--data <dir>`.
- **Setup script** (`Setup.bat` / `setup.ps1`) that downloads Android Platform
  Tools from Google and the latest scrcpy Windows build from GitHub into
  `tools\`, skips already available tools, and runs `--doctor` afterwards.
  No third-party binaries are stored in the repository.
- **Smart tool discovery**: CLI option or environment variable, then `tools\`,
  the tool folder, its parent folder (for example an existing `platform-tools`
  directory), and finally `PATH`.
- **Environment check (`--doctor`)** reporting PowerShell, ADB, scrcpy, output
  folder writability, data folder, and connected devices (including
  unauthorized / offline / multiple device states).
- **Multi-device support**: `adb devices -l` is parsed properly and the user
  can choose the active device; every ADB call is scoped with `-s <serial>`.
- **Device & Diagnostics**: overview (model, Android version, battery, RAM,
  storage), full text report saved to `Reports\`, top-15 largest files,
  top memory/CPU processes, installed apps export, saved Wi-Fi networks
  (with a `dumpsys` fallback for newer Android releases).
- **Backup & Export**: photos, videos, audio, documents/Downloads, contacts,
  call log and SMS export through Android content providers, plus a
  "full backup" mode that writes `backup_info.txt`. Backups are merged safely
  when the destination already exists.
- **Reversible tweaks** with a per-device JSON snapshot in
  `%LOCALAPPDATA%\ADB-Super-Tool\state\`:
  - Speed: animation scales `0.5x`.
  - Battery: Wi-Fi scan-always off, 30 s screen timeout, mobile-data-always-on off.
  - Private DNS (DNS-over-TLS) set to Cloudflare `one.one.one.one` with a
    reset option.
  - Status bar icons hidden via `secure icon_blacklist`, merged with existing
    values and restored exactly (or cleaned selectively if no snapshot exists).
  - Music volume read/set/restore via `cmd media_session volume` with a
    fallback to the legacy `media volume` command on older Android versions.
  - Do Not Disturb toggle.
- **App Manager**: list/export packages, disable/enable packages with
  validation, re-enable fallback via `pm install-existing` when `pm enable`
  is rejected, Xiaomi/Redmi/POCO and Samsung debloat presets (only packages
  actually installed are touched), APK extraction including split APKs, and
  an app launcher for common shortcuts or any package name.
- **Storage & Cleanup**: app cache trimming, recoverable "Download clutter"
  cleanup (documents and APKs moved to `/sdcard/.ADB-Super-Tool/Trash/`
  with a per-device manifest, last-batch restore, and permanent trash
  emptying), plus an explicitly separated permanent-delete menu with preview
  counts and a typed `DELETE` confirmation.
- **Screen & Recording**: scrcpy mirroring, background recording (no mirror
  window) and mirror+record modes with optional device audio (Android 11+)
  or microphone, recordings saved to `Recordings\`, version-aware argument
  building, and a `screencap`-based screenshot tool saved to `Screenshots\`.
- **Test suite** (`tests\Run-Tests.ps1`): 29 self-contained test groups using
  in-process fake ADB and scrcpy executables, covering parsing, selection,
  backups, tweaks, rollback, debloat, APK extraction, scrcpy arguments,
  screenshots, trash/restore, permanent-delete safety, doctor checks, and
  launcher smoke tests.
- **Documentation** in English and Arabic, MIT license, `.gitignore` and
  `.gitattributes`.

### Changed

- Rewritten in modular PowerShell files under `src\` instead of a chain of
  fragile batch labels: `Core.ps1`, `Ui.ps1`, `Device.ps1`, `Backup.ps1`,
  `Tweaks.ps1`, `Apps.ps1`, `Screen.ps1`, `Storage.ps1`, `AdbSuperTool.ps1`.
- All file output now goes under a predictable, writable output root
  (default `Desktop\ADB-Super-Tool\{Backups,Reports,Exports,Recordings,Screenshots,APKs}`)
  instead of scattering files next to the scripts or on fixed drive paths.
- Backups use `adb pull` with proper `adb` directory semantics (pull into a
  fresh temporary path, then merge) so re-running a backup no longer nests
  `Camera\Camera`.
- Folder names entered by the user are validated as safe Windows file names
  and existing non-empty folders require confirmation before merging.
- Session logs are written to `%LOCALAPPDATA%\ADB-Super-Tool\logs\`.
- Console sources are ASCII-only with UTF-8 set for device output so Arabic
  contact/SMS names display correctly.

### Fixed

- **Hardcoded user paths** (`C:\Users\...\Desktop\platform-tools`, fixed output
  folders) replaced with auto-discovery, `%USERPROFILE%` / known folders, and
  CLI/environment overrides.
- **Missing device / authorization checks**: commands no longer run against a
  random or missing device; `unauthorized`, `offline`, and `no permissions`
  states are detected and explained.
- **Private DNS bug**: the old script wrote `1.1.1.1` as the Private DNS
  hostname, which Android rejects. It now uses the valid hostname
  `one.one.one.one` and validates the value in tests.
- **`am start -n <package>/.MainActivity` failures**: launching now uses
  `monkey -p <package> -c android.intent.category.LAUNCHER 1` first, then
  resolves the real launcher component with `cmd package resolve-activity`
  and falls back to `am start -n`.
- **Effective volume control**: writing `settings put system media_volume` was
  ineffective. Volume now uses `cmd media_session volume --stream 3 --get/--set`
  with a fallback to `media volume --stream 3 --show/--set` for older devices;
  out-of-range values are rejected.
- **Fake status bar keys**: `sysui_clock_position` / `sysui_battery_style` were
  not real settings. The tool now edits `secure icon_blacklist` correctly,
  preserving pre-existing icons and supporting clean restore.
- **APK path parsing**: `pm list packages -f` output is parsed from the last
  `=` and path components are validated, so split APKs are extracted with
  their real file names.
- **TXT reports and list exports** are written reliably as UTF-8 and include a
  timestamp, serial number, and counts.
- **`Test-ShellFailure` / ADB wrapper**: real exit codes are preserved, errors
  from `adb` are captured without terminating the script, and failed shell
  commands are detected by both exit code and common Android error text.
- **`--help` / `--version` / unknown-option handling** exits with predictable
  codes (`0` for help/version, `2` for bad options).

### Removed

- **Unsafe `pm uninstall com.xiaomi.joyose`**: Joyose is a system daemon on
  Xiaomi devices and removing it can break system features; it is never part
  of any debloat preset.
- **Unconfirmed destructive `rm -rf`**: downloads cleanup now moves files to a
  recoverable on-device trash with a manifest. Permanent deletion lives in a
  separate menu, shows preview counts, and requires typing `DELETE`.
- **`choice /c rmq /n /t 1 /d q` auto-quit bug** and other timeout prompts that
  could silently pick an option.
- **Invalid `screenrecord --time-limit 99999` / `--bugreport` usage**: screen
  recording is handled by scrcpy with validated durations and version checks.
- **Legacy `adb backup` flow** (deprecated by Google and unreliable on modern
  Android) replaced by direct media pulling and contact/SMS/call-log export.
- **Task Scheduler (`schtasks`) entries** that referenced a bare `adb` command
  from an arbitrary working directory.
- **Placebo / ineffective tweaks**: `background_process_limit`, GPU/MSAA
  forcing, and "Smart Stay" settings were removed.
- **Destructive filename and package injection**: unvalidated folder names
  (including `..\` traversal) and unvalidated package names are rejected;
  package names must be valid Android package identifiers and every remote
  path passed to `find`/`rm` is single-quoted for the device shell.
- `/bugreport`-style hidden options and leftover debug shortcuts.

### Security & Safety

- All local paths in adb calls are passed as argument arrays (no string-built
  `cmd.exe` command lines).
- Remote shell paths are quoted with single quotes and single-quote escaping.
- `Test-SafeFileName` rejects path separators, traversal, reserved Windows
  device names (`CON`, `NUL`, `COM1`, ...), trailing dots, and overly long
  names.
- `Test-PackageName` limits package arguments to `[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+`.
- Debloat and package disabling are tracked per device in the state file and
  can be reversed from **Reset / Restore**.
- ADB logs are stored locally with the device serial and command output for
  troubleshooting; no data is uploaded anywhere.

### Known Limitations

- Full device-to-device app-data backup is not provided because `adb backup`
  is deprecated and disabled by many vendors. Only media/files and
  contacts/call log/SMS are exported.
- Internal audio recording requires Android 11+ and scrcpy 2.0+; microphone
  recording availability depends on scrcpy version and device permissions.
- Some OEM ROMs restrict content providers (`call_log`, `sms`) or hide
  Wi-Fi configuration; the tool detects this and reports it clearly.
- Wireless ADB pairing is done by the user through `adb pair` / `adb connect`
  in the ADB command prompt option or a terminal; the menu only lists connected
  devices.
- The release was validated with automated fake-ADB/scrcpy tests and smoke
  tests against real ADB 37.0.0 and scrcpy 3.3.4; a physical Android device
  was not attached in the build environment.

[2.0.0]: https://github.com/shakerwork1/ADB-Super-Tool/releases/tag/v2.0.0
