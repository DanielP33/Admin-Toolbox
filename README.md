# Admin-Toolbox

> One terminal. One keypress. No hunting.

Admin-Toolbox brings common Windows information, settings, and maintenance actions into a PowerShell menu. It is built for quick access: start it, choose a number, and return to the menu when you are done.

## Quick run

Open PowerShell and run:

```powershell
irm https://raw.githubusercontent.com/DanielP33/Admin-Toolbox/refs/heads/main/Admin-Toolbox.ps1 | iex
```

You can also download `Admin-Toolbox.ps1` and run it locally. The script requires Windows PowerShell 5.1 or later.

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

- Enable or disable Bluetooth discovery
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

## Requirements

| Requirement | Details |
|---|---|
| Operating system | Windows 10 or Windows 11 |
| PowerShell | Windows PowerShell 5.1 or later |
| NVIDIA options | NVIDIA GPU; DLSS indicator requires a supported RTX card |

## Screenshot

<img width="1101" height="617" alt="image" src="https://github.com/user-attachments/assets/c1babef4-3a72-4e47-989b-2bfe0e3eeff6" />


## Credits

Made by **Daniel P.** Free to use, modify, and distribute with attribution. If you build on it, a mention is appreciated.

