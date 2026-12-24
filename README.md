<p align="center">
  <img src="./assets/hero.svg" width="100%" alt="Admin-Toolbox — Windows administration in one terminal. System, Network, Windows, NVIDIA and Power.">
</p>

<h1 align="center">Admin-Toolbox</h1>
<p align="center"><strong>Get to the settings that matter, without hunting through Windows.</strong></p>
<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#download-inspect-then-run">Manual setup</a> ·
  <a href="#whats-inside">Features</a> ·
  <a href="#safety-and-verification">Safety</a> ·
  <a href="#validation">Validation</a>
</p>

## Quick start

Open a normal (non-administrator) PowerShell console on Windows and paste:

```powershell
irm https://raw.githubusercontent.com/DanielP33/Admin-Toolbox/refs/heads/main/Admin-Toolbox.ps1 | iex
```

**Quick-launch warning:** This command downloads and immediately executes the current
script from `main`. Only use it if you trust the repository and have reviewed the
version you intend to run. The recommended [download-and-review method](#download-inspect-then-run)
lets you inspect a specific local copy before execution.

The toolbox still prompts before guarded maintenance actions and requests elevation
only when needed.

## At a glance

A focused, single-file PowerShell toolbox for day-to-day Windows administration.
Read system information, find common settings, diagnose connectivity and perform
selected maintenance tasks from one interactive menu. Start as a standard user;
the menu requests elevation only when an action needs it.

| Area | What it brings together |
|---|---|
| **System** | Hardware, Windows activation status, uptime, report export and built-in tools |
| **Network** | Public IP lookup, DNS cache flush, adapter-specific DNS settings |
| **Windows** | Bluetooth service, Explorer and wallpaper settings, shared shader-cache cleanup |
| **NVIDIA** | Supported DLSS indicator and image scaling controls |
| **Power** | View, import, activate and remove power plans |

### The toolbox in action

<p align="center">
  <img width="100%" alt="Original Admin-Toolbox interface showing the interactive PowerShell menu." src="https://github.com/user-attachments/assets/c1babef4-3a72-4e47-989b-2bfe0e3eeff6">
</p>

<sub>Existing project screenshot. Appearance and available features may vary by Windows build and hardware.</sub>

## Download, inspect, then run

Start in a normal (non-administrator) PowerShell console on Windows 10 or 11.
Use a release or commit you trust; this script can change network, registry,
service and power settings. For first-time use or a version you haven't reviewed,
download a local copy, inspect it and then run that copy.

**Option A — Git clone**

```powershell
git clone https://github.com/DanielP33/Admin-Toolbox.git
Set-Location Admin-Toolbox
git log -1 --oneline
notepad.exe .\Admin-Toolbox.ps1
Get-FileHash -LiteralPath .\Admin-Toolbox.ps1 -Algorithm SHA256
```

**Option B — Browser download (no Git required)**

1. Open a release or commit on GitHub and download `Admin-Toolbox.ps1`. For the
   latest development version, use the [script on GitHub](https://github.com/DanielP33/Admin-Toolbox/blob/main/Admin-Toolbox.ps1)
   and select **Download raw file**.
2. Open the saved file in a text editor. Check the source, commit/release and
   any published checksum before running it.

   ```powershell
   Get-FileHash -LiteralPath .\Admin-Toolbox.ps1 -Algorithm SHA256
   Get-AuthenticodeSignature -FilePath .\Admin-Toolbox.ps1
   ```

A checksum identifies the file; without an independently trusted expected hash
it does not authenticate the publisher. An unsigned script is not automatically
trusted.

After review, from the folder containing the script:

```powershell
.\Admin-Toolbox.ps1
```

### If PowerShell blocks the script

Check the effective policy without changing it:

```powershell
Get-ExecutionPolicy -List
```

Under `RemoteSigned`, a reviewed browser-downloaded file may have Windows'
Internet zone marker. If you have verified that specific file and trust it,
you can remove its marker with `Unblock-File -LiteralPath .\Admin-Toolbox.ps1`;
then run the local file. Do not unblock folders or unknown scripts.

If your personal machine has a restrictive local policy and you explicitly want
a temporary session for reviewed scripts, open a fresh PowerShell console, set
`Set-ExecutionPolicy -Scope Process -ExecutionPolicy RemoteSigned`, then repeat
the local run above. Close that console afterward; process scope is temporary.
This does not override higher-priority Group Policy. On managed systems, follow
the administrator's approved signing/execution policy instead of changing it.

The old `Allow-Scripts-Safely.bat` is a retired, read-only notice. It no longer
changes registry associations or sets persistent execution policies. If you ran
an older version, see [migration and safety](docs/SAFETY.md) before attempting
any rollback.

## What’s inside

### System information

- CPU, GPU, memory, motherboard, disk, and drive details
- Export the system report to `SystemSpecifications.txt` on your desktop
- Activation status, uptime, network details, operating system, and time zone on the main screen
- Shortcuts to common Windows tools, including Computer Management, Event Viewer, Task Scheduler, Task Manager, and Windows Update

CPU and GPU names use Intel blue, AMD red, and NVIDIA green in the report.

### Network tools

- View the public IP address
- Flush the DNS cache
- Change an adapter’s DNS servers using presets or custom addresses
- Open Network Adapters

### Windows tweaks

- Enable or disable the Bluetooth Support Service
- Export the current desktop wallpaper
- Change Windows wallpaper JPEG compression
- Clear saved PowerShell command history
- Switch between the Windows 11 and classic context menus
- Add or remove Spicetify and Sounds desktop context-menu entries
- View saved Wi-Fi profile passwords
- Clean shared DirectX, GPU-driver, and graphics-engine shader caches

The shader-cache cleaner does not list Steam’s per-game cache folders. Cleared shader caches are rebuilt by games or drivers when needed.

### NVIDIA tools

- Toggle the DLSS indicator on supported RTX cards
- Switch NVIDIA Image Scaling modes
- Open [NvidiaProfileInspector Revamped](https://github.com/xHybred/NvidiaProfileInspectorRevamped/releases)

### Power plans

- View, import, activate, and remove power plans
- Import a `.pow` file
- Includes Windows and community plans, with FrameSync’s plan listed under Community

Power-plan results vary by computer. Test a plan and switch back if it does not suit your system.

## How it runs

- The main session does not need administrator rights. Actions that require elevation request it when needed.
- System specifications are collected in the background at startup and reused when opened.
- The main screen avoids repeatedly querying slow system information while it redraws.

## Safety and verification

- Selected network, driver, service, power-plan and registry changes, as well
  as cache/history deletion, require an explicit yes before modifying state.
  Administrator rights, if needed, are requested only for the selected action.
- Changes can still affect your machine. Read the prompt and record existing
  settings or export a backup before applying changes. A successful change is
  logged under `%LOCALAPPDATA%\SystemToolbox\ChangeLog.txt`; this is not a
  transactional rollback mechanism.
- Avoid exposing system reports, menu screenshots or saved network credentials.
  The public IP lookup contacts an external service. No real device settings or
  credentials are needed to run the static checks.

See [safety, rollback and migration](docs/SAFETY.md) and [contributing and validation](CONTRIBUTING.md)
for test instructions and remaining limitations.

## Validation

| Layer | What is checked |
|---|---|
| Syntax | Windows PowerShell 5.1 and PowerShell 7 parse the runtime and tests |
| Static safeguards | Confirmation calls, read-only legacy helper and local-run documentation |
| Simulated behavior | Selected network, service, driver and power actions run only as isolated function definitions with test doubles; tests cover cancellation and authorized dispatch |
| Extended regressions | 25 main-menu routes, menu/cancel behavior, numeric range overflow, DNS literal validation, formatting, and simulated elevation errors on PowerShell 5.1 and 7 |
| Analyzer | PSScriptAnalyzer reports advisory findings by rule and severity against the existing runtime |
| Device behavior | A disposable Windows VM and relevant hardware are still needed to verify real UAC, driver, registry and service operations |

[Review CI runs](https://github.com/DanielP33/Admin-Toolbox/actions) and
[run the checks locally](CONTRIBUTING.md). The automated tests are not a guarantee
that every operation works on every Windows configuration and do not touch real
registry settings, services, networks or credentials.

## Requirements

| Requirement | Details |
|---|---|
| Operating system | Windows 10 or Windows 11 |
| PowerShell | Windows PowerShell 5.1 or later |
| NVIDIA options | NVIDIA GPU; DLSS indicator requires a supported RTX card |

## Credits

Made by **Daniel P.** Free to use, modify, and distribute with attribution. If you build on it, a mention is appreciated.

