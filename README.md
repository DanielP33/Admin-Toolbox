<p align="center">
  <img src="./assets/hero.svg" width="100%" alt="Admin-Toolbox — Windows administration in one terminal. System, Network, Windows, NVIDIA and Power.">
</p>

<h1 align="center">Admin-Toolbox</h1>
<p align="center"><strong>Get to the settings that matter, without hunting through Windows.</strong></p>
<p align="center">
  <a href="#quick-start">Quick start</a> ·
  <a href="#whats-inside">Features</a> ·
  <a href="#safety-and-operation">Safety</a>
</p>

## Quick start

Open a normal (non-administrator) PowerShell console on Windows and paste:

```powershell
irm https://raw.githubusercontent.com/DanielP33/Admin-Toolbox/refs/heads/main/Admin-Toolbox.ps1 | iex
```

This command downloads and immediately executes the current
script from `main`.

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

## Safety and operation

- Selected network, driver, service, power-plan and registry changes, as well
  as cache/history deletion, require an explicit yes before modifying state.
  Administrator rights, if needed, are requested only for the selected action.
- Successful guarded changes are logged in `%LOCALAPPDATA%\SystemToolbox\ChangeLog.txt`.
  Record or back up existing settings when rollback is needed.
- Avoid exposing system reports, menu screenshots or saved network credentials.
  The public IP lookup contacts an external service.

The retired `Allow-Scripts-Safely.bat` no longer changes execution policies or
registry associations.

See [safety, rollback and migration](docs/SAFETY.md) for operational guidance.

## Requirements

| Requirement | Details |
|---|---|
| Operating system | Windows 10 or Windows 11 |
| PowerShell | Windows PowerShell 5.1 or later |
| NVIDIA options | NVIDIA GPU; DLSS indicator requires a supported RTX card |

## Credits

Made by **Daniel P.** Free to use, modify, and distribute with attribution. If you build on it, a mention is appreciated.

