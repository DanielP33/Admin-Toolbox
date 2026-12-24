# Safety and rollback

Admin-Toolbox is an interactive Windows administration utility, not a fully
transactional configuration manager. Review the [source](../Admin-Toolbox.ps1)
before launching from a standard user console. Use it only on a device you administer. The menus
request elevation where required; this is not a substitute for review or backups.

## Before changing anything

- Record the original setting, especially on managed devices, before selecting
  an action. Prefer a disposable Windows VM snapshot for testing.
- Read prompts: `y` or `yes` confirms selected changes; Enter, `n`, or any
  other input cancels. Some read-only operations and explicitly selected
  low-risk actions run immediately.
- The in-app change log contains operation descriptions; it is not an undo
  log. Do not post it or system reports if they include local identifiers.
- Do not run Admin-Toolbox as administrator by default. Some settings are
  device-wide and cannot be tested safely on a production or domain workstation.

## Practical rollback reference

| Area | Important consequence | Before and after |
|---|---|---|
| DNS | A public resolver can break internal names or VPN/domain connectivity. | Record the adapter's configured DNS values before changing them. Restore the exact previous custom values, or choose Automatic (DHCP) only if it was previously automatic. |
| Bluetooth | Disabling the service may disconnect input devices. | Record the service startup type and state. Re-enable from the menu if appropriate; use Services to restore the previous exact startup type/state. |
| Power plans | Activating/importing can change performance, thermal behavior or battery use. Removing a plan deletes it. | Export a valuable plan using Windows' built-in power plan export and record the active plan. Switch back to the original plan; re-import the export if necessary. Balanced and High performance are protected in the toolbox. |
| Wallpaper / Explorer menus | Registry defaults or custom overrides may change; Explorer restarts can interrupt open windows. | Record/export the affected user's registry keys and confirm the restart. The restart targets the current Windows sign-in session. Use the menu's restore option or restore your own backup when appropriate. |
| NVIDIA driver options | Registry writes are system-wide; supported values vary by driver. | Record existing values. Restore them through the driver or Windows settings. A menu change cannot guarantee support on every driver. |
| Desktop context menu | Installing an entry replaces existing toolbox entries; the Sounds action can remove an older AudioOutputSwitcher entry. | Export affected keys first if you customized them. A remove action is not a restore of arbitrary previous custom entries. |
| Shader caches | Deleted cache contents are not recovered by the toolbox; games may stutter while rebuilding. | Close games first. Review size and folder count. Reparse-point folders/files are skipped, not traversed or intentionally deleted. The check is conservative, not a guarantee against concurrent filesystem changes. |
| PowerShell history | History deletion is irreversible without a backup. | Back up history privately if needed. Do not assume it can be restored by the toolbox. |

The old UI includes other shortcuts and sensitive output. Review settings before
using them; never share saved network credentials, full system reports or
screenshots containing private machine details. Viewing the public IP contacts
api.ipify.org.

## Migration from the legacy batch helper

Older versions of `Allow-Scripts-Safely.bat` could set `Unrestricted` at
CurrentUser and LocalMachine scopes, alter PowerShell file associations and
unblock files recursively. The retired helper now only prints a notice.
No original policy values or associations were captured by the old helper, so
automatically guessing a rollback could break a legitimate configuration.

Run `Get-ExecutionPolicy -List` to see current policy scopes. If you previously
used the old helper and believe the settings were changed unexpectedly, compare
against your recorded original configuration or ask the device administrator.
Do not reset managed policies or file associations indiscriminately. Removed
zone markers cannot reliably be reconstructed; verify previously unblocked files
before using them.

## What's not verified

Static syntax and structure checks do not prove that the Windows interface,
UAC behavior, driver capabilities or all registry and service operations work
on your system. No static test launches the toolbox. The isolated confirmation harness tests only selected function definitions using mocked dependencies; it never runs the toolbox startup or changes the host. Test state-changing scenarios in a disposable Windows VM before release. See
[contributing](../CONTRIBUTING.md).
