# Contributing

Admin-Toolbox targets Windows PowerShell 5.1 or later on Windows 10/11. Keep
the single-file runtime and existing one-key menu intact when making focused
changes. Use a standard-user console and check that elevation is requested only
after an explicit selection.

## Non-mutating checks

From the checkout root, in Windows PowerShell 5.1 or PowerShell 7:

```powershell
.\tests\Test-Static.ps1
.\tests\Test-GuardedActions.ps1
.\tests\Test-Regression.ps1
```

The first check uses PowerShell's parser to validate syntax and checks the structure of
selected confirmations and the retired batch helper. It does **not** run or
dot-source Admin-Toolbox, import power plans, change policy, or execute menu
actions.

The second check parses the source and imports only seven reviewed function
definitions into a test harness. It replaces system reads and elevation/mutation
boundaries with in-memory test doubles, then tests six guarded actions against
eight possible confirmation responses. It verifies cancellation and requested
dispatch, not actual network configuration, registry edits, driver support,
power-plan changes or Windows UI behavior. A command allowlist rejects unexpected
dependencies before the selected definitions are loaded.

The extended regression harness imports only selected function definitions
and intercepts system/process/network actions with fixtures. It covers
all 25 main-menu routes, submenu invalid/quit/return behavior, range parsing
(including overflow), DNS literals and custom DNS cancellation/errors,
formatting and known hashing, and elevation wrapper success/nonzero/UAC
cancellation/exception outcomes. It does not launch real apps, query device
settings, or exercise the toolbox startup or hardware behavior.

Optional static analysis with PSScriptAnalyzer (pin the same version used by CI):

```powershell
Install-Module PSScriptAnalyzer -RequiredVersion 1.24.0 -Scope CurrentUser -Repository PSGallery
.\tests\Test-Static.ps1 -Analyze
```

Review the analyzer results before approving a change. The existing script is
large and predates linting, so analyzer findings are advisory at first;
syntax failures and the targeted structural regression checks are gating.
Static checks do not test Windows device behavior.

## Windows VM smoke test before a release

Use a disposable Windows 10 or Windows 11 VM and a snapshot. Do not use a
work machine or real account data.

1. Launch the reviewed script from a normal console. Confirm that the menu
   opens, read-only system information is usable, and quitting closes it.
2. Exercise a DNS change prompt, then press Enter or type `n`; verify the
   adapter settings did not change.
3. Exercise a reversible change in the VM with `yes`, verify the result and
   restore the original state. Repeat with the relevant original settings
   before testing other mutation groups.
4. Cancel a cache cleanup/history deletion or power plan removal; verify that
   nothing was deleted. Test cache cleanup only with disposable data and
   test the documented link skip behavior in the isolated VM.
5. Where elevation is necessary, verify no action occurs when the UAC prompt
   is declined. Restore the snapshot afterward.

Do not claim a hardware-specific feature works unless it has been tested on
appropriate hardware. Do not use real credentials in tests, screenshots or
logs.

## Release checklist

- Run the static checks, review analyzer findings, and record actual results
  and any Windows VM scenarios not tested.
- Update [CHANGELOG.md](CHANGELOG.md) and verify download/inspection guidance.
- Review security-sensitive changes, third-party attributions, and the project's
  licensing decision with the maintainer; this PR does not assign a license.
- After approval, create an appropriately named Git tag/release from the reviewed
  commit. Attach the exact script and a SHA-256 checksum generated for that file.
  A checksum is an integrity aid; a signature or independently trusted reference
  is stronger. Do not claim a signature or validation that was not performed.
