#Requires -Version 5.1

$host.UI.RawUI.BackgroundColor = 'Black'
$ProgressPreference = 'SilentlyContinue'   # progress rendering slows cmdlets down for no benefit here

$script:PrefetchSpecs = $true

$script:IsAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

$script:Pool = $null
$script:Jobs = @{}
$script:BgData = @{}
$script:PsExe = $null
$script:ActivationStatus = 'Checking...'
$script:GpuCache = $null
$script:GpuDriverCache = $null
$script:SystemSpecsCache = $null
$script:CoreIsoUrlFile = $null
$script:ChangeLogPath = Join-Path $env:LOCALAPPDATA 'SystemToolbox\ChangeLog.txt'

### Change log ###
function Write-ToolChange {
    param([Parameter(Mandatory=$true)][string]$Change)
    try {
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($script:ChangeLogPath))
        $line = '{0} | {1}{2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss'), $Change, [Environment]::NewLine
        [IO.File]::AppendAllText($script:ChangeLogPath, $line)
    } catch {
        Write-Verbose "Could not write toolbox change log: $_"
    }
}

### Elevation ###
function Invoke-Elevated {
    param(
        [Parameter(Mandatory=$true)][string]$File,
        [Parameter(Mandatory=$true)][string]$Arguments,
        [Parameter(Mandatory=$true)][string]$Change
    )
    try {
        $splat = @{ FilePath = $File; ArgumentList = $Arguments; WindowStyle = 'Hidden'; Wait = $true; PassThru = $true }
        if (-not $script:IsAdmin) { $splat.Verb = 'RunAs' }
        $process = Start-Process @splat
        if ($process.ExitCode -ne 0) { throw "The operation failed (exit code $($process.ExitCode))." }
        Write-ToolChange $Change
        return $true
    } catch {
        Write-Host "The requested change could not be completed: $_" -ForegroundColor Red
        Start-Sleep -Milliseconds 1500   # the menu's Clear-Host would wipe this instantly
        return $false
    }
}

function Invoke-AdminMutation {
    param([Parameter(Mandatory=$true)][string]$ScriptText, [Parameter(Mandatory=$true)][string]$Change)
    if ($script:IsAdmin) {
        try {
            $ErrorActionPreference = 'Stop'
            & ([scriptblock]::Create($ScriptText)) | Out-Null
            Write-ToolChange $Change
            return $true
        } catch {
            Write-Host "The requested change could not be completed: $_" -ForegroundColor Red
            Start-Sleep -Milliseconds 1500
            return $false
        }
    }
    $wrappedScript = @"
`$ErrorActionPreference = 'Stop'
try {
$ScriptText
    exit 0
} catch {
    exit 1
}
"@
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($wrappedScript))
    if (-not $script:PsExe) { $script:PsExe = [Diagnostics.Process]::GetCurrentProcess().MainModule.FileName }
    return (Invoke-Elevated -File $script:PsExe -Arguments "-NoProfile -NonInteractive -EncodedCommand $encoded" -Change $Change)
}

# I didn't know how to credit myself without being invasive, so I used the loading
# screen it's the one moment the user is just waiting anyway.
function Start-Loading {
    Clear-Host
    Write-Host "Loading, please wait..." -ForegroundColor Yellow
    Write-Host "By Daniel P. ~ Updated 2026" -ForegroundColor Green
}

### Background jobs ###
function Start-BgJob {
    param([Parameter(Mandatory=$true)][string]$Name, [Parameter(Mandatory=$true)][scriptblock]$Work)
    if (-not $script:Pool) { return }
    try {
        $ps = [PowerShell]::Create()
        $ps.RunspacePool = $script:Pool
        [void]$ps.AddScript($Work.ToString())
        $script:Jobs[$Name] = [pscustomobject]@{ PS = $ps; Handle = $ps.BeginInvoke() }
    } catch { }
}

function Update-BgJob {
    param([Parameter(Mandatory=$true)][string]$Name, [switch]$Wait)
    $job = $script:Jobs[$Name]
    if (-not $job) { return $null }
    if (-not $job.Handle.IsCompleted) {
        if (-not $Wait) { return $false }
        [void]$job.Handle.AsyncWaitHandle.WaitOne()
    }
    try { $script:BgData[$Name] = @($job.PS.EndInvoke($job.Handle)) } catch { $script:BgData[$Name] = @() }
    $job.PS.Dispose()
    $script:Jobs.Remove($Name)
    return $true
}

$script:ActivationQuery = {
    try {
        $filter = "ApplicationID='55c92734-d682-4d71-983e-d6ec3f16059f' AND PartialProductKey IS NOT NULL AND Name LIKE 'Windows%'"
        $hasWindowsLicense = $false
        $hasGracePeriod = $false
        foreach ($license in (Get-CimInstance -ClassName SoftwareLicensingProduct -Filter $filter -Property LicenseStatus)) {
            $hasWindowsLicense = $true
            if ($license.LicenseStatus -eq 1) { return 'Activated' }
            if ($license.LicenseStatus -in 2, 3, 4, 6) { $hasGracePeriod = $true }
        }
        if (-not $hasWindowsLicense) { return 'Unknown' }
        if ($hasGracePeriod) { return 'Grace period' }
        return 'Not activated'
    } catch {
        return 'Unknown'
    }
}

function Update-ActivationStatus {
    if ((Update-BgJob -Name 'Activation') -ne $true) { return $false }
    $value = @($script:BgData['Activation'])[0]
    $script:ActivationStatus = if ($value) { [string]$value } else { 'Unknown' }
    return $true
}

$script:SpecsQuery = {
    $specs = New-Object 'System.Collections.Generic.List[object]'
    try {
        $specs.Add([pscustomobject]@{ Kind = 'Text'; Text = '==== System Specifications ====' })

        $board = Get-CimInstance -ClassName Win32_BaseBoard -Property Product | Select-Object -First 1
        $specs.Add([pscustomobject]@{ Kind = 'Field'; Label = 'Motherboard: '; Value = $board.Product })

        $cpu = Get-CimInstance -ClassName Win32_Processor -Property Name, NumberOfCores, NumberOfLogicalProcessors | Select-Object -First 1
        $specs.Add([pscustomobject]@{
            Kind    = 'Cpu'
            Label   = 'CPU: '
            Name    = $cpu.Name.Trim()
            Cores   = $cpu.NumberOfCores
            Threads = $cpu.NumberOfLogicalProcessors
        })

        $ddrNames = @{ 20 = 'DDR'; 21 = 'DDR2'; 24 = 'DDR3'; 26 = 'DDR4'; 27 = 'LPDDR'; 28 = 'LPDDR2'; 29 = 'LPDDR3'; 30 = 'LPDDR4'; 34 = 'DDR5'; 35 = 'LPDDR5' }
        $mem = @(Get-CimInstance -ClassName Win32_PhysicalMemory -Property Capacity, ConfiguredClockSpeed, FormFactor, SMBIOSMemoryType, MemoryType, TypeDetail)
        $ramGB = [math]::Round(($mem | Measure-Object -Property Capacity -Sum).Sum / 1GB, 2)
        $ramTypes = foreach ($stick in $mem) {
            $moduleType = if ([int]$stick.FormFactor -eq 12) { 'SODIMM' }
                          elseif (([int]$stick.TypeDetail -band 0x2000) -ne 0) { 'RDIMM' }
                          elseif (([int]$stick.TypeDetail -band 0x4000) -ne 0) { 'UDIMM' }
                          elseif ([int]$stick.FormFactor -eq 8) { 'DIMM' }
                          else { $null }
            $ddrType = $ddrNames[[int]$stick.SMBIOSMemoryType]
            if (-not $ddrType) { $ddrType = $ddrNames[[int]$stick.MemoryType] }
            (@($moduleType, $ddrType) -ne $null) -join ' '
        }
        $ramTypeSummary = @($ramTypes | Where-Object { $_ } | Select-Object -Unique) -join ', '
        $configuredSpeeds = @($mem | ForEach-Object { if ($_.ConfiguredClockSpeed) { [int]$_.ConfiguredClockSpeed } } | Select-Object -Unique)
        $configuredSpeedText = if ($configuredSpeeds.Count -eq 1) { "$($configuredSpeeds[0])MHz" }
                               elseif ($configuredSpeeds.Count -gt 1) { "$($configuredSpeeds -join '/')MHz" }
                               else { 'Unknown speed' }
        $ramDescription = "$ramGB GB ($($mem.Count) sticks | $configuredSpeedText"
        if ($ramTypeSummary) { $ramDescription += " | $ramTypeSummary" }
        $ramDescription += ')'
        $specs.Add([pscustomobject]@{ Kind = 'Field'; Label = 'RAM: '; Value = $ramDescription })

        $cards = @(Get-CimInstance -ClassName Win32_VideoController -Property Name, DriverVersion)
        $pick = $cards | Where-Object { $_.Name -match 'NVIDIA' } | Select-Object -First 1
        if (-not $pick) { $pick = $cards | Where-Object { $_.Name -match 'AMD|Radeon' } | Select-Object -First 1 }
        if (-not $pick) { $pick = $cards | Where-Object { $_.Name -match 'Intel' } | Select-Object -First 1 }
        if (-not $pick) { $pick = $cards | Select-Object -First 1 }
        $gpuName = if ($pick) { $pick.Name } else { 'Not Found' }
        $gpuDriver = if ($pick -and $pick.DriverVersion) { $pick.DriverVersion } else { 'Unknown' }
        $specs.Add([pscustomobject]@{ Kind = 'Gpu'; Label = 'GPU: '; Value = $gpuName })
        $specs.Add([pscustomobject]@{ Kind = 'Field'; Label = 'GPU Driver: '; Value = $gpuDriver })

        $specs.Add([pscustomobject]@{ Kind = 'Text'; Text = 'Disk Info:' })
        $driveToDisk = @{}
        try {
            foreach ($link in @(Get-CimInstance -ClassName Win32_LogicalDiskToPartition -ErrorAction Stop)) {
                $letter = [string]$link.Dependent.DeviceID
                $partition = [string]$link.Antecedent.DeviceID
                if (-not $letter -or $partition -notmatch 'Disk #(\d+)') { continue }
                $number = [int]$Matches[1]
                if (-not $driveToDisk.ContainsKey($letter)) { $driveToDisk[$letter] = New-Object 'System.Collections.Generic.List[int]' }
                if (-not $driveToDisk[$letter].Contains($number)) { $driveToDisk[$letter].Add($number) }
            }
        } catch { }
        $volumes = Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' -Property DeviceID, Size, FreeSpace | Sort-Object DeviceID
        foreach ($v in $volumes) {
            $diskIdentity = if ($driveToDisk.ContainsKey($v.DeviceID)) { " (Disk $($driveToDisk[$v.DeviceID] -join ', '))" } else { ' (Physical disk unknown)' }
            $specs.Add([pscustomobject]@{
                Kind  = 'Drive'
                Label = "Drive $($v.DeviceID)$diskIdentity | Total: "
                Total = ("{0:N2} GB" -f ($v.Size / 1GB))
                Used  = ("{0:N2} GB" -f (($v.Size - $v.FreeSpace) / 1GB))
                Free  = ("{0:N2} GB" -f ($v.FreeSpace / 1GB))
            })
        }

        try {
            $healthNames = @{ 0 = 'Healthy'; 1 = 'Warning'; 2 = 'Unhealthy'; 5 = 'Unknown' }
            $opNames = @{ 0 = 'Unknown'; 1 = 'Other'; 2 = 'OK'; 3 = 'Degraded'; 4 = 'Stressed'; 5 = 'Predictive Failure'; 6 = 'Error'; 7 = 'Non-Recoverable Error'
                          8 = 'Starting'; 9 = 'Stopping'; 10 = 'Stopped'; 11 = 'In Service'; 12 = 'No Contact'; 13 = 'Lost Communication'; 14 = 'Aborted'
                          15 = 'Dormant'; 16 = 'Supporting Entity in Error'; 17 = 'Completed' }
            $disks = @(Get-CimInstance -Namespace 'root\Microsoft\Windows\Storage' -ClassName MSFT_PhysicalDisk `
                -Property DeviceId, FriendlyName, SerialNumber, UniqueId, HealthStatus, OperationalStatus -ErrorAction Stop |
                Sort-Object { [int]$_.DeviceId })
            foreach ($d in $disks) {
                $serial = if ($d.SerialNumber) { ([string]$d.SerialNumber).Trim() } elseif ($d.UniqueId) { [string]$d.UniqueId } else { 'ID unavailable' }
                $health = if ($healthNames.ContainsKey([int]$d.HealthStatus)) { $healthNames[[int]$d.HealthStatus] } else { "Status $($d.HealthStatus)" }
                $operational = @($d.OperationalStatus | ForEach-Object { if ($opNames.ContainsKey([int]$_)) { $opNames[[int]$_] } else { "Status $_" } }) -join ', '
                $specs.Add([pscustomobject]@{
                    Kind  = 'Field'
                    Label = "Disk $($d.DeviceId) Health: "
                    Value = "$($d.FriendlyName) | S/N: $serial | $health | $operational"
                })
            }
            if (-not $disks.Count) {
                $specs.Add([pscustomobject]@{ Kind = 'Field'; Label = 'Disk Health: '; Value = 'Not reported by this system' })
            }
        } catch {
            $specs.Add([pscustomobject]@{ Kind = 'Field'; Label = 'Disk Health: '; Value = 'Not available' })
        }

        $specs.Add([pscustomobject]@{ Kind = 'Text'; Text = '==============================' })
    } catch { }
    $specs
}

function Get-ActiveNics {
    foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.OperationalStatus -ne 'Up') { continue }
        $type = $nic.NetworkInterfaceType.ToString()
        if ($type -notin 'Ethernet', 'GigabitEthernet', 'FastEthernet', 'Wireless80211') { continue }
        if ($nic.Name -match '^(VMware|VirtualBox|vEthernet|Loopback)') { continue }
        $props = $nic.GetIPProperties()
        $ipv4 = $null
        foreach ($unicast in $props.UnicastAddresses) {
            if ($unicast.Address.AddressFamily -eq 'InterNetwork' -and $unicast.Address.ToString() -notlike '169.*') {
                $ipv4 = $unicast.Address.ToString()
                break
            }
        }
        if (-not $ipv4) { continue }
        [pscustomobject]@{
            Nic         = $nic
            Name        = $nic.Name
            Description = $nic.Description
            IP          = $ipv4
            HasGateway  = ($props.GatewayAddresses.Count -gt 0)
            IsWired     = ($type -ne 'Wireless80211')
        }
    }
}

function Get-PrimaryNic {
    $best = $null
    foreach ($candidate in (Get-ActiveNics)) {
        if (-not $best -or
            ($candidate.HasGateway -and -not $best.HasGateway) -or
            ($candidate.HasGateway -eq $best.HasGateway -and $candidate.IsWired -and -not $best.IsWired)) {
            $best = $candidate
        }
    }
    return $best
}

function Get-PrimaryIPv4 {
    $nic = Get-PrimaryNic
    if ($nic) { return $nic.IP }
    return 'No IP'
}

### Shared helpers ###
function Restart-Explorer {
    # Never restart Explorer in other sign-in sessions, including on an elevated host.
    $sessionId = [Diagnostics.Process]::GetCurrentProcess().SessionId
    $old = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sessionId } | ForEach-Object { $_.Id })
    if ($old.Count) { Stop-Process -Id $old -Force -ErrorAction SilentlyContinue }
    $deadline = [DateTime]::UtcNow.AddSeconds(5)
    while ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 150
        $new = @(Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $sessionId -and $old -notcontains $_.Id })
        if ($new.Count) { return }
    }
    Start-Process explorer.exe
}

function Confirm-ToolboxChange {
    param([Parameter(Mandatory=$true)][string]$Message)
    # Enter, a typo, or any response other than y/yes cancels the change.
    return ((Read-Host "$Message [y/N]") -match '^\s*(y|yes)\s*$')
}

function Test-QuitChoice {
    param([string]$Text)
    return ($Text.Trim() -match '^(q|quit)$')
}

function Show-Notice {
    param([string]$Title, [string]$Message, [ConsoleColor]$Color = 'White', [int]$Milliseconds = 0)
    Clear-Host
    Write-Host $Title -ForegroundColor Cyan
    Write-Host ''
    Write-Host $Message -ForegroundColor $Color
    if ($Milliseconds -gt 0) { Start-Sleep -Milliseconds $Milliseconds }
    else { Write-Host ''; Read-Host 'Press Enter to return' | Out-Null }
}

function Write-Batches {
    param($Batches)
    foreach ($batch in $Batches) {
        if ($batch.NoNewline) { Write-Host $batch.Text -ForegroundColor $batch.Color -NoNewline }
        else { Write-Host $batch.Text -ForegroundColor $batch.Color }
    }
}

function Read-MenuChoice {
    param([string]$Prompt = 'Select an option', [scriptblock]$Poll, [scriptblock]$Redraw)
    try {
        $buffer = New-Object System.Text.StringBuilder
        [void][Console]::KeyAvailable
        Write-Host -NoNewline "${Prompt}: "
        while ($true) {
            if (-not [Console]::KeyAvailable) {
                $state = if ($Poll) { & $Poll } else { $null }
                if ($state -eq $true -and $Redraw) {
                    & $Redraw
                    Write-Host -NoNewline ("${Prompt}: " + $buffer.ToString())
                }
                if ($null -ne $state) { Start-Sleep -Milliseconds 40; continue }
            }
            $key = [Console]::ReadKey($true)
            if ($key.Key -eq 'Enter') { Write-Host ''; return $buffer.ToString().Trim() }
            if ($key.Key -eq 'Backspace') {
                if ($buffer.Length -gt 0) { [void]$buffer.Remove($buffer.Length - 1, 1); [Console]::Write("`b `b") }
            } elseif ($key.KeyChar -ge ' ') {
                [void]$buffer.Append($key.KeyChar)
                [Console]::Write($key.KeyChar)
            }
        }
    } catch {
        return (Read-Host $Prompt).Trim()
    }
}

### Main Menu ###
function Write-MainMenuScreen {
    Clear-Host
    Write-Batches $script:MenuHead
    $statusColor = switch ($script:ActivationStatus) {
        'Activated'   { 'Green' }
        'Checking...' { 'Yellow' }
        default       { 'Red' }
    }
    Write-Host $script:OsPrefix -NoNewline -ForegroundColor Blue
    Write-Host $script:ActivationStatus -ForegroundColor $statusColor
    Write-Host $script:TimezoneLine -ForegroundColor DarkRed
    $uptime = (Get-Date) - $script:LastBoot
    Write-Host ("Uptime: {0}d {1}h {2}m" -f $uptime.Days, $uptime.Hours, $uptime.Minutes) -ForegroundColor Cyan
    Write-Host ''
    Write-Batches $script:MenuBody
    Write-Host ''
}

function Show-MainMenu {
    $items = @(
        @{ Key='1';  Label='View System Specifications'; Column='System'; Group='System'; Action={ Show-SystemSpecifications } },
        @{ Key='2';  Label='View Activation Settings'; Column='System'; Group='System'; Action={ Start-Process 'ms-settings:activation' } },
        @{ Key='3';  Label='Computer Name Settings'; Column='System'; Group='System'; Action={ Start-Process 'SystemPropertiesComputerName.exe' } },
        @{ Key='4';  Label='Date & Time Settings'; Column='System'; Group='System'; Action={ Start-Process 'ms-settings:dateandtime' } },
        @{ Key='5';  Label='Core Isolation [W11]'; Column='System'; Group='System'; Action={ CreateAndOpenCoreIsolationURL } },
        @{ Key='6';  Label='Computer Management'; Column='System'; Group='System'; Action={ Start-Process 'compmgmt.msc' } },
        @{ Key='7';  Label='Network Adapters'; Column='System'; Group='System'; Action={ Start-Process 'ncpa.cpl' } },
        @{ Key='8';  Label='Energy Settings'; Column='System'; Group='System'; Action={ Show-EnergyMenu } },
        @{ Key='9';  Label='Task Scheduler'; Column='System'; Group='System'; Action={ Start-Process 'taskschd.msc' } },
        @{ Key='10'; Label='Mouse Settings'; Column='System'; Group='System'; Action={ Start-Process 'control.exe' -ArgumentList 'main.cpl,,2' } },
        @{ Key='11'; Label='Event Viewer'; Column='System'; Group='System'; Action={ Start-Process 'eventvwr.msc' } },
        @{ Key='12'; Label='Windows Update'; Column='System'; Group='System'; Action={ Start-Process 'ms-settings:windowsupdate' } },
        @{ Key='13'; Label='Task Manager'; Column='System'; Group='System'; Action={ Start-Process 'taskmgr.exe' } },
        @{ Key='14'; Label='Network Tools'; Column='System'; Group='System'; Action={ Show-NetworkTools } },
        @{ Key='15'; Label='Changelog'; Column='System'; Group='System'; Action={ Show-Changelog } },
        @{ Key='16'; Label='Windows Tweaks'; Column='Right'; Group='Tweaks'; Action={ WindowsTweaksMenu } },
        @{ Key='17'; Label='Nvidia Tweaks'; Column='Right'; Group='Tweaks'; Action={ NvidiaTweaksMenu } },
        @{ Key='18'; Label='Ninite app installer'; Column='Right'; Group='Setup'; Action={ Start-Process 'https://ninite.com' } },
        @{ Key='19'; Label='AMD Ryzen chipset drivers (TechPowerUp)'; Column='Right'; Group='Setup'; Action={ Start-Process 'https://www.techpowerup.com/download/amd-ryzen-chipset-drivers/' } },
        @{ Key='20'; Label='Visual C++ runtimes all-in-one (TechPowerUp)'; Column='Right'; Group='Setup'; Action={ Start-Process 'https://www.techpowerup.com/download/visual-c-redistributable-runtime-package-all-in-one/' } },
        @{ Key='21'; Label='NVCleanstall (TechPowerUp)'; Column='Right'; Group='Setup'; Action={ Start-Process 'https://www.techpowerup.com/download/techpowerup-nvcleanstall/' } },
        @{ Key='22'; Label='ThrottleStop (TechPowerUp)'; Column='Right'; Group='Setup'; Action={ Start-Process 'https://www.techpowerup.com/download/techpowerup-throttlestop/' } },
        @{ Key='23'; Label='Wireless Device Battery Monitor (GitHub)'; Column='Right'; Group='Setup'; Action={ Start-Process 'https://github.com/krisgfx9/Wireless-Device-Battery-Monitor' } },
        @{ Key='24'; Label='FluentCleaner (GitHub)'; Column='Right'; Group='Setup'; Action={ Start-Process 'https://github.com/builtbybel/FluentCleaner/releases/tag/26.11.99' } },
        @{ Key='25'; Label='SCSKiller (GitHub)'; Column='Right'; Group='Setup'; Action={ Start-Process 'https://github.com/BlueHeisenberg/SCSKiller' } }
    )
    $itemsByKey = @{}
    foreach ($item in $items) { $itemsByKey[$item.Key] = $item }

    $left = @($items | Where-Object { $_.Column -eq 'System' })
    $longestLeft = 0
    foreach ($item in $left) {
        $lineLength = ("{0}. {1}" -f $item.Key, $item.Label).Length
        if ($lineLength -gt $longestLeft) { $longestLeft = $lineLength }
    }
    $columnWidth = [Math]::Max(64, $longestLeft + 6)
    $rightDisplay = New-Object 'System.Collections.Generic.List[object]'
    foreach ($group in @('Tweaks', 'Setup')) {
        if ($group -eq 'Setup') {
            $rightDisplay.Add([pscustomobject]@{ IsSpacer = $true; IsHeader = $false; Text = '' })
            $rightDisplay.Add([pscustomobject]@{ IsSpacer = $false; IsHeader = $true; Text = '--- [Setup Utilities] ---' })
        }
        foreach ($item in ($items | Where-Object { $_.Column -eq 'Right' -and $_.Group -eq $group })) {
            $rightDisplay.Add([pscustomobject]@{ IsSpacer = $false; IsHeader = $false; Text = ("{0}. {1}" -f $item.Key, $item.Label) })
        }
    }
    $rows = [Math]::Max($left.Count, $rightDisplay.Count)
    $newline = [Environment]::NewLine

    $head = New-Object 'System.Collections.Generic.List[object]'
    $head.Add(@{ Text = '==========================================================================='; Color = 'Yellow' })
    $head.Add(@{ Text = "Username: $userName | Hostname: $env:COMPUTERNAME | Domain: $domain | IP: $ip"; Color = 'Magenta' })
    $script:MenuHead = $head
    $script:OsPrefix = "Operating System: $osVersion | Activation: "
    $script:TimezoneLine = "Timezone: $timezoneDisplayName"

    $body = New-Object 'System.Collections.Generic.List[object]'
    $body.Add(@{ Text = ("--- [System Information] ---".PadRight($columnWidth) + "--- [Tweaks] ---"); Color = 'Yellow' })
    $white = New-Object System.Text.StringBuilder
    for ($i = 0; $i -lt $rows; $i++) {
        $leftText = if ($i -lt $left.Count) { "{0}. {1}" -f $left[$i].Key, $left[$i].Label } else { '' }
        $rightRow = if ($i -lt $rightDisplay.Count) { $rightDisplay[$i] } else { $null }
        $padded = $leftText.PadRight($columnWidth)
        if ($rightRow -and $rightRow.IsHeader) {
            if ($white.Length) { $body.Add(@{ Text = $white.ToString(); Color = 'White' }); [void]$white.Clear() }
            $body.Add(@{ Text = $padded; Color = 'White'; NoNewline = $true })
            $body.Add(@{ Text = $rightRow.Text; Color = 'Yellow' })
        } else {
            $line = if ($rightRow -and -not $rightRow.IsSpacer) { $padded + $rightRow.Text } else { $padded.TrimEnd() }
            if ($white.Length) { [void]$white.Append($newline) }
            [void]$white.Append($line)
        }
    }
    if ($white.Length) { $body.Add(@{ Text = $white.ToString(); Color = 'White' }) }
    $script:MenuBody = $body

    $poll = {
        if (-not $script:Jobs.ContainsKey('Activation')) { return $null }
        return (Update-ActivationStatus)
    }
    $redraw = { Write-MainMenuScreen }

    while ($true) {
        Write-MainMenuScreen
        $selection = Read-MenuChoice -Prompt 'Select an option' -Poll $poll -Redraw $redraw
        if (Test-QuitChoice $selection) { return }
        $selectedItem = $itemsByKey[$selection]
        if ($selectedItem) {
            & $selectedItem.Action
        } else {
            Write-Host 'Invalid option.' -ForegroundColor Red
            Start-Sleep -Milliseconds 800
        }
    }
}

function Invoke-DataMenu {
    param(
        [string]$Title,
        [array]$Items,
        [ConsoleColor]$Color = 'Cyan',
        [scriptblock]$StatusBlock,
        [string]$Prompt = 'Select an option'
    )
    $byKey = @{}
    $body = New-Object 'System.Collections.Generic.List[object]'
    $white = New-Object System.Text.StringBuilder
    $newline = [Environment]::NewLine
    foreach ($item in $Items) {
        if ($item.ContainsKey('Section')) {
            if ($white.Length) { $body.Add(@{ Text = $white.ToString(); Color = 'White' }); [void]$white.Clear() }
            $body.Add(@{ Text = $item.Section; Color = $Color })
        } else {
            $byKey[$item.Key] = $item
            if ($white.Length) { [void]$white.Append($newline) }
            [void]$white.Append(("{0}. {1}" -f $item.Key, $item.Label))
        }
    }
    if ($white.Length) { $body.Add(@{ Text = $white.ToString(); Color = 'White' }) }

    while ($true) {
        Clear-Host
        Write-Host $Title -ForegroundColor $Color
        if ($StatusBlock) { & $StatusBlock }
        Write-Batches $body
        $choice = (Read-Host $Prompt).Trim()
        if (Test-QuitChoice $choice) { return }
        $selected = $byKey[$choice]
        if (-not $selected) {
            Write-Host 'Invalid option.' -ForegroundColor Red
            Start-Sleep -Milliseconds 800
            continue
        }
        if ($selected.Action) { & $selected.Action }
        if ($selected.Exit) { return }
    }
}

function Show-Changelog {
    Clear-Host
    Write-Host '=== Changes Made by This Toolbox ===' -ForegroundColor Cyan
    Write-Host "Log file: $script:ChangeLogPath" -ForegroundColor DarkGray
    Write-Host ''
    $entries = @()
    if (Test-Path -LiteralPath $script:ChangeLogPath) {
        $entries = @(Get-Content -LiteralPath $script:ChangeLogPath -Tail 200 -ErrorAction SilentlyContinue)
    }
    if ($entries.Count) {
        Write-Host ($entries -join [Environment]::NewLine) -ForegroundColor White
    } else {
        Write-Host 'No changes have been recorded yet.' -ForegroundColor Yellow
    }
    Write-Host ''
    Read-Host 'Press Enter to return' | Out-Null
}

### Network tools ###
$script:DnsPresets = @(
    @{ Name = 'Cloudflare';  Servers = @('1.1.1.1', '1.0.0.1') },
    @{ Name = 'Google';      Servers = @('8.8.8.8', '8.8.4.4') },
    @{ Name = 'Quad9';       Servers = @('9.9.9.9', '149.112.112.112') },
    @{ Name = 'AdGuard DNS'; Servers = @('94.140.14.14', '94.140.15.15'); Note = 'blocks ads' }
)
$script:DnsTarget = $null
$script:DnsPick = $null
$script:DnsCandidates = @()

function Get-NicDnsInfo {
    param([string]$NicId)
    $servers = @()
    foreach ($nic in [Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($nic.Id -ne $NicId) { continue }
        foreach ($address in $nic.GetIPProperties().DnsAddresses) {
            if (-not $address.IsIPv6SiteLocal) { $servers += $address.ToString() }
        }
        break
    }
    $manual = $false
    try {
        $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey("SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$NicId")
        if ($key) { try { $manual = [bool]$key.GetValue('NameServer') } finally { $key.Close() } }
    } catch { }
    $provider = $null
    if ($servers.Count) {
        foreach ($preset in $script:DnsPresets) {
            if ($preset.Servers[0] -eq $servers[0]) { $provider = $preset.Name; break }
        }
    }
    [pscustomobject]@{ Servers = $servers; Manual = $manual; Provider = $provider }
}

function Write-NetworkStatus {
    param($NicInfo)
    $dns = Get-NicDnsInfo -NicId $NicInfo.Nic.Id
    Write-Host -NoNewline 'Adapter: ' -ForegroundColor Cyan
    Write-Host "$($NicInfo.Name) ($($NicInfo.IP))" -ForegroundColor White
    Write-Host -NoNewline 'DNS:     ' -ForegroundColor Cyan
    if ($dns.Servers.Count) {
        Write-Host -NoNewline ($dns.Servers -join ', ') -ForegroundColor Green
        $parts = @()
        if ($dns.Provider) { $parts += $dns.Provider }
        if ($dns.Manual) { $parts += 'manual' } else { $parts += 'automatic' }
        Write-Host " [$($parts -join ' | ')]" -ForegroundColor DarkGray
    } else {
        Write-Host 'none' -ForegroundColor Red
    }
}

function Show-PublicIp {
    Clear-Host
    Write-Host '=== Public IP ===' -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'Looking up...' -ForegroundColor DarkGray
    try {
        $publicIp = (Invoke-RestMethod -Uri 'https://api.ipify.org' -TimeoutSec 7 -ErrorAction Stop).ToString().Trim()
        Write-Host "Public IP: $publicIp" -ForegroundColor Green
    } catch {
        Write-Host "Lookup failed: $_" -ForegroundColor Red
    }
    Write-Host ''
    Read-Host 'Press Enter to return' | Out-Null
}

function Invoke-DnsFlush {
    ipconfig.exe /flushdns | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Write-ToolChange 'Flushed the DNS cache'
        Show-Notice '=== Flush DNS Cache ===' 'DNS cache flushed.' Green 1200
    } else {
        Show-Notice '=== Flush DNS Cache ===' 'DNS cache flush failed.' Red 1600
    }
}

function Set-DnsServers {
    param([string]$Name, [string[]]$Servers)
    $adapterName = $script:DnsTarget.Name
    $target = if ($Servers.Count) { $Servers -join ', ' } else { 'automatic (DHCP)' }
    if (-not (Confirm-ToolboxChange "Set DNS on '$adapterName' to $target? This can interrupt domain, VPN or network access.")) { return }
    $alias = $adapterName -replace "'", "''"
    if ($Servers.Count) {
        $list = (@($Servers | ForEach-Object { "'$_'" }) -join ', ')
        $scriptText = "Set-DnsClientServerAddress -InterfaceAlias '$alias' -ServerAddresses @($list) -ErrorAction Stop`nipconfig.exe /flushdns | Out-Null"
        $change = "Set DNS on adapter '$adapterName' to $($Servers -join ', ') ($Name)"
        $done = "Applied $Name to $adapterName."
    } else {
        $scriptText = "Set-DnsClientServerAddress -InterfaceAlias '$alias' -ResetServerAddresses -ErrorAction Stop`nipconfig.exe /flushdns | Out-Null"
        $change = "Restored automatic DNS (DHCP) on adapter '$adapterName'"
        $done = "Restored automatic DNS on $adapterName."
    }
    Write-Host "Applying $Name..." -ForegroundColor Yellow
    if (Invoke-AdminMutation -ScriptText $scriptText -Change $change) {
        Show-Notice '=== DNS Server ===' $done Green 1200
    }
}

function Set-DnsFromPreset {
    param([int]$Index)
    $preset = $script:DnsPresets[$Index]
    Set-DnsServers -Name $preset.Name -Servers $preset.Servers
}

function Test-DnsAddress {
    param([string]$Text)
    # Accept unambiguous dotted-decimal IPv4 and literal IPv6, not legacy
    # octal/hex IPv4 spellings, URI brackets, or arbitrary zone text.
    if ([string]::IsNullOrWhiteSpace($Text)) { return $false }
    $ip = $null
    if (-not [Net.IPAddress]::TryParse($Text, [ref]$ip)) { return $false }
    if ($ip.AddressFamily -eq 'InterNetwork') {
        return ($Text -match '^(?:0|[1-9][0-9]{0,2})(?:\.(?:0|[1-9][0-9]{0,2})){3}$')
    }
    return ($ip.AddressFamily -eq 'InterNetworkV6' -and $Text -match '^[0-9A-Fa-f:.]+(?:%[0-9]+)?$')
}

function Read-CustomDns {
    Clear-Host
    Write-Host '=== Custom DNS ===' -ForegroundColor Cyan
    Write-Host "Adapter: $($script:DnsTarget.Name)" -ForegroundColor DarkGray
    Write-Host 'IPv4 or IPv6 addresses. Type Q to cancel.' -ForegroundColor DarkGray
    Write-Host ''
    $primary = (Read-Host 'Primary DNS').Trim()
    if (Test-QuitChoice $primary) { return }
    if (-not (Test-DnsAddress $primary)) {
        Show-Notice '=== Custom DNS ===' 'That is not a valid IP address.' Red 1500
        return
    }
    $servers = @($primary)
    $secondary = (Read-Host 'Secondary DNS (optional)').Trim()
    if (Test-QuitChoice $secondary) { return }
    if ($secondary) {
        if (-not (Test-DnsAddress $secondary)) {
            Show-Notice '=== Custom DNS ===' 'That is not a valid IP address.' Red 1500
            return
        }
        $servers += $secondary
    }
    Set-DnsServers -Name 'Custom DNS' -Servers $servers
}

function Select-DnsAdapter {
    $nics = @(Get-ActiveNics)
    if (-not $nics.Count) {
        Show-Notice '=== DNS Server ===' 'No active network adapters found.' Yellow 1600
        return $null
    }
    if ($nics.Count -eq 1) { return $nics[0] }
    $script:DnsCandidates = $nics
    $script:DnsPick = $null
    $items = @()
    for ($i = 0; $i -lt $nics.Count; $i++) {
        $items += @{
            Key    = [string]($i + 1)
            Label  = ("{0} ({1}) - {2}" -f $nics[$i].Name, $nics[$i].IP, $nics[$i].Description)
            Exit   = $true
            Action = [scriptblock]::Create("`$script:DnsPick = `$script:DnsCandidates[$i]")
        }
    }
    $items += @{ Key = [string]($nics.Count + 1); Label = 'Return'; Exit = $true }
    Invoke-DataMenu -Title '=== Choose Network Adapter ===' -Items $items -Color Cyan
    return $script:DnsPick
}

function Show-DnsMenu {
    $target = Select-DnsAdapter
    if (-not $target) { return }
    $script:DnsTarget = $target
    $statusBlock = {
        Write-NetworkStatus $script:DnsTarget
        Write-Host '=================' -ForegroundColor Cyan
    }
    $items = @()
    for ($i = 0; $i -lt $script:DnsPresets.Count; $i++) {
        $preset = $script:DnsPresets[$i]
        $label = "{0,-12} {1}" -f $preset.Name, ($preset.Servers -join ' / ')
        if ($preset.Note) { $label += " ($($preset.Note))" }
        $items += @{ Key = [string]($i + 1); Label = $label; Action = [scriptblock]::Create("Set-DnsFromPreset -Index $i") }
    }
    $next = $script:DnsPresets.Count
    $items += @{ Key = [string]($next + 1); Label = 'Custom DNS addresses'; Action = { Read-CustomDns } }
    $items += @{ Key = [string]($next + 2); Label = 'Automatic (DHCP)'; Action = { Set-DnsServers -Name 'Automatic (DHCP)' -Servers @() } }
    $items += @{ Key = [string]($next + 3); Label = 'Return'; Exit = $true }
    Invoke-DataMenu -Title '=== DNS Server ===' -Items $items -Color Cyan -StatusBlock $statusBlock
}

function Show-NetworkTools {
    $statusBlock = {
        $primary = Get-PrimaryNic
        if ($primary) { Write-NetworkStatus $primary }
        else { Write-Host 'No active network adapter found.' -ForegroundColor Yellow }
        Write-Host '=====================' -ForegroundColor Cyan
    }
    $items = @(
        @{ Key='1'; Label='Show public IP'; Action={ Show-PublicIp } },
        @{ Key='2'; Label='Flush DNS cache'; Action={ Invoke-DnsFlush } },
        @{ Key='3'; Label='Change DNS server'; Action={ Show-DnsMenu } },
        @{ Key='4'; Label='Open Network Adapters'; Action={ Start-Process 'ncpa.cpl' } },
        @{ Key='5'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '=== Network Tools ===' -Items $items -Color Cyan -StatusBlock $statusBlock
}

function Get-GpuInformation {
    if (-not $script:GpuCache) {
        $cards = @(Get-CimInstance -ClassName Win32_VideoController -Property Name, DriverVersion)
        $pick = $cards | Where-Object { $_.Name -match 'NVIDIA' } | Select-Object -First 1
        if (-not $pick) { $pick = $cards | Where-Object { $_.Name -match 'AMD|Radeon' } | Select-Object -First 1 }
        if (-not $pick) { $pick = $cards | Where-Object { $_.Name -match 'Intel' } | Select-Object -First 1 }
        if (-not $pick) { $pick = $cards | Select-Object -First 1 }
        $script:GpuCache = if ($pick) { $pick.Name } else { 'Not Found' }
        $script:GpuDriverCache = if ($pick -and $pick.DriverVersion) { $pick.DriverVersion } else { 'Unknown' }
    }
    return $script:GpuCache
}

### System specifications ###
function Write-LabelValue {
    param (
        [string]$label,
        [string]$value,
        [ConsoleColor]$labelColor = "Cyan",
        [ConsoleColor]$valueColor = "White",
        [bool]$withPipe = $true
    )
    if ($withPipe) { Write-Host -NoNewline " | " -ForegroundColor $labelColor }
    Write-Host -NoNewline "$label" -ForegroundColor $labelColor
    Write-Host -NoNewline " $value" -ForegroundColor $valueColor
}

function Write-SystemSpecifications {
    Clear-Host
    foreach ($entry in $script:SystemSpecsCache) {
        switch ($entry.Kind) {
            'Text' { Write-Host $entry.Text -ForegroundColor Cyan }
            'Field' {
                Write-Host -NoNewline $entry.Label -ForegroundColor Cyan
                Write-Host $entry.Value -ForegroundColor White
            }
            'Cpu' {
                $cpuColor = "White"
                if ($entry.Name -match "Intel") { $cpuColor = "Blue" }
                elseif ($entry.Name -match "AMD") { $cpuColor = "Red" }
                Write-Host -NoNewline $entry.Label -ForegroundColor Cyan
                Write-Host -NoNewline $entry.Name -ForegroundColor $cpuColor
                Write-LabelValue -label "Cores:" -value $entry.Cores
                Write-LabelValue -label "Threads:" -value $entry.Threads
                Write-Host ""
            }
            'Gpu' {
                $gpuColor = "White"
                if ($entry.Value -match "NVIDIA") { $gpuColor = "Green" }
                elseif ($entry.Value -match "AMD|Radeon") { $gpuColor = "Red" }
                elseif ($entry.Value -match "INTEL") { $gpuColor = "Blue" }
                Write-Host -NoNewline $entry.Label -ForegroundColor Cyan
                Write-Host $entry.Value -ForegroundColor $gpuColor
            }
            'Drive' {
                Write-Host -NoNewline $entry.Label -ForegroundColor Cyan
                Write-Host -NoNewline $entry.Total -ForegroundColor White
                Write-LabelValue -label "Used:" -value $entry.Used
                Write-LabelValue -label "Free:" -value $entry.Free
                Write-Host ""
            }
        }
    }
}

function Initialize-SystemSpecs {
    if ($script:SystemSpecsCache) { return }
    $state = Update-BgJob -Name 'Specs'
    if ($state -eq $false) {
        Start-Loading
        $state = Update-BgJob -Name 'Specs' -Wait
    }
    if ($state -eq $true) {
        $data = @($script:BgData['Specs'])
        if ($data.Count) { $script:SystemSpecsCache = $data; return }
    }
    Start-Loading
    $script:SystemSpecsCache = @(& $script:SpecsQuery)
}

function Show-SystemSpecifications {
    Initialize-SystemSpecs
    while ($true) {
        Write-SystemSpecifications
        Write-Host ""
        Write-Host "1. Export to desktop"
        Write-Host "2. Return"
        Write-Host ""
        $choice = Read-Host "Choose an option"
        switch ($choice) {
            '1' {
                $exportPath = [IO.Path]::Combine([Environment]::GetFolderPath("Desktop"), "SystemSpecifications.txt")
                $linesToWrite = foreach ($e in $script:SystemSpecsCache) {
                    switch ($e.Kind) {
                        'Text'  { $e.Text }
                        { $_ -in 'Field', 'Gpu' } { "$($e.Label)$($e.Value)" }
                        'Cpu'   { "$($e.Label)$($e.Name) | Cores: $($e.Cores) | Threads: $($e.Threads)" }
                        'Drive' { "$($e.Label)$($e.Total) | Used: $($e.Used) | Free: $($e.Free)" }
                    }
                }
                try {
                    $linesToWrite | Out-File -FilePath $exportPath -Encoding UTF8 -ErrorAction Stop
                    Write-ToolChange "Exported system specifications to '$exportPath'"
                    Write-Host "`nExported to: $exportPath" -ForegroundColor Green
                } catch {
                    Write-Host "`nExport failed: $_" -ForegroundColor Red
                }
                Read-Host "Press Enter to return to specifications" | Out-Null
            }
            { $_ -eq '2' -or (Test-QuitChoice $_) } { return }
            default { Write-Host "Invalid option. Please select 1, 2 or Q." -ForegroundColor Red; Start-Sleep -Milliseconds 900 }
        }
    }
}

function CreateAndOpenCoreIsolationURL {
    if ($osVersion -notlike "Windows 11*") {
        Write-Host "Core Isolation settings are only available in Windows 11." -ForegroundColor Red
        Start-Sleep -Milliseconds 1500   # the menu's Clear-Host used to wipe this instantly
        return
    }
    $script:CoreIsoUrlFile = Join-Path -Path ([IO.Path]::GetTempPath()) -ChildPath "Core Isolation.url"
    $urlContent = @"
[{000214A0-0000-0000-C000-000000000046}]
Prop3=19,0
[InternetShortcut]
IDList=
URL=windowsdefender://coreisolation/
"@
    Set-Content -Path $script:CoreIsoUrlFile -Value $urlContent -Encoding ASCII
    Start-Process $script:CoreIsoUrlFile
}

### DLSS ###
$script:DlssPath = "HKLM:\SOFTWARE\NVIDIA Corporation\Global\NGXCore"
$script:RegExe = Join-Path $env:windir 'System32\reg.exe'

function Get-DLSSIndicatorStatus {
    $value = (Get-ItemProperty -Path $script:DlssPath -Name "ShowDlssIndicator" -ErrorAction SilentlyContinue).ShowDlssIndicator
    if ($value -eq 0x400) { return "ENABLED" }
    return "DISABLED"
}

function Set-DLSSIndicator {
    param([bool]$Enable)
    $value = if ($Enable) { 0x400 } else { 0 }
    $state = if ($Enable) { 'enabled' } else { 'disabled' }
    if (-not (Confirm-ToolboxChange "Set the system-wide DLSS indicator to $state?")) { return }
    [void](Invoke-Elevated -File $script:RegExe `
        -Arguments "add `"HKLM\SOFTWARE\NVIDIA Corporation\Global\NGXCore`" /v ShowDlssIndicator /t REG_DWORD /d $value /f" `
        -Change "Set NVIDIA DLSS indicator to $state")
}

function Show-DLSSMenu {
    $statusBlock = {
        $status = Get-DLSSIndicatorStatus
        $color = if ($status -eq "ENABLED") { "Green" } else { "Red" }
        Write-Host "Status: DLSS UI is currently $status." -ForegroundColor $color
        Write-Host "=======================" -ForegroundColor Cyan
    }
    $items = @(
        @{ Key='1'; Label='Enable DLSS UI'; Action={ Set-DLSSIndicator -Enable $true } },
        @{ Key='2'; Label='Disable DLSS UI'; Action={ Set-DLSSIndicator -Enable $false } },
        @{ Key='3'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '=== DLSS UI Options ===' -Items $items -Color Cyan -StatusBlock $statusBlock
}

### NIS ###
$script:NisPrimary = "HKLM:\SYSTEM\CurrentControlSet\Services\nvlddmkm\Parameters\FTS"
$script:NisLegacy  = "HKLM:\SYSTEM\CurrentControlSet\Services\nvlddmkm\FTS"
$script:NisProperty = "EnableGR535"

function Get-NISRegistryPath {
    foreach ($path in @($script:NisPrimary, $script:NisLegacy)) {
        if (Test-Path $path) {
            $props = Get-ItemProperty -Path $path -Name $script:NisProperty -ErrorAction SilentlyContinue
            if ($null -ne $props.($script:NisProperty)) { return $path }
        }
    }
    return $null
}

function Get-NISStatus {
    $path = Get-NISRegistryPath
    if (-not $path) { return "UNKNOWN (Key or Value Not Found)" }
    $value = (Get-ItemProperty -Path $path -Name $script:NisProperty).($script:NisProperty)
    switch ($value) {
        0 { return "OLD" }
        1 { return "NEW" }
        default { return "UNKNOWN ($value) at $path" }
    }
}

function Set-NISMode {
    param([ValidateSet('New', 'Old')][string]$Mode)
    $value = if ($Mode -eq 'New') { 1 } else { 0 }
    $path = Get-NISRegistryPath
    if (-not $path) { $path = $script:NisPrimary }
    $regKey = $path -replace '^HKLM:\\', 'HKLM\'
    if (-not (Confirm-ToolboxChange "Change NVIDIA Image Scaling to '$Mode'? This changes a system-wide driver setting.")) { return }
    [void](Invoke-Elevated -File $script:RegExe `
        -Arguments "add `"$regKey`" /v $($script:NisProperty) /t REG_DWORD /d $value /f" `
        -Change "Set NVIDIA Image Scaling mode to $Mode")
}

function Show-NISMenu {
    $statusBlock = {
        $status = Get-NISStatus
        $color = switch ($status) {
            "NEW" { "Green" }
            "OLD" { "Yellow" }
            default { "Red" }
        }
        Write-Host "Status: NIS is currently set to $status." -ForegroundColor $color
        Write-Host "=========================================" -ForegroundColor Cyan
    }
    $items = @(
        @{ Key='1'; Label='Enable NEW NIS'; Action={ Set-NISMode -Mode New } },
        @{ Key='2'; Label='Enable OLD NIS'; Action={ Set-NISMode -Mode Old } },
        @{ Key='3'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '=== NVIDIA Image Scaling (NIS) Options ===' -Items $items -Color Cyan -StatusBlock $statusBlock
}

### Nvidia Tweaks Menu ###
function NvidiaTweaksMenu {
    $items = @(
        @{ Key='1'; Label='Toggle DLSS UI'; Action={
            $gpu = Get-GpuInformation
            if ($gpu -notmatch 'NVIDIA.*RTX') {
                Write-Host 'DLSS UI is not supported on your GPU.' -ForegroundColor Red
                Write-Host "Your GPU: $gpu" -ForegroundColor Yellow
                Start-Sleep -Milliseconds 1850
            } else { Show-DLSSMenu }
        } },
        @{ Key='2'; Label='Toggle NVIDIA Image Scaling'; Action={
            $gpu = Get-GpuInformation
            if ($gpu -notlike 'NVIDIA*') {
                Write-Host 'NVIDIA Image Scaling is not supported on your GPU.' -ForegroundColor Red
                Write-Host "Your GPU: $gpu" -ForegroundColor Yellow
                Start-Sleep -Milliseconds 1850
            } else { Show-NISMenu }
        } },
        @{ Key='3'; Label='Open NvidiaProfileInspector Releases'; Action={ Start-Process 'https://github.com/xHybred/NvidiaProfileInspectorRevamped/releases' } },
        @{ Key='4'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '=== Nvidia Tweaks ===' -Items $items -Color Green
}

### Energy Settings ###
#
$script:PowerCfg = Join-Path $env:windir 'System32\powercfg.exe'
$script:BalancedPlanGuid = '381b4222-f694-41f0-9685-ff5bb260df2e'
$script:ProtectedPowerPlans = @{
    '381b4222-f694-41f0-9685-ff5bb260df2e' = 'Balanced'
    '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c' = 'High performance'
}
$script:PowerStatePath = Join-Path $env:LOCALAPPDATA 'SystemToolbox\power-plan-state.json'
$script:PowerState = $null
$script:PowerCatalog = $null
$script:PowerPlanCache = $null

function Clear-PowerPlanCache { $script:PowerPlanCache = $null }

function Get-PowerPlans {
    if ($script:PowerPlanCache) { return $script:PowerPlanCache }
    $plans = New-Object 'System.Collections.Generic.List[object]'
    foreach ($line in @(& $script:PowerCfg /list 2>$null)) {
        $text = [string]$line
        if ($text -match '([0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12})\s+\((.+)\)') {
            $guid = $Matches[1].ToLower()
            $plans.Add([pscustomobject]@{
                Guid      = $guid
                Name      = $Matches[2].Trim()
                Active    = $text.TrimEnd().EndsWith('*')
                Protected = $script:ProtectedPowerPlans.ContainsKey($guid)
            })
        }
    }
    if ($plans.Count) { $script:PowerPlanCache = $plans.ToArray() }
    return $plans.ToArray()
}

function Write-PowerPlanList {
    Write-Host 'Installed power plans:' -ForegroundColor White
    foreach ($plan in @(Get-PowerPlans)) {
        $line = "  - $($plan.Name)"
        if ($plan.Protected) { $line += '  [protected]' }
        if ($plan.Active) { $line += '  [active]' }
        $color = if ($plan.Active) { 'Green' } else { 'Gray' }
        Write-Host $line -ForegroundColor $color
    }
    Write-Host '=========================================' -ForegroundColor Cyan
}

function Set-ActivePowerPlan {
    param([string]$Guid, [string]$Name)
    & $script:PowerCfg /setactive $Guid 2>$null | Out-Null
    if ($LASTEXITCODE -eq 0) {
        Clear-PowerPlanCache
        Write-ToolChange "Set active power plan to '$Name'"
        return $true
    }
    $switched = Invoke-Elevated -File $script:PowerCfg -Arguments "/setactive $Guid" -Change "Set active power plan to '$Name'"
    Clear-PowerPlanCache
    return $switched
}

function Read-ListChoice {
    param([string]$Prompt, [int]$Count)
    $text = (Read-Host $Prompt).Trim()
    if (-not $text -or (Test-QuitChoice $text)) { return 0 }
    $number = 0
    if ([int]::TryParse($text, [ref]$number) -and $number -ge 1 -and $number -le $Count) { return $number }
    Write-Host 'Invalid option.' -ForegroundColor Red
    Start-Sleep -Milliseconds 800
    return 0
}

function ConvertTo-NumberSelection {
    param([string]$Text, [int]$Max)
    if ($Max -lt 1) { return $null }
    $picked = New-Object 'System.Collections.Generic.List[int]'
    foreach ($token in ($Text -split '[,\s]+')) {
        if (-not $token) { continue }
        $from = 0; $to = 0
        if ($token -match '^([0-9]+)-([0-9]+)$') {
            # Invalid or overflowing entries should return to the menu, not terminate it.
            if (-not [int]::TryParse($Matches[1], [ref]$from) -or -not [int]::TryParse($Matches[2], [ref]$to)) { return $null }
        } elseif ($token -match '^[0-9]+$') {
            if (-not [int]::TryParse($token, [ref]$from)) { return $null }
            $to = $from
        } else { return $null }
        if ($from -lt 1 -or $to -gt $Max -or $from -gt $to) { return $null }
        for ($n = [long]$from; $n -le $to; $n++) {
            if (-not $picked.Contains([int]$n)) { $picked.Add([int]$n) }
        }
    }
    return $picked.ToArray()
}

function Select-ActivePowerPlan {
    $title = '=== Set active power plan ==='
    Clear-Host
    Write-Host $title -ForegroundColor Cyan
    $plans = @(Get-PowerPlans)
    for ($i = 0; $i -lt $plans.Count; $i++) {
        $suffix = if ($plans[$i].Active) { '  [active]' } else { '' }
        $color = if ($plans[$i].Active) { 'Green' } else { 'White' }
        Write-Host ("{0}. {1}{2}" -f ($i + 1), $plans[$i].Name, $suffix) -ForegroundColor $color
    }
    Write-Host ''
    $number = Read-ListChoice -Prompt 'Number of the plan to activate (Enter or Q to cancel)' -Count $plans.Count
    if ($number -eq 0) { return }
    $plan = $plans[$number - 1]
    if ($plan.Active) { Show-Notice -Title $title -Message "'$($plan.Name)' is already the active plan." -Color Yellow -Milliseconds 1200; return }
    if (-not (Confirm-ToolboxChange "Switch the active power plan to '$($plan.Name)'?")) { return }
    if (Set-ActivePowerPlan -Guid $plan.Guid -Name $plan.Name) {
        Show-Notice -Title $title -Message "'$($plan.Name)' is now the active plan." -Color Green -Milliseconds 1200
    }
}

### Power plan state ###
function Get-PowerPlanState {
    if ($script:PowerState) { return $script:PowerState }
    $state = @{ Files = @{}; Hashes = @{} }
    try {
        if ([IO.File]::Exists($script:PowerStatePath)) {
            $json = [IO.File]::ReadAllText($script:PowerStatePath) | ConvertFrom-Json
            if ($json.Files) { foreach ($p in $json.Files.PSObject.Properties) { $state.Files[$p.Name] = [string]$p.Value } }
            if ($json.Hashes) { foreach ($p in $json.Hashes.PSObject.Properties) { $state.Hashes[$p.Name] = [string]$p.Value } }
        }
    } catch { Write-Verbose "Could not read the power plan state: $_" }
    $script:PowerState = $state
    return $state
}

function Save-PowerPlanState {
    try {
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($script:PowerStatePath))
        [IO.File]::WriteAllText($script:PowerStatePath, (ConvertTo-Json -InputObject (Get-PowerPlanState) -Depth 4))
    } catch { Write-Verbose "Could not save the power plan state: $_" }
}

function Remove-PowerPlan {
    $title = '=== Remove a power plan ==='
    Clear-Host
    Write-Host $title -ForegroundColor Cyan
    $plans = @(Get-PowerPlans)
    for ($i = 0; $i -lt $plans.Count; $i++) {
        $suffix = ''
        if ($plans[$i].Protected) { $suffix += '  [protected]' }
        if ($plans[$i].Active) { $suffix += '  [active]' }
        Write-Host ("{0}. {1}{2}" -f ($i + 1), $plans[$i].Name, $suffix) -ForegroundColor White
    }
    Write-Host ''
    Write-Host 'Balanced and High performance are protected and cannot be removed.' -ForegroundColor DarkGray
    $number = Read-ListChoice -Prompt 'Number of the plan to remove (Enter or Q to cancel)' -Count $plans.Count
    if ($number -eq 0) { return }
    $plan = $plans[$number - 1]
    if ($plan.Protected) {
        Show-Notice -Title $title -Message "'$($plan.Name)' is protected and cannot be removed." -Color Red -Milliseconds 1850
        return
    }
    $message = "Remove '$($plan.Name)'? Export a backup first if you may want this plan again."
    if ($plan.Active) { $message += ' Balanced will be activated first.' }
    if (-not (Confirm-ToolboxChange $message)) { return }
    if ($plan.Active) {
        $fallback = $plans | Where-Object { $_.Guid -eq $script:BalancedPlanGuid } | Select-Object -First 1
        if (-not $fallback) {
            Show-Notice -Title $title -Message "'$($plan.Name)' is the active plan and Balanced was not found to switch to. Activate another plan first." -Color Red -Milliseconds 2500
            return
        }
        Write-Host "'$($plan.Name)' is the active plan, switching to $($fallback.Name) first..." -ForegroundColor Yellow
        if (-not (Set-ActivePowerPlan -Guid $fallback.Guid -Name $fallback.Name)) { return }
    }
    Write-Host "Removing '$($plan.Name)'..." -ForegroundColor DarkGray
    $deleted = Invoke-Elevated -File $script:PowerCfg -Arguments "/delete $($plan.Guid)" -Change "Removed power plan '$($plan.Name)'"
    Clear-PowerPlanCache
    if ($deleted) {
        $state = Get-PowerPlanState
        foreach ($key in @($state.Files.Keys)) { if ($state.Files[$key] -eq $plan.Guid) { $state.Files.Remove($key) } }
        $state.Hashes.Remove($plan.Guid)
        Save-PowerPlanState
        Show-Notice -Title $title -Message "Removed '$($plan.Name)'." -Color Green -Milliseconds 1200
    }
}

### Bundled plans ###
function Get-PowerPlanCatalog {
    if ($script:PowerCatalog) { return $script:PowerCatalog }
    $list = New-Object 'System.Collections.Generic.List[object]'
    foreach ($line in ($script:PowerCatalogText -split "`r?`n")) {
        if (-not $line.Trim()) { continue }
        $field = $line.Split('|')
        $list.Add([pscustomobject]@{
            Category    = $field[0]
            File        = $field[1]
            Name        = $field[2]
            Description = $field[3]
            BuiltInGuid = $field[4]
            IsBuiltIn   = $field[1].StartsWith('__builtin')
        })
    }
    $script:PowerCatalog = $list.ToArray()
    return $script:PowerCatalog
}

function Get-EmbeddedPowerPlan {
    param([string]$File)
    $base64 = $script:EmbeddedPowerPlans[$File]
    if (-not $base64) { return $null }
    $source = [IO.MemoryStream]::new([Convert]::FromBase64String($base64))
    $deflate = [IO.Compression.DeflateStream]::new($source, [IO.Compression.CompressionMode]::Decompress)
    $target = New-Object IO.MemoryStream
    try {
        $deflate.CopyTo($target)
        return $target.ToArray()
    } finally {
        $deflate.Dispose(); $source.Dispose(); $target.Dispose()
    }
}

function Get-BytesSha256 {
    param([byte[]]$Bytes)
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '') } finally { $sha.Dispose() }
}

function Find-InstalledPowerPlan {
    param($Entry, [object[]]$Installed, $State)
    $byGuid = @{}
    foreach ($plan in $Installed) { $byGuid[$plan.Guid] = $plan }
    if ($Entry.BuiltInGuid -and $byGuid.ContainsKey($Entry.BuiltInGuid)) { return $Entry.BuiltInGuid }
    $known = $State.Files[$Entry.File]
    if ($known -and $byGuid.ContainsKey($known)) { return $known }
    foreach ($plan in $Installed) { if ($plan.Name -eq $Entry.Name) { return $plan.Guid } }
    return $null
}

### .pow reading ###
function ConvertTo-PowerValue {
    param($Value)
    if ($Value -is [int]) { return [BitConverter]::ToUInt32([BitConverter]::GetBytes([int]$Value), 0) }
    return $null
}

function Read-PowHive {
    param([string]$Path)
    if (-not ('Toolbox.RegHive' -as [type])) {
        Add-Type -Namespace Toolbox -Name RegHive -MemberDefinition '[System.Runtime.InteropServices.DllImport("advapi32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode, EntryPoint = "RegLoadAppKeyW")] public static extern int RegLoadAppKey(string lpFile, out System.IntPtr phkResult, int samDesired, int dwOptions, int reserved);'
    }
    $temp = Join-Path $env:TEMP ('fsos-read-' + [guid]::NewGuid().ToString('N') + '.pow')
    $root = $null
    try {
        [IO.File]::Copy($Path, $temp, $true)
        [IO.File]::SetAttributes($temp, [IO.FileAttributes]::Normal)
        $handle = [IntPtr]::Zero
        $code = [Toolbox.RegHive]::RegLoadAppKey($temp, [ref]$handle, 0x20019, 0, 0)
        if ($code -ne 0) { Write-Verbose "RegLoadAppKey failed for $Path, error $code"; return $null }
        $root = [Microsoft.Win32.RegistryKey]::FromHandle([Microsoft.Win32.SafeHandles.SafeRegistryHandle]::new($handle, $true))
        $settings = New-Object 'System.Collections.Generic.List[object]'
        $parsed = [guid]::Empty
        foreach ($subName in $root.GetSubKeyNames()) {
            if (-not [guid]::TryParse($subName, [ref]$parsed)) { continue }
            $sub = $root.OpenSubKey($subName)
            if (-not $sub) { continue }
            try {
                foreach ($setName in $sub.GetSubKeyNames()) {
                    if (-not [guid]::TryParse($setName, [ref]$parsed)) { continue }
                    $key = $sub.OpenSubKey($setName)
                    if (-not $key) { continue }
                    try {
                        $ac = ConvertTo-PowerValue $key.GetValue('ACSettingIndex')
                        $dc = ConvertTo-PowerValue $key.GetValue('DCSettingIndex')
                        if ($null -ne $ac -or $null -ne $dc) {
                            $settings.Add([pscustomobject]@{ Subgroup = $subName; Setting = $setName; Ac = $ac; Dc = $dc })
                        }
                    } finally { $key.Dispose() }
                }
            } finally { $sub.Dispose() }
        }
        return [pscustomobject]@{
            Name        = [string]$root.GetValue('FriendlyName')
            Description = [string]$root.GetValue('Description')
            Settings    = $settings.ToArray()
        }
    } catch {
        Write-Verbose "Could not read $Path as a power scheme: $_"
        return $null
    } finally {
        if ($root) { $root.Dispose() }
        Remove-Item -Path ($temp + '*') -Force -ErrorAction SilentlyContinue
    }
}

### Importing ###
function ConvertTo-BatchText {
    param([string]$Text)
    $clean = ($Text -replace '[^\x20-\x7E]', '') -replace '["&|<>^%!]', ''
    return $clean.Trim()
}

function Invoke-PowerCfgBatch {
    param([string[]]$Lines, [string[]]$Subroutines = @())
    $id = [guid]::NewGuid().ToString('N')
    $bat = Join-Path $env:TEMP "toolbox-powercfg-$id.cmd"
    $out = Join-Path $env:TEMP "toolbox-powercfg-$id.out"
    try {
        $header = @('@echo off', ('set "PC={0}"' -f $script:PowerCfg), ('set "OUT={0}"' -f $out))
        [IO.File]::WriteAllLines($bat, [string[]]($header + $Lines + @('exit /b 0') + $Subroutines), [Text.Encoding]::ASCII)
        $splat = @{ FilePath = $env:ComSpec; ArgumentList = ('/c ""{0}""' -f $bat); Wait = $true }
        if ($script:IsAdmin) { $splat.NoNewWindow = $true } else { $splat.Verb = 'RunAs'; $splat.WindowStyle = 'Normal' }
        try { Start-Process @splat } catch { return $null }
        if ([IO.File]::Exists($out)) { return [IO.File]::ReadAllLines($out) }
        return @()
    } finally {
        Remove-Item -LiteralPath $bat, $out -Force -ErrorAction SilentlyContinue
    }
}

function Start-PowerPlanImport {
    param([object[]]$Jobs)
    $total = $Jobs.Count
    if (-not $total) { return }
    if (-not (Confirm-ToolboxChange "Import $total power plan(s)? Only import plans from a source you trust.")) { return }
    foreach ($job in $Jobs) { $job.Guid = [guid]::NewGuid().ToString() }

    $lines = New-Object 'System.Collections.Generic.List[string]'
    for ($i = 0; $i -lt $total; $i++) {
        $job = $Jobs[$i]; $n = $i + 1
        $name = ConvertTo-BatchText $job.Name
        $desc = ConvertTo-BatchText $job.Description
        $lines.Add("echo [$n/$total] Importing $name...")
        if ($job.Kind -eq 'builtin') { $lines.Add(('"%PC%" /duplicatescheme {0} {1} >nul 2>&1' -f $job.From, $job.Guid)) }
        else { $lines.Add(('"%PC%" /import "{0}" {1} >nul 2>&1' -f $job.Path, $job.Guid)) }
        $lines.Add('if errorlevel 1 (')
        $lines.Add(">>`"%OUT%`" echo F:$n")
        $lines.Add(') else (')
        if ($job.Kind -ne 'file') { $lines.Add(('"%PC%" /changename {0} "{1}" "{2}" >nul 2>&1' -f $job.Guid, $name, $desc)) }
        $lines.Add(">>`"%OUT%`" echo O:$n")
        $lines.Add(')')
    }
    Write-Host "Importing $total plan(s)..." -ForegroundColor DarkGray
    if (-not $script:IsAdmin) { Write-Host 'Windows will ask for administrator permission once.' -ForegroundColor DarkGray }
    $result = Invoke-PowerCfgBatch -Lines $lines.ToArray()
    if ($null -eq $result) {
        foreach ($job in $Jobs) { $job.Note = 'The administrator prompt was declined.' }
    } else {
        foreach ($line in $result) {
            if ($line -match '^O:(\d+)') { $Jobs[[int]$Matches[1] - 1].Ok = $true }
        }

        $retry = @($Jobs | Where-Object { -not $_.Ok -and $_.Kind -ne 'builtin' })
        if ($retry.Count) {
            Write-Host "Windows rejected $($retry.Count) file(s) as they are. Rebuilding them setting by setting..." -ForegroundColor Yellow
            $lines.Clear()
            $rebuilt = New-Object 'System.Collections.Generic.List[object]'
            foreach ($job in $retry) {
                Write-Host "  Reading $($job.Name)..." -ForegroundColor DarkGray
                if (-not $job.Hive) { $job.Hive = Read-PowHive -Path $job.Path }
                if (-not $job.Hive -or -not $job.Hive.Settings.Count) { $job.Note = 'No power settings could be read from the file.'; continue }
                $rebuilt.Add($job)
            }
            for ($i = 0; $i -lt $rebuilt.Count; $i++) {
                $job = $rebuilt[$i]; $n = $i + 1
                $job.Guid = [guid]::NewGuid().ToString()
                $name = ConvertTo-BatchText $job.Name
                if (-not $name) { $name = 'Imported plan' }
                $desc = ConvertTo-BatchText $job.Description
                $lines.Add("echo [$n/$($rebuilt.Count)] Rebuilding $name ($($job.Hive.Settings.Count) settings)...")
                $lines.Add(('"%PC%" /duplicatescheme {0} {1} >nul 2>&1' -f $script:BalancedPlanGuid, $job.Guid))
                $lines.Add("if errorlevel 1 goto :f$n")
                $lines.Add(('"%PC%" /changename {0} "{1}" "{2}" >nul 2>&1' -f $job.Guid, $name, $desc))
                $lines.Add(">>`"%OUT%`" echo O:$n")
                foreach ($s in $job.Hive.Settings) {
                    $ac = if ($null -ne $s.Ac) { [string]$s.Ac } else { '-' }
                    $dc = if ($null -ne $s.Dc) { [string]$s.Dc } else { '-' }
                    $lines.Add("call :s $($job.Guid) $($s.Subgroup) $($s.Setting) $ac $dc $n")
                }
                $lines.Add("goto :e$n")
                $lines.Add(":f$n")
                $lines.Add(">>`"%OUT%`" echo F:$n")
                $lines.Add(":e$n")
            }
            $subs = @(
                ':s',
                'if not "%~4"=="-" call :w setacvalueindex %~1 %~2 %~3 %~4 %~6',
                'if not "%~5"=="-" call :w setdcvalueindex %~1 %~2 %~3 %~5 %~6',
                'exit /b 0',
                ':w',
                '"%PC%" /%~1 %~2 %~3 %~4 %~5 >nul 2>&1',
                'if errorlevel 1 (>>"%OUT%" echo X:%~6) else (>>"%OUT%" echo A:%~6)',
                'exit /b 0'
            )
            if ($rebuilt.Count) {
                $second = Invoke-PowerCfgBatch -Lines $lines.ToArray() -Subroutines $subs
                if ($null -eq $second) {
                    foreach ($job in $rebuilt) { $job.Note = 'The administrator prompt was declined.' }
                } else {
                    foreach ($line in $second) {
                        if ($line -match '^O:(\d+)') { $rebuilt[[int]$Matches[1] - 1].Ok = $true }
                        elseif ($line -match '^A:(\d+)') { $rebuilt[[int]$Matches[1] - 1].Applied++ }
                        elseif ($line -match '^X:(\d+)') { $rebuilt[[int]$Matches[1] - 1].Missed++ }
                    }
                }
            }
        }
    }

    Clear-PowerPlanCache
    $state = Get-PowerPlanState
    Write-Host ''
    foreach ($job in $Jobs) {
        if ($job.Ok) {
            if ($job.Key) { $state.Files[$job.Key] = $job.Guid }
            if ($job.Hash) { $state.Hashes[$job.Guid] = $job.Hash }
            $how = if ($job.Applied -or $job.Missed) { ' (rebuilt)' } elseif ($job.Kind -eq 'file') { ' from file' } else { '' }
            Write-ToolChange "Imported power plan '$($job.Name)'$how"
            $detail = if ($job.Applied -or $job.Missed) { "  rebuilt: $($job.Applied) settings applied, $($job.Missed) not supported on this PC" } else { '' }
            Write-Host "  + $($job.Name)$detail" -ForegroundColor Green
        } else {
            $why = if ($job.Note) { $job.Note } else { 'Windows could not import it.' }
            Write-Host "  - $($job.Name): $why" -ForegroundColor Red
        }
    }
    Save-PowerPlanState
    Write-Host ''

    $arrived = @($Jobs | Where-Object { $_.Ok })
    if ($arrived.Count -eq 1) {
        if (Confirm-ToolboxChange 'Set it as the active plan now?') {
            if (Set-ActivePowerPlan -Guid $arrived[0].Guid -Name $arrived[0].Name) {
                Write-Host "'$($arrived[0].Name)' is now the active plan." -ForegroundColor Green
                Start-Sleep -Milliseconds 1200
            }
        }
    } else {
        Read-Host 'Press Enter to return' | Out-Null
    }
}

function New-PowerPlanJob {
    param([string]$Kind, [string]$Key, [string]$Name, [string]$Description, [string]$From, [string]$Path, [string]$Hash, $Hive)
    return [pscustomobject]@{
        Kind = $Kind; Key = $Key; Name = $Name; Description = $Description; From = $From
        Path = $Path; Hash = $Hash; Hive = $Hive
        Guid = ''; Ok = $false; Note = ''; Applied = 0; Missed = 0
    }
}

function Install-CatalogEntries {
    param([object[]]$Entries, [string]$Title)
    Clear-Host
    Write-Host $Title -ForegroundColor Cyan
    Write-Host ''
    $jobs = New-Object 'System.Collections.Generic.List[object]'
    $temps = New-Object 'System.Collections.Generic.List[string]'
    try {
        foreach ($entry in $Entries) {
            if ($entry.IsBuiltIn) {
                $jobs.Add((New-PowerPlanJob -Kind 'builtin' -Key $entry.File -Name $entry.Name -Description $entry.Description -From $entry.BuiltInGuid))
                continue
            }
            Write-Host "Preparing $($entry.Name)..." -ForegroundColor DarkGray
            $bytes = Get-EmbeddedPowerPlan -File $entry.File
            if (-not $bytes) { Write-Host "  - $($entry.Name): the bundled file is missing." -ForegroundColor Red; continue }
            $temp = Join-Path $env:TEMP ('fsos-' + [guid]::NewGuid().ToString('N') + '.pow')
            [IO.File]::WriteAllBytes($temp, $bytes)
            $temps.Add($temp)
            $jobs.Add((New-PowerPlanJob -Kind 'pow' -Key $entry.File -Name $entry.Name -Description $entry.Description -Path $temp))
        }
        if ($jobs.Count) { Start-PowerPlanImport -Jobs $jobs.ToArray() }
        else { Read-Host 'Nothing to import. Press Enter to return' | Out-Null }
    } finally {
        foreach ($temp in $temps) { Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue }
    }
}

function Import-PowerPlans {
    $title = '=== Import power plans ==='
    $catalog = @(Get-PowerPlanCatalog)
    $state = Get-PowerPlanState
    $installed = @(Get-PowerPlans)
    $have = @{}
    foreach ($entry in $catalog) { $have[$entry.File] = Find-InstalledPowerPlan -Entry $entry -Installed $installed -State $state }

    Clear-Host
    Write-Host $title -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'WARNING: there is no best power plan, results vary from PC to PC. Test it and switch back if it is not better.' -ForegroundColor Yellow
    $heading = @{ Windows = 'Windows plans'; Community = 'Community plans' }
    $group = ''
    for ($i = 0; $i -lt $catalog.Count; $i++) {
        $entry = $catalog[$i]
        if ($entry.Category -ne $group) {
            $group = $entry.Category
            Write-Host ''
            Write-Host $heading[$group] -ForegroundColor Cyan
        }
        $line = '{0,3}. {1}' -f ($i + 1), $entry.Name
        if ($have[$entry.File]) { Write-Host ($line + '  [installed]') -ForegroundColor Green }
        else { Write-Host $line -ForegroundColor White }
    }
    Write-Host ''
    Write-Host 'Type numbers separated by commas (3,5 or 8-10), A for every plan not installed yet, or Q to go back.' -ForegroundColor DarkGray
    $text = (Read-Host 'Plans to import').Trim()
    if (-not $text -or (Test-QuitChoice $text)) { return }

    $chosen = @()
    if ($text -match '^(a|all)$') {
        $chosen = @($catalog | Where-Object { -not $have[$_.File] })
    } else {
        $numbers = ConvertTo-NumberSelection -Text $text -Max $catalog.Count
        if ($null -eq $numbers) {
            Show-Notice -Title $title -Message 'Invalid selection.' -Color Red -Milliseconds 1200
            return
        }
        $already = @()
        foreach ($number in $numbers) {
            $entry = $catalog[$number - 1]
            if ($have[$entry.File]) { $already += $entry.Name } else { $chosen += $entry }
        }
        if ($already.Count) {
            Write-Host ("Already installed, skipped: " + ($already -join ', ')) -ForegroundColor Yellow
            Start-Sleep -Milliseconds 1200
        }
    }
    if (-not $chosen.Count) {
        Show-Notice -Title $title -Message 'Everything you picked is already installed.' -Color Yellow -Milliseconds 1500
        return
    }
    Install-CatalogEntries -Entries $chosen -Title $title
}

### Importing your own .pow file ###
function Select-PowFile {
    try {
        Add-Type -AssemblyName System.Windows.Forms
        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = 'Select a power plan file'
        $dialog.Filter = 'Power plan files (*.pow)|*.pow|All files (*.*)|*.*'
        if ($dialog.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) { return $dialog.FileName }
        return $null
    } catch {
        $path = (Read-Host 'Path of the .pow file (Enter or Q to cancel)').Trim().Trim('"')
        if ($path -and -not (Test-QuitChoice $path)) { return $path }
        return $null
    }
}

function Import-PowerPlanFile {
    $title = '=== Import a .pow file ==='
    Clear-Host
    Write-Host $title -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'Pick a .pow power plan file and it will be added to your list. No commands needed.' -ForegroundColor White
    Write-Host 'Opening the file picker...' -ForegroundColor DarkGray
    $path = Select-PowFile
    if (-not $path) { return }
    if (-not [IO.File]::Exists($path)) {
        Show-Notice -Title $title -Message "File not found: $path" -Color Red
        return
    }
    $bytes = [IO.File]::ReadAllBytes($path)
    $hash = Get-BytesSha256 $bytes
    $state = Get-PowerPlanState
    $installed = @(Get-PowerPlans)
    $catalog = @(Get-PowerPlanCatalog)

    foreach ($entry in $catalog) {
        if ($entry.IsBuiltIn) { continue }
        $bundled = Get-EmbeddedPowerPlan -File $entry.File
        if ($bundled -and (Get-BytesSha256 $bundled) -eq $hash) {
            if (Find-InstalledPowerPlan -Entry $entry -Installed $installed -State $state) {
                Show-Notice -Title $title -Message "That file is the bundled '$($entry.Name)' plan, which is already installed." -Color Yellow
            } else {
                Write-Host "That file is the bundled '$($entry.Name)' plan, installing that one." -ForegroundColor Yellow
                Start-Sleep -Milliseconds 900
                Install-CatalogEntries -Entries @($entry) -Title $title
            }
            return
        }
    }
    $names = @{}
    foreach ($plan in $installed) { $names[$plan.Guid] = $plan.Name }
    foreach ($pair in $state.Hashes.GetEnumerator()) {
        if ($pair.Value -eq $hash -and $names.ContainsKey($pair.Key)) {
            Show-Notice -Title $title -Message "That file was already imported as '$($names[$pair.Key])'." -Color Yellow
            return
        }
    }

    Write-Host 'Reading the file...' -ForegroundColor DarkGray
    $hive = Read-PowHive -Path $path
    $planName = if ($hive -and $hive.Name) { $hive.Name } else { [IO.Path]::GetFileNameWithoutExtension($path) }
    foreach ($plan in $installed) {
        if ($plan.Name -eq $planName) {
            Show-Notice -Title $title -Message "'$planName' is already available, nothing was imported." -Color Yellow
            return
        }
    }
    $description = if ($hive) { $hive.Description } else { '' }
    $job = New-PowerPlanJob -Kind 'file' -Name $planName -Description $description -Path $path -Hash $hash -Hive $hive
    Write-Host ''
    Start-PowerPlanImport -Jobs @($job)
}

function Show-PowerPlanManager {
    Clear-PowerPlanCache   # fresh read on entry: the plan may have been changed in Windows Power Options
    $statusBlock = { Write-PowerPlanList }
    $items = @(
        @{ Key='1'; Label='Import power plans'; Action={ Import-PowerPlans } },
        @{ Key='2'; Label='Import a .pow file'; Action={ Import-PowerPlanFile } },
        @{ Key='3'; Label='Remove a power plan'; Action={ Remove-PowerPlan } },
        @{ Key='4'; Label='Set active power plan'; Action={ Select-ActivePowerPlan } },
        @{ Key='5'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '=== Power Plan Manager ===' -Items $items -Color Cyan -StatusBlock $statusBlock
}

function Show-EnergyMenu {
    $items = @(
        @{ Key='1'; Label='Open Windows Power Options'; Action={ Start-Process 'powercfg.cpl' } },
        @{ Key='2'; Label='Import power plans (Power Plan Manager)'; Action={ Show-PowerPlanManager } },
        @{ Key='3'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '=== Energy Settings ===' -Items $items -Color Cyan
}

### Shader Cache Cleaner ###
# Shared driver and engine caches only; no per-game Steam entries.
$script:ShaderCacheIoSource = @'
using System;
using System.Collections.Generic;
using System.IO;
namespace Toolbox {
    public static class ShaderCacheIO {
        // Fail closed on linked or uninspectable directories, including ancestors of the cache root.
        private static bool IsUnsafeDirectory(DirectoryInfo dir) {
            try {
                for (DirectoryInfo p = dir; p != null; p = p.Parent) {
                    if ((p.Attributes & FileAttributes.ReparsePoint) != 0) return true;
                }
                return false;
            } catch { return true; }
        }

        // Returns { bytes, files } for everything under root. Unreadable folders and links are skipped.
        public static long[] Measure(string root) {
            long bytes = 0, files = 0;
            Stack<DirectoryInfo> stack = new Stack<DirectoryInfo>();
            stack.Push(new DirectoryInfo(root));
            while (stack.Count > 0) {
                DirectoryInfo dir = stack.Pop();
                if (IsUnsafeDirectory(dir)) continue;
                try {
                    foreach (FileInfo f in dir.EnumerateFiles()) {
                        try {
                            if ((f.Attributes & FileAttributes.ReparsePoint) != 0) continue;
                            bytes += f.Length; files++;
                        } catch { }
                    }
                    foreach (DirectoryInfo d in dir.EnumerateDirectories()) {
                        if ((d.Attributes & FileAttributes.ReparsePoint) == 0) stack.Push(d);
                    }
                } catch { }
            }
            return new long[] { bytes, files };
        }

        // Deletes everything inside root (not root itself). Returns { bytes freed, files deleted, files skipped }.
        public static long[] Clear(string root) {
            long freed = 0, deleted = 0, skipped = 0;
            List<DirectoryInfo> visited = new List<DirectoryInfo>();
            Stack<DirectoryInfo> stack = new Stack<DirectoryInfo>();
            stack.Push(new DirectoryInfo(root));
            while (stack.Count > 0) {
                DirectoryInfo dir = stack.Pop();
                if (IsUnsafeDirectory(dir)) { skipped++; continue; }
                try {
                    foreach (FileInfo f in dir.EnumerateFiles()) {
                        try {
                            if ((f.Attributes & FileAttributes.ReparsePoint) != 0) { skipped++; continue; }
                            long length = f.Length;
                            if ((f.Attributes & FileAttributes.ReadOnly) != 0) f.Attributes = FileAttributes.Normal;
                            f.Delete();
                            freed += length; deleted++;
                        } catch { skipped++; }
                    }
                    foreach (DirectoryInfo d in dir.EnumerateDirectories()) {
                        if ((d.Attributes & FileAttributes.ReparsePoint) != 0) {
                            skipped++; // preserve the link itself as well as its target
                        } else { visited.Add(d); stack.Push(d); }
                    }
                } catch { skipped++; }
            }
            // Parents were discovered before their children, so walking backwards removes the deepest first.
            for (int i = visited.Count - 1; i >= 0; i--) {
                try { if (!IsUnsafeDirectory(visited[i])) visited[i].Delete(); } catch { }
            }
            return new long[] { freed, deleted, skipped };
        }
    }
}
'@

function Initialize-ShaderCacheIO {
    if ('Toolbox.ShaderCacheIO' -as [type]) { return }
    Add-Type -TypeDefinition $script:ShaderCacheIoSource
}

function Format-ByteSize {
    param([long]$Bytes)
    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N1} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N0} KB' -f ($Bytes / 1KB)) }
    return "$Bytes B"
}

function Get-ShaderCacheTargets {
    param(
        [string]$Local = [Environment]::GetFolderPath('LocalApplicationData'),
        [string]$Common = [Environment]::GetFolderPath('CommonApplicationData')
    )
    $found = New-Object 'System.Collections.Generic.List[object]'
    $known = @(
        @('DirectX', 'DirectX shader cache',           [IO.Path]::Combine($Local, 'D3DSCache')),
        @('DirectX', 'Microsoft DirectX shader cache', [IO.Path]::Combine($Local, 'Microsoft', 'DirectX Shader Cache')),
        @('NVIDIA',  'NVIDIA DXCache',                 [IO.Path]::Combine($Local, 'NVIDIA', 'DXCache')),
        @('NVIDIA',  'NVIDIA GLCache',                 [IO.Path]::Combine($Local, 'NVIDIA', 'GLCache')),
        @('NVIDIA',  'NVIDIA ComputeCache',            [IO.Path]::Combine($Local, 'NVIDIA', 'ComputeCache')),
        @('NVIDIA',  'NVIDIA NV_Cache',                [IO.Path]::Combine($Common, 'NVIDIA Corporation', 'NV_Cache')),
        @('AMD',     'AMD DxCache',                    [IO.Path]::Combine($Local, 'AMD', 'DxCache')),
        @('AMD',     'AMD GLCache',                    [IO.Path]::Combine($Local, 'AMD', 'GLCache')),
        @('Intel',   'Intel ShaderCache',              [IO.Path]::Combine($Local, 'Intel', 'ShaderCache')),
        @('Engine',  'Unreal Engine DDC',              [IO.Path]::Combine($Local, 'UnrealEngine', 'Common', 'DerivedDataCache')),
        @('Engine',  'NVIDIA OptiX cache',             [IO.Path]::Combine($Local, 'NVIDIA', 'OptixCache'))
    )
    foreach ($entry in $known) {
        if ([IO.Directory]::Exists($entry[2])) {
            $found.Add([pscustomobject]@{ Kind = $entry[0]; Label = $entry[1]; Path = $entry[2]; Bytes = 0L; Files = 0L })
        }
    }
    $targets = New-Object 'System.Collections.Generic.List[object]'
    foreach ($target in $found) {
        $size = [Toolbox.ShaderCacheIO]::Measure($target.Path)
        $target.Bytes = $size[0]; $target.Files = $size[1]
        if ($target.Files -gt 0) { $targets.Add($target) }   # nothing inside, nothing to clean
    }
    return $targets.ToArray()
}

function Show-ShaderCacheCleaner {
    $title = '=== Shader Cache Cleaner ==='
    Clear-Host
    Write-Host $title -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'Scanning shader caches...' -ForegroundColor DarkGray
    Initialize-ShaderCacheIO
    $targets = @(Get-ShaderCacheTargets)
    if (-not $targets.Count) {
        Show-Notice -Title $title -Message 'No shader caches found, nothing to clean.' -Color Yellow -Milliseconds 1500
        return
    }

    Clear-Host
    Write-Host $title -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'Games and drivers rebuild these on demand; the next launch may stutter while shaders compile.' -ForegroundColor Yellow
    Write-Host 'Close your games first: files in use are skipped.' -ForegroundColor Yellow
    $heading = @{ DirectX = 'DirectX'; NVIDIA = 'NVIDIA'; AMD = 'AMD'; Intel = 'Intel'; Engine = 'Engine caches' }
    $kind = ''
    $total = 0L
    for ($i = 0; $i -lt $targets.Count; $i++) {
        $target = $targets[$i]
        if ($target.Kind -ne $kind) {
            $kind = $target.Kind
            Write-Host ''
            Write-Host $heading[$kind] -ForegroundColor Cyan
        }
        $label = if ($target.Label.Length -gt 48) { $target.Label.Substring(0, 45) + '...' } else { $target.Label }
        Write-Host ('{0,3}. {1,-48} {2,11}' -f ($i + 1), $label, (Format-ByteSize $target.Bytes)) -ForegroundColor White
        $total += $target.Bytes
    }
    Write-Host ''
    Write-Host ("Total: {0} in {1} folder(s)" -f (Format-ByteSize $total), $targets.Count) -ForegroundColor Green
    Write-Host 'Cleaning also removes shaders precompiled by SCSKiller, so run it again afterwards.' -ForegroundColor DarkGray
    Write-Host 'Type numbers separated by commas (3,5 or 8-10), A for everything, or Q to go back.' -ForegroundColor DarkGray
    $text = (Read-Host 'Caches to clean').Trim()
    if (-not $text -or (Test-QuitChoice $text)) { return }

    if ($text -match '^(a|all)$') {
        $chosen = $targets
    } else {
        $numbers = ConvertTo-NumberSelection -Text $text -Max $targets.Count
        if ($null -eq $numbers) {
            Show-Notice -Title $title -Message 'Invalid selection.' -Color Red -Milliseconds 1200
            return
        }
        $chosen = @(foreach ($number in $numbers) { $targets[$number - 1] })
    }
    $chosenBytes = 0L
    foreach ($target in $chosen) { $chosenBytes += $target.Bytes }
    if (-not (Confirm-ToolboxChange ("Clean {0} folder(s), about {1}?" -f $chosen.Count, (Format-ByteSize $chosenBytes)))) { return }

    Write-Host ''
    $freed = 0L
    $skipped = 0L
    for ($i = 0; $i -lt $chosen.Count; $i++) {
        $target = $chosen[$i]
        Write-Host ('[{0}/{1}] Cleaning {2}...' -f ($i + 1), $chosen.Count, $target.Label) -NoNewline -ForegroundColor White
        $result = [Toolbox.ShaderCacheIO]::Clear($target.Path)
        $freed += $result[0]
        $skipped += $result[2]
        if ($result[2] -gt 0) { Write-Host (' {0} freed, {1} item(s) skipped' -f (Format-ByteSize $result[0]), $result[2]) -ForegroundColor Yellow }
        else { Write-Host (' {0} freed' -f (Format-ByteSize $result[0])) -ForegroundColor Green }
    }
    Write-ToolChange ("Cleaned shader caches: {0} folder(s), {1} freed" -f $chosen.Count, (Format-ByteSize $freed))
    Write-Host ''
    Write-Host ("Done. Freed {0}." -f (Format-ByteSize $freed)) -ForegroundColor Green
    if ($skipped -gt 0) { Write-Host "$skipped item(s) were in use, protected or linked. Close games and launchers before retrying; links are intentionally left alone." -ForegroundColor Yellow }
    Read-Host 'Press Enter to return' | Out-Null
}

### Bluetooth ###
function Set-BluetoothService {
    param([bool]$Enable)
    $message = if ($Enable) { 'Start Bluetooth Support Service and set startup to Manual?' } else { 'Stop and disable Bluetooth Support Service? Bluetooth devices may disconnect.' }
    if (-not (Confirm-ToolboxChange $message)) { return }
    if ($Enable) {
        $scriptText = "Set-Service -Name 'bthserv' -StartupType Manual -ErrorAction Stop`nStart-Service -Name 'bthserv' -ErrorAction Stop"
        $change = 'Enabled Bluetooth Support Service and set startup to Manual'
    } else {
        $scriptText = "Stop-Service -Name 'bthserv' -Force -ErrorAction Stop`nSet-Service -Name 'bthserv' -StartupType Disabled -ErrorAction Stop"
        $change = 'Stopped Bluetooth Support Service and set startup to Disabled'
    }
    [void](Invoke-AdminMutation -ScriptText $scriptText -Change $change)
}

function Show-Bluetooth-Discovery-Menu {
    $statusBlock = {
        $service = Get-Service -Name "bthserv" -ErrorAction SilentlyContinue
        if ($null -eq $service) {
            Write-Host "Status: Bluetooth Support Service not found." -ForegroundColor Yellow
        } else {
            if ($service.Status -eq "Running") { Write-Host "Status: ENABLED" -ForegroundColor Green }
            else { Write-Host "Status: DISABLED" -ForegroundColor Red }
        }
    }
    $items = @(
        @{ Key='1'; Label='Enable Bluetooth Support Service (Start & Set to Manual)'; Action={ Set-BluetoothService -Enable $true } },
        @{ Key='2'; Label='Disable Bluetooth Support Service'; Action={ Set-BluetoothService -Enable $false } },
        @{ Key='3'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '=== Bluetooth Support Service ===' -Items $items -Color Cyan -Prompt 'Choose an option' -StatusBlock $statusBlock
}

### Wallpaper ###
function Export-DesktopWallpaper {
    $wallpaperPath = Join-Path $env:APPDATA "Microsoft\Windows\Themes\TranscodedWallpaper"
    $desktopDir = [Environment]::GetFolderPath("Desktop")
    if (Test-Path $wallpaperPath) {
        $timestamp = Get-Date -Format "yyyy-MM-dd_HH-mm-ss"
        $desktopPath = Join-Path $desktopDir "Wallpaper_$timestamp.jpg"
        try {
            Copy-Item -Path $wallpaperPath -Destination $desktopPath -ErrorAction Stop
            Write-ToolChange "Exported desktop wallpaper to '$desktopPath'"
            Write-Host "Wallpaper extracted successfully to $desktopPath" -ForegroundColor Green
        } catch {
            Write-Host "Could not export the wallpaper: $_" -ForegroundColor Red
        }
    } else {
        Write-Host "Wallpaper file not found at $wallpaperPath" -ForegroundColor Yellow
    }
    Read-Host "Press Enter to return" | Out-Null
}

$script:WallpaperRegPath = 'Control Panel\Desktop'

function Get-WallpaperQuality {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:WallpaperRegPath)
    if (-not $key) { return $null }
    try { return $key.GetValue('JPEGImportQuality') } finally { $key.Close() }
}

function Set-WallpaperQuality {
    param([bool]$Uncompressed)
    $current = Get-WallpaperQuality
    $already = if ($Uncompressed) { $current -eq 100 } else { $null -eq $current }
    if ($already) {
        Show-Notice '=== Wallpaper Quality ===' 'Already set, nothing to change.' Yellow 1000
        return
    }
    if (-not (Confirm-ToolboxChange 'Change the wallpaper compression setting and restart Explorer in your sign-in session?')) { return }
    try {
        $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:WallpaperRegPath, $true)
        try {
            if ($Uncompressed) { $key.SetValue('JPEGImportQuality', 100, [Microsoft.Win32.RegistryValueKind]::DWord) }
            else { $key.DeleteValue('JPEGImportQuality', $false) }
        } finally { $key.Close() }
    } catch {
        Show-Notice '=== Wallpaper Quality ===' "Failed to modify registry: $_" Red 2000
        return
    }
    if ($Uncompressed) { Write-ToolChange 'Set wallpaper JPEG import quality to 100 (uncompressed)' }
    else { Write-ToolChange 'Restored default wallpaper compression' }
    Clear-Host
    Write-Host '=== Wallpaper Quality ===' -ForegroundColor Cyan
    Write-Host ''
    Write-Host 'Restarting Explorer...' -ForegroundColor Yellow
    Restart-Explorer
    Write-Host 'Done. Changes applied.' -ForegroundColor Green
    Start-Sleep -Milliseconds 900
}

function Show-WallpaperQualityMenu {
    $statusBlock = {
        $quality = Get-WallpaperQuality
        if ($quality -eq 100) { Write-Host 'Status: Wallpapers are currently Uncompressed.' -ForegroundColor Green }
        elseif ($null -eq $quality) { Write-Host 'Status: Wallpapers are currently Compressed (Windows default).' -ForegroundColor Red }
        else { Write-Host "Status: Wallpapers use a custom JPEG quality ($quality)." -ForegroundColor Yellow }
        Write-Host '=========================' -ForegroundColor Cyan
    }
    $items = @(
        @{ Key='1'; Label='Uncompressed (JPEG quality 100)'; Action={ Set-WallpaperQuality -Uncompressed $true } },
        @{ Key='2'; Label='Compressed [Default]'; Action={ Set-WallpaperQuality -Uncompressed $false } },
        @{ Key='3'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '=== Wallpaper Quality ===' -Items $items -Color Cyan -StatusBlock $statusBlock
}

### PowerShell History ###
function Remove-PowerShellHistory {
    if (-not (Confirm-ToolboxChange 'Permanently delete the PowerShell history file and in-memory history?')) {
        Write-Host "History deletion cancelled." -ForegroundColor Yellow
        Start-Sleep -Milliseconds 900
        return
    }

    $historyPath = $null
    try { $historyPath = (Get-PSReadLineOption).HistorySavePath } catch { }
    if (-not $historyPath) { $historyPath = "$env:APPDATA\Microsoft\Windows\PowerShell\PSReadLine\ConsoleHost_history.txt" }

    try { [Microsoft.PowerShell.PSConsoleReadLine]::ClearHistory() } catch { }
    Clear-History -ErrorAction SilentlyContinue

    try {
        if (Test-Path $historyPath) {
            Remove-Item -LiteralPath $historyPath -Force -ErrorAction Stop
            Write-Host "PowerShell history deleted." -ForegroundColor Green
        } else {
            Write-Host "PowerShell history file not found or already deleted" -ForegroundColor Yellow
        }
        Write-ToolChange 'Cleared in-memory PowerShell history and deleted the history file if it existed'
    } catch {
        Write-Host "Could not delete the history file: $_" -ForegroundColor Red
    }
    Start-Sleep -Seconds 1
}

### Context Menu ###
$script:ClassicMenuClsid = 'Software\Classes\CLSID\{86ca1aa0-34aa-4e8b-a509-50c905bae2a2}'

function Get-ContextMenuStatus {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$($script:ClassicMenuClsid)\InprocServer32")
    if (-not $key) { return 'Windows 11 Default' }
    try { $value = $key.GetValue('', $null) } finally { $key.Close() }
    if ($null -ne $value) { return 'Windows Classic' }   # default value must exist (empty string)
    return 'Windows 11 Default'
}

function Enable-ContextMenu {
    if ((Get-ContextMenuStatus) -eq 'Windows Classic') {
        Show-Notice '=== Context Menu ===' 'Already enabled.' Yellow 1000
        return
    }
    if (-not (Confirm-ToolboxChange 'Replace the classic context-menu override and restart Explorer in your sign-in session?')) { return }
    try {
        $hkcu = [Microsoft.Win32.Registry]::CurrentUser
        $hkcu.DeleteSubKeyTree($script:ClassicMenuClsid, $false)   # clear any broken leftover
        $key = $hkcu.CreateSubKey("$($script:ClassicMenuClsid)\InprocServer32")
        try { $key.SetValue('', '', [Microsoft.Win32.RegistryValueKind]::String) } finally { $key.Close() }
    } catch {
        Show-Notice '=== Context Menu ===' "Failed to modify registry: $_" Red 2000
        return
    }
    Write-ToolChange 'Enabled the classic Windows 11 context menu'
    Write-Host 'Restarting Explorer...' -ForegroundColor Yellow
    Restart-Explorer
}

function Disable-ContextMenu {
    $exists = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey($script:ClassicMenuClsid)
    if (-not $exists) {
        Show-Notice '=== Context Menu ===' 'Already the default.' Yellow 1000
        return
    }
    $exists.Close()
    if (-not (Confirm-ToolboxChange 'Remove the classic context-menu override and restart Explorer in your sign-in session?')) { return }
    try {
        [Microsoft.Win32.Registry]::CurrentUser.DeleteSubKeyTree($script:ClassicMenuClsid, $false)
    } catch {
        Show-Notice '=== Context Menu ===' "Failed to modify registry: $_" Red 2000
        return
    }
    Write-ToolChange 'Restored the default Windows 11 context menu'
    Write-Host 'Restarting Explorer...' -ForegroundColor Yellow
    Restart-Explorer
}

function Test-ContextMenuOverrideIgnored {
    try {
        $cv = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion' -ErrorAction Stop
        return (([int]$cv.CurrentBuildNumber -in 26100, 26200, 26300) -and ([int]$cv.UBR -ge 9974))
    } catch { return $false }
}

function Show-ContextMenu {
    if ($osVersion -notlike 'Windows 11*') {
        Write-Host "The Windows 11 context menu option is only available on Windows 11." -ForegroundColor Red
        Start-Sleep -Milliseconds 1600
        return
    }
    $statusBlock = {
        $status = Get-ContextMenuStatus
        if ($status -eq 'Windows Classic' -and (Test-ContextMenuOverrideIgnored)) {
            Write-Host 'Status: Registry key is set, but this Windows build ignores it.' -ForegroundColor Yellow
        } else {
            $color = if ($status -eq "Windows Classic") { "Green" } else { "Red" }
            Write-Host "Status: Context menu is currently $status." -ForegroundColor $color
        }
        if (Test-ContextMenuOverrideIgnored) {
            Write-Host 'Note: the Nov 2026 update (KB5132061, build revision 9974+) retired this trick.' -ForegroundColor Yellow
            Write-Host 'Hold Shift while right-clicking to get the full classic menu.' -ForegroundColor Yellow
        }
        Write-Host "===============================" -ForegroundColor Cyan
    }
    $items = @(
        @{ Key='1'; Label='Enable classic context menu'; Action={ Enable-ContextMenu } },
        @{ Key='2'; Label='Restore Windows 11 default'; Action={ Disable-ContextMenu } },
        @{ Key='3'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '=== Windows 11 Context Menu ===' -Items $items -Color Cyan -StatusBlock $statusBlock
}

### Spicetify ###
$script:SpicetifySubKey = 'Software\Classes\DesktopBackground\Shell\SpicetifyUpdate'
$script:SpicetifyMachineKey = 'HKLM\SOFTWARE\Classes\DesktopBackground\Shell\SpicetifyUpdate'
$script:SpicetifyRunCmd = 'spicetify update'
$script:WinPowerShell = Join-Path $env:windir 'System32\WindowsPowerShell\v1.0\powershell.exe'
$script:SpicetifyCommand = '"' + $script:WinPowerShell + '" -NoProfile -NoExit -EncodedCommand ' + [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script:SpicetifyRunCmd))

function Test-SpicetifyMachineEntry {
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SOFTWARE\Classes\DesktopBackground\Shell\SpicetifyUpdate')
    if (-not $key) { return $false }
    $key.Close()
    return $true
}

function Get-SpicetifyStatus {
    if (Test-SpicetifyMachineEntry) { return 'OUTDATED' }
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$($script:SpicetifySubKey)\command")
    if (-not $key) { return 'NOT APPLIED' }
    try { $command = $key.GetValue('') } finally { $key.Close() }
    if ($command -eq $script:SpicetifyCommand) { return 'APPLIED' }
    return 'OUTDATED'
}

function Set-SpicetifyContextMenu {
    param([bool]$Apply)
    $before = Get-SpicetifyStatus
    if (-not $Apply -and $before -eq 'NOT APPLIED') {
        Show-Notice '=== Spicetify Context Menu ===' 'Nothing to remove.' Yellow 1000
        return
    }
    $message = if ($Apply) { 'Add or replace the Spicetify context-menu entry? An old machine-wide entry will be removed if present.' } else { 'Remove the Spicetify context-menu entry (including any old machine-wide entry)?' }
    if (-not (Confirm-ToolboxChange $message)) { return }
    try {
        if (Test-SpicetifyMachineEntry) {
            $removed = Invoke-Elevated -File $script:RegExe `
                -Arguments "delete `"$($script:SpicetifyMachineKey)`" /f" `
                -Change 'Removed the old machine-wide Spicetify context-menu entry'
            if (-not $removed) { return }
        }
        $hkcu = [Microsoft.Win32.Registry]::CurrentUser
        $hkcu.DeleteSubKeyTree($script:SpicetifySubKey, $false)   # always start clean
        if ($Apply) {
            $key = $hkcu.CreateSubKey($script:SpicetifySubKey)
            try {
                $key.SetValue('MUIVerb', 'Update Spicetify')
                $icon = Join-Path $env:APPDATA 'Spotify\Spotify.exe'
                if ([IO.File]::Exists($icon)) { $key.SetValue('Icon', $icon) }
            } finally { $key.Close() }
            $commandKey = $hkcu.CreateSubKey("$($script:SpicetifySubKey)\command")
            try { $commandKey.SetValue('', $script:SpicetifyCommand) } finally { $commandKey.Close() }
            Write-ToolChange 'Added the Spicetify update desktop context-menu entry'
            Show-Notice '=== Spicetify Context Menu ===' 'Added. Right-click the desktop to use it.' Green 1200
        } else {
            Write-ToolChange 'Removed the Spicetify desktop context-menu entry'
            Show-Notice '=== Spicetify Context Menu ===' 'Removed.' Green 1000
        }
    } catch {
        Show-Notice '=== Spicetify Context Menu ===' "Could not update the entry: $_" Red 2000
    }
}

function Show-SpicetifyMenu {
    $statusBlock = {
        switch (Get-SpicetifyStatus) {
            'APPLIED'  { Write-Host 'Status: APPLIED' -ForegroundColor Green }
            'OUTDATED' { Write-Host 'Status: OUTDATED (old entry found, choose 1 to replace it)' -ForegroundColor Yellow }
            default    { Write-Host 'Status: NOT APPLIED' -ForegroundColor Red }
        }
        Write-Host "Runs: $($script:SpicetifyRunCmd)" -ForegroundColor DarkGray
        Write-Host '==============================' -ForegroundColor Green
    }
    $items = @(
        @{ Key='1'; Label='Add right-click entry (spicetify update)'; Action={ Set-SpicetifyContextMenu -Apply $true } },
        @{ Key='2'; Label='Remove right-click entry'; Action={ Set-SpicetifyContextMenu -Apply $false } },
        @{ Key='3'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '=== Spicetify Context Menu ===' -Items $items -Color Green -StatusBlock $statusBlock
}

### Sounds desktop context menu ###
$script:SoundsSubKey = 'Software\Classes\DesktopBackground\Shell\Sounds'
$script:AudioSwitcherSubKey = 'Software\Classes\DesktopBackground\Shell\AudioOutputSwitcher'
$script:SoundsCommand = 'control.exe mmsys.cpl'

function Get-SoundsMenuStatus {
    $key = [Microsoft.Win32.Registry]::CurrentUser.OpenSubKey("$($script:SoundsSubKey)\Command")
    if (-not $key) { return 'NOT APPLIED' }
    try { $command = $key.GetValue('') } finally { $key.Close() }
    if ($command -eq $script:SoundsCommand) { return 'APPLIED' }
    return 'NOT APPLIED'
}

function Set-SoundsContextMenu {
    param([bool]$Apply)
    $before = Get-SoundsMenuStatus
    if ($Apply -and $before -eq 'APPLIED') {
        Show-Notice '=== Sounds Context Menu ===' 'Already applied.' Yellow 1000
        return
    }
    if (-not $Apply -and $before -eq 'NOT APPLIED') {
        Show-Notice '=== Sounds Context Menu ===' 'Nothing to remove.' Yellow 1000
        return
    }
    $message = if ($Apply) { 'Add or replace the Sounds right-click entry? This also removes the old AudioOutputSwitcher entry.' } else { 'Remove the Sounds right-click entry?' }
    if (-not (Confirm-ToolboxChange $message)) { return }
    try {
        $hkcu = [Microsoft.Win32.Registry]::CurrentUser
        $hkcu.DeleteSubKeyTree($script:SoundsSubKey, $false)   # always start clean
        if ($Apply) {
            $hkcu.DeleteSubKeyTree($script:AudioSwitcherSubKey, $false)
            $key = $hkcu.CreateSubKey($script:SoundsSubKey)
            try {
                $key.SetValue('MUIVerb', 'Sounds')
                $key.SetValue('Icon', 'mmsys.cpl,0')
            } finally { $key.Close() }
            $commandKey = $hkcu.CreateSubKey("$($script:SoundsSubKey)\Command")
            try { $commandKey.SetValue('', $script:SoundsCommand) } finally { $commandKey.Close() }
            Write-ToolChange 'Added the Sounds desktop context-menu entry and removed AudioOutputSwitcher'
            Show-Notice '=== Sounds Context Menu ===' 'Added. Right-click the desktop to use it.' Green 1200
        } else {
            Write-ToolChange 'Removed the Sounds desktop context-menu entry'
            Show-Notice '=== Sounds Context Menu ===' 'Removed.' Green 1000
        }
    } catch {
        Show-Notice '=== Sounds Context Menu ===' "Could not update the entry: $_" Red 2000
    }
}

function Show-SoundsMenu {
    $statusBlock = {
        if ((Get-SoundsMenuStatus) -eq 'APPLIED') { Write-Host 'Status: APPLIED' -ForegroundColor Green }
        else { Write-Host 'Status: NOT APPLIED' -ForegroundColor Red }
        Write-Host "Runs: $($script:SoundsCommand)" -ForegroundColor DarkGray
        Write-Host '==============================' -ForegroundColor Cyan
    }
    $items = @(
        @{ Key='1'; Label='Add right-click entry (Sounds)'; Action={ Set-SoundsContextMenu -Apply $true } },
        @{ Key='2'; Label='Remove right-click entry'; Action={ Set-SoundsContextMenu -Apply $false } },
        @{ Key='3'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '=== Sounds Context Menu ===' -Items $items -Color Cyan -StatusBlock $statusBlock
}

### Wi-Fi ###
function Show-WifiPasswords {
    Clear-Host
    Write-Host "=== Wi-Fi Passwords ===" -ForegroundColor Cyan
    Write-Host ""

    $tmp = Join-Path ([IO.Path]::GetTempPath()) ("wlan_" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmp | Out-Null
    try {
        netsh wlan export profile key=clear folder="$tmp" | Out-Null
        $files = @(Get-ChildItem -Path $tmp -Filter *.xml -ErrorAction SilentlyContinue)

        if ($files.Count -eq 0) {
            Write-Host "No Wi-Fi profiles found." -ForegroundColor Yellow
        } else {
            $rows = foreach ($f in $files) {
                $xml = New-Object System.Xml.XmlDocument
                $xml.Load($f.FullName)
                $security = $xml.WLANProfile.MSM.security
                $auth = $security.authEncryption.authentication
                $shared = $security.sharedKey
                $password = if ($auth -eq 'open') { "Open network" }
                            elseif (-not $shared) { "No stored key (802.1X / enterprise)" }
                            elseif ($shared.protected -eq 'true') { "(run as administrator to reveal)" }
                            else { $shared.keyMaterial }
                [pscustomobject]@{ Name = $xml.WLANProfile.name; Password = $password }
            }
            foreach ($row in ($rows | Sort-Object Name)) {
                Write-Host -NoNewline "$($row.Name)" -ForegroundColor White
                Write-Host -NoNewline " | " -ForegroundColor Cyan
                Write-Host "$($row.Password)" -ForegroundColor Green
            }
        }
    } finally {
        Remove-Item -Path $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }

    Write-Host ""
    Read-Host "Press Enter to return" | Out-Null
}

### Windows Tweaks Menu ###
function WindowsTweaksMenu {
    $items = @(
        @{ Key='1'; Label='Toggle Bluetooth Discovery'; Action={ Show-Bluetooth-Discovery-Menu } },
        @{ Key='2'; Label='Export Desktop Wallpaper'; Action={ Export-DesktopWallpaper } },
        @{ Key='3'; Label='Delete PowerShell History'; Action={ Remove-PowerShellHistory } },
        @{ Key='4'; Label='Toggle Wallpaper Decompressor'; Action={ Show-WallpaperQualityMenu } },
        @{ Key='5'; Label='Toggle Windows 11 Context Menu Style [W11]'; Action={ Show-ContextMenu } },
        @{ Key='6'; Label='Spicetify update on right-click context menu'; Action={ Show-SpicetifyMenu } },
        @{ Key='7'; Label='Show saved Wi-Fi passwords'; Action={ Show-WifiPasswords } },
        @{ Key='8'; Label='Sounds on right-click context menu'; Action={ Show-SoundsMenu } },
        @{ Key='9'; Label='Shader Cache Cleaner'; Action={ Show-ShaderCacheCleaner } },
        @{ Key='10'; Label='Return'; Exit=$true }
    )
    Invoke-DataMenu -Title '--- [Windows Tweaks] ---' -Items $items -Color Blue
}

### Bundled power plan data ###
$script:PowerCatalogText = @'
Community|FSOSAMD.pow|FSOS AMD Gaming|Community plan by FrameSync.|
Windows|__builtin_highperformance|High Performance|Windows optional power plan.|8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c
Windows|__builtin_ultimateperformance|Ultimate Performance|Windows optional power plan.|e9a42b02-d5df-448d-aa00-03f14749eb61
Community|adamx.pow|Adam X|Community plan by Adam.|
Community|ancel.pow|Ancel|Community latency plan.|
Community|atlas.pow|Atlas|Ships with AtlasOS.|
Community|azuriter.pow|Azuriter|Azuriter community plan.|
Community|bitsum.pow|Bitsum Highest Performance|Bitsum classic high-performance.|
Community|calypto.pow|Calypto|Community plan by Calypto.|
Community|colby.pow|Colby|Colby community plan.|
Community|core.pow|Core|Core baseline plan.|
Community|DoGv4.pow|DoG v4|DoG community plan, v4.|
Community|exmfree.pow|EXM Free|EXM community free tier.|
Community|hybred.pow|Hybred|Hybred community plan.|
Community|intelboost.pow|Intel Boost|Intel-focused boost plan.|
Community|jdn.pow|JDN|JDN community plan.|
Community|kaisen.pow|Kaisen|Kaisen latency-focused plan.|
Community|khorvie.pow|Khorvie|Khorvie community plan.|
Community|kirby.pow|Kirby|Kirby community plan.|
Community|kizzimo.pow|Kizzimo|Kizzimo community plan.|
Community|L1 Final version.pow|L1 Final|L1 final revision.|
Community|lawliet.pow|Lawliet|Lawliet community plan.|
Community|llg.pow|LLG|LLG community plan.|
Community|nexus.pow|Nexus|Nexus community plan.|
Community|powerx.pow|Power X|Power X community plan.|
Community|rek.pow|Rek|Rek community plan.|
Community|ryzensnappy.pow|Ryzen Snappy|Ryzen snappy responsiveness plan.|
Community|sapphire.pow|Sapphire|Sapphire community plan.|
Community|vtrl.pow|VTRL|VTRL community plan.|
Community|xilly.pow|Xilly|Xilly community plan.|
Community|xos.pow|XOS|XOS community plan.|
Community|Yuki High-Performance.pow|Yuki High-Performance|Yuki community plan.|
'@

$script:EmbeddedPowerPlans = @{
    'FSOSAMD.pow' = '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'
    'adamx.pow' = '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'
    'ancel.pow' = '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'
    'atlas.pow' = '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'
    'azuriter.pow' = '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'
    'bitsum.pow' = '7Vi9jxtFFH/+4pyAchd0hRMhZCQUKDLJ7s7M7k6BEsiBDiSQBYoSiSa7O7Nn63w+y/ZFFySkKy8dXaCjQFFKylQoQpQUKShIg1KkBfEHIJk3+xF7HfsuBydSMD9pdt7MvH37fm/fvLVnoDbiEgDo5r6/8/q19qOSliuQQstNLayk8r/FhY/uyku//H76zu3Gg49/Ky/NjrXOxZm5wdZoCwyOHbf/+uOuiYKBgYGBgYGBgYGBgcH/A+2w04Ps//087I/H497mefj8m7d+/LT9KDkCwKlxfj7w+KV0XEa5jpNfZ+vr2XoD2/VMfhObiGhIo9Aljm8JwhSziO/5IYmEI4W0mS1sltyHNoabaL+WtirOPUzOI6r797H/KbO5iq0M30FycLDSgDM4KpWTpZo+t3hDy2e1F7D3zPwc/eYC/WR+ZRUuwTKU0oOQ2qv6enY1efKcub1sLgnV9Pq0/CvyvLn5chKjeyXNRXOkfE0No0GnP+ps96Tatb5cR70WDGAbbkIHJCgYQhPeQ3mE0g5s4Wgb+jjqoNyBL1BD4twVaMFV7Ps4HkCMOgNcD6AHEc5cSByZ2NuBbmYhwF4tvE8/q4fXNupu4FXrNPHaS57ZwqcOE9unMn6vgK9zqZzze+eHDwYd1ZPdW58EW0rnyx62Ipv1p7aHOKutzvNEQ0clxudJ9L4L54GADQL7q8+wWWSjCX9qHzD+N8rTed8s5H0TJmdgjWqa5/l+mM37aei8tyzbUYp5RFjMJizkkojQ8winPA4DP7QZc7Su9qOB+X65lt4zz49GZWJ7nEG7vVud7L98/TVI907uh+tRXzkRI8oPOGEBc0houwFRFrOU5wqPuyr3oxuX4NtKek/6Hk9pW3uQ2dTOvHvlMzUadXobH+o8zfN5Vi8gawW9jcT+27jYqh4c73k8v6ocztNhXPocQ00FowSDizwthxObBp7PYtfD6Oc8+3W0h82KIl7P7p3mUXrKY7lf5Lvcn9YrT+mtzegt4pf77J8o5pOueQflE2ecUofbxHdCRZjvMCLcCDPLC10r9JglLSsPnK6jOl66oVl4ktXRn3X9KdTR+1DPqvaR6igcsY7Cc9ZR1Evs/sPaCll97caVZM8k+6mavt92LY1h8TtXfD9aZ17+PVxKv0kH5Z/OpdDF/R7ZMibMpR7xhR0QqSLKI2r73KcAxf0inzPP5AF5ltQx9O/e0tF5Qe1YeLF8X93AnN4/MdlXuj9uvkfhd71+OD9fUKmUrwhuK+RnK/x9IiKXhJxLSzhCuCya5FUV6kspr8dZ/6Ce2vgeeYcRt14k392Th/PVPlI/9ohDkSoTroV1RAaE0iAMYi4oV3Jxnl68VuTxZHW+3jko8jiX1n/0r3Uy9WW3Zn6LGxgYGPyX+Bs='
    'calypto.pow' = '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'
    'colby.pow' = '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'
    'core.pow' = '7VhBaCRFFP09O5NMVHSVHOLiYQRhFSyprq7qqvagLAkhHtbLwp48pKq7eh2zmYRJlHjLzb0IHgQ9LriHHEVEcvCQgxdhwQURcowgGAVhjzk5/uru2ekZezSzK162H9Skuup39f+v3v/dqb69kXoA4Nrlqz/c/vnXY8/1L0AO1++4zsW8/6j44vid/t1rfzz70U9LR1c/fv1k8trZ3JkY62/ubkKN/xyr+rPfahZq1KhRo0aNGjVq1KhR4/HAu6bbg+L/+yrcGgwGvY1XwXtvZcGdDbgxHBq0ivmDhfy6gf1j/Pm8mF8r5pewNYqDg5ew2ZBFjKcRSbRICWcxJ1HsSxKx0MS+olwbld2Ha+xsAKxfyJtb/152HtG8dYh/vyvWX3Trwx2Yz2JYgufxymtkUy13bvGi619yXsD+38Yr7DtT7LPxi4vwJjwDXh5P6zn3e2kxe3LF2H4xlh2llOfL/WOM84ONJzN7gDxOD76FFbsT97vbu92tHux1vinsnsq4vOcN7Za3Vvtd20tufvi23rQdtDv7czBYhi3og4Xr2CxcgS5eXYadx0jVO3Af+dpHng68so478P71kY47MDrTOm3muh3q22murOMynI4p9Zm1HIVLuU+4EQmJjJREBCI1WhmfcwbFYk7HLi9cw3SBXwod33X7P6bjQ2gXWTOTjmFGHcM5dYx22boPqW0Htw+HWCxOWjlnVftw2hhxOyiQnTu28twf7ovDC9iapX0IZaCsqyJWaUG45owYP9TEUk6tDCMpQjv042bqwXYzvyfPp6fdWlneNbM9eQ2uLF+zu7vd3o23eondI+IM7c6aI/28sfrpjycl/Uz67UJZb47q4DS/GReJEiidIOIBQbGg35QJ4gdaKp6GEtVU9vtgDoArGzp/OvPDupH77z3w/+sJ/7+aYgewMmY3iq9c58v5cbs1W34wLQPJMT4/CijGRxlRCeaHYcYaowOqdFCO7xQTI4ipcfGtP5G/jtwaaxir4CKo8q89V62bL8+hG8elkTokgqaoG6kY0SLhmL/GqJRKy1gIMM7zP+lkGn9Dad9vz8afizlgwicKCSNcMXxPhjFWGmlCaiSnCaXlulZ+7tp8NS/b7XPwYiKWSKGI0PhIrtADzSUlyheJVNpa34+crdunNu5Zu7inzFPygKf493Gevn/F3bfWns1vdQ6/pWGMKxUQE8Qx4YmM0OUoJQpV6AsWGyvjrNZkemvA0Xzu9147v7faf5jcZz6tDgzzZH9utn2Wwg9NhJ9CqZQh5knIiYpFQGjohzLlNI6jjO+jzO9WVitdHX25ldcQlwPlPKEL+ZrV33HjfjvbKr4/mft3vl2uxpT5JFZaEW6pJDqSAQnxzRebGNNc2un5M8krwF6r/havUaNGjf8TfwE='
    'DoGv4.pow' = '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'
    'exmfree.pow' = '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'
    'hybred.pow' = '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'
    'intelboost.pow' = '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'
    'jdn.pow' = '7VpdiF1XFT5z7ySZJJPkNpkkk9imtyAYxN3u/58XbWnQ+lIitTVCH7J/m/RnHNIgLYU6L9o8CAbsQ1BRHwrWJ6MgjC+lrT7UKhIVJZWCAQVHQUjxofMW1z7n3sm9k3sy55Lii2e1N/vcc/Y951tr7bXWt9eZc/GpNFMURf78+Fuf+NHn3np/Jh93i0rycT8f4Or4ToXYlzBCH9y1+q9/nzi4/4dPbP6e59BN5849d/65opWPXF5++4Hvt1ZopZVWWmmllVZaaaWVVlr5/5Az7uxSedCbfP3CjRs3lp75VHHv/S//Y+2N98sWAJy6MT+4fqlffe/A8RpcvTS4/sjg+iJ85gbHH4dP8DLREBMyJmDEFSbIWqmQEsQEaQOJype/g3s8/0x1v/x5AD5Xyn7E7DdXYfzV4J4L8OkUrxU7Sh0WiyPwbaZTXtqW+xb35eOjGUWxcsv5CfP7NfPL872F4jPFvmKmaoRs25//PbpQPnnCuZXBubKVMnp99Pgq6PnVZ3YDimKlKHXJOr7WORGf9+fOLp8/+5Wlsu9SzZsvbXllZjivKD577mxcCs+++Kh9Ln7w29lvr8G8p4tQZKcuFctFhP/AjMV1OL8CP3h9ZtSv/eLLn9zz06Ffs56zQ7/OVn4c+nuzX0cl+xVjQmPkChnMCeJOBGScUkgwkZzVjnBOiwGOZ9NMsbi9KBg2YRKO9ZFG042BZH1PdW+ur+H1u0cwZxxSMR2p5yhqKxC3nCJHpEURcxyVNErIWD4D7rHercY3Z4f23ZvvVfphtrTvzqcfevixeP782aWnPr8U4gvvdibPe69zYmxepecc3B936+09Sc98ar2ztZ5BMiOIBsWEDIgzLpC2CZQ1idHkqCTYDPU8va0aL26vxlM7xvW9smOoxxNPjes7150Gd9HAP8F5EynTSIZoEDeRIUN9QNpTxw2XjqtynVwt18lssdKpfHqmW+ncn63usQZj8kaM6jGz4Y+iGNfjjx9Oo8e1BnrkZ9vEwfSwrGC9gxM0ExaBNwgjgFDjWBTjdr6J7+KRcXz9bl08DiEud6aMx6CCs5EiTg0HkNQiCMOIqFRKRc219mG4Po7vrMbrg3F5bvJ6vbBtsr3WGtgrx7qPxiEXE+AhxEAFoJD8tSDJEZpw4vX2OtF9aFN81dlrEr7rDfCBF410wSGCMThVBYksDQIlFWiwFkAKUo/v9OVxfI/7yXnii6vj81yt34emxrun8zuEljfJaoStBT1IzOsSLG6Ui5RTrxPFdfloZcdk+/W2b20/KkKyhBskQoD8r5hETliX0zBTTjhNtNpsv5t2+W4j/9bhKxrgU85zS5NBQSePOJcGOawcYiw6pYW13uJhPFzcVY3vDOLh9J463JvzDPv9NLjnGuA23HoZqEGK+Qj+tBJpbBKSTDJnKYF8GevtuvvxcXw/eWnyPHNH9u/t3FoP65KnwPEQk1gj7iEfGR4tIoo4HIPg0rp6PTbb+dj5afAtNsDnAnMq11MsNfDSYCBurKMokgCFyUI6l2W+fLOsS9uK9R3Vmr80V62tkzsrXy3uqnRd3VXdczKf7hfPfuH2eSvznZPzDeKOi6AFUC5mOIN1TYECYCoQYVZpnqQCFjbKu1aA51PAN2rn7Rt2ftxv4jv3lzxp97hfOiN+Gec93/hNfg4G2xyfv72+naFCe6fMb1YxxUFfYhj4CQob0gF4pqMuOmcZhnxT99zT85PXR7/B+uA6Sqcg+gROwCuVpsiKwIHfOqcTVpFSOcwfi3ur8cF9TdfzW7+cBu/JPQ14Fo9GJ0aQSAnyho8EKi98JY5p+J97XPHDtXJddIqr85WOF/ZUv22G+9Ov1Pl3yFvwvin9GyUmBFwLGwcyiEPg7ogKaqR0NmDB6/z74N7J9jrVxF4C06RiRCR44HMxBfAvbGISBm6XhIfHitE4Wt1b/WaynfZ/b9xOf5/Zyk5rU9Z5rqWiCXi0ssYC/4RUpV3SiEE2cBH20pHHUbzLd0FeUljmdbl2V7U+ewcG+/9e/f5/+Pvj9xUFYQGP6ku3yBu4V+mYsa7DMU9G9WDTC6Zka+AA2PPLSXY5s68mTpvkw1xn4EFIRAvkV2OCNCUM7AJsGBNrmQm3y0tDf1ybct1m3UjUBsXogHdxIYDahohMFKbcejKu6p673qvhrfsa1FXwqZSCQRaUwGswMD9DcEQWCCt3EOcqis11tVMbz7/48xDf114Yt8vQJRePTmeX7GsGhR+84CAPaQpUVPrMEJ3ETnEcMK6zS29/zf64gV2w9DYkMITkMfsDKrs2VCEflUsGR8fExv7nnQMD3rcwbqewYaevd+r4URO8xYGPBO9G3wIfrMYzC9V44VAd7lfvCPdcA9yEWmwd5yhFCrwuWeDVLEeAkzxxbiS2sp7XHXl7U55cmDxv7U/j877TmUaPyw30YFJqlUxEkeW+UXAJOSgFiAgwvSZeasnq9fjZHdl5tQk+h3ngUJWIz/UpUYasIx4FwpjSxHgoAZvxudvYOa+bK4N19PpiNT5yZDrcbzbAzZ2hQQmNhIXQ57DbR5YrjDQRQWkbIyGmHvcrT47j/vWG3/8i/7aS/1btdvhOHm6AD+g9JoIiFQTkT6Md0jpSxHJLjRlqqb8lf144MMT37i1+L/sph6fMZweb7F8p5VoziC4POIMyYELYB2pgwwDfu0HfvGmclf4/XFcX/vrq+PwfXM7zczN/Un2ozXuHGuiVKLCrZFEi2Of6ABoKIKvRMBu1SFw6Ua/Xe7Vx1wTfXAN82rAQY26cuZhyPwWWrvG5uSECNtQYyW+xe6itr/9cmQZf72iD/gBz2klIVFgayL8BUoKJkcNXDiweY6+rOjfZfvd9OI5vV7fkh0ems+N6gzjL7Es7TRANAniA1BrZIGH/zyhnTACF4WX+Wi755r7iwv6qJuoD1Xj9QFVrVheqXH3qYJUTe4eqHHP5UBXLpw5XsYIXq7V1ZbHy4fKRylaLRyss/Y/BGBm7BKPnQj8IgH2KoW6//vPVhaWt8s3xxQZ2gGeq3P/GAbaQnHCJLBRJyOgQyCZAavRjPLGJ/fXdWz8360g8bAC1sQ5xYRTsq6hDxhuf6zeG7e3mddJ/dLhOnvzD+DoR5Trp3T0dzmtNcIIPLOwzUH5XAzhltg+FzbbBWvoAJkq2HueL/xnH+XCJc7UGZ7+4+XfOj9w7Ha/NexdnREJJKZn7iRxpDzQcSyJV4th7Y+r8mPc+E+P9WAO+pay11ECVcrnf4wxH1sIOn4kkeYBDEjd44uvHBv38e+vi/7HupPq1ds90uK/e04C/eOw8pgR5DVsUHrEClyqGpCPcO++oq/qY+c1r7kecvqfSdfFY9dvJ+J/sNsn/dbivNcCtIzCrTAmBAAJu7SmCUityvGLOXdTaqpvvq7q34L5yrLrH8P6T9fjdl8b1iN0z/8v3//2t3v/fGjfDfXK/N13chKgZ1E1gr0Lm/GcTshDZmXZTn/s7NNibdWC+fEeX3y3nd0/5ndbq9updTe715ncdy7urHmjuleXeYO4B5R5S7iHcru/Q71dYmtppoh36Nf2mXoM4hhxntIZ9k+JQDxW3+VUYLC7pAJYNmFld9gD3tn+j0korrbTSSiuttNJKK6200sqdy38B'
    'kaisen.pow' = '7VpNjBRFFK6Z3RmWn10GREXCYUg4Wkl1V1VXVeIPyoaAJoRoVNSDdlVXyQZYyLgq3MaL7kEjR0Ji5EDMetBAognGCwcTuclFIV7EC8FoEGJMiJqsr7pnZmdmu93ZqCf7y/ZMV3V1zXvf++rV68627CuughDyx5Ynzt3/wo3vKv58DGXw502UfVTQP8em+ff+3PfUL5s+fVN/+/vPb80Pt/2YzUN9raNzR1GJfx0n6Y+flCyUKFGiRIkSJUqUKFGixP8Dh/TMbHrSyL8+v7i4OHv4QdS689afz9/4Ln0FAF2LE53rpxtZu+ob8HG6c31v5/rWzuGxE46ASB6RJMDWhAlmxCkso4BjEmgdaCGJE1F6H8zx6uFsPn/cB8eV9H3E+DsX4fvLzpxb0p89h9akPmxFD0CrkhqDav69xQ5/vi21oL2sP2d8s2B82t/Ygh5FG1ElexFS2+w/t21Jfzmnr93pS1+l9F/vP78Gfr5+eH3K0UIlpRB8vNCatq+a1szxuZljs2j712eq12HcHnQMtVATHUC74fMYmkVH0EkY/9nnF1rZPBtQHdq3e/Pc/GZPa8bOJkdO7o+PWj/PbRjn7+8a5tttGH+50h/vJtpx9qW3f7uexbuJlt79NMay+HZ1MBzvfvh4ExKE1jKBFWEBZponWGkhMKfc6VjqgLEQdew44iqoMY5QqFyUZ0ejujT3Yge+6/jYku6617fDMd5nRySotKFh2MqYYxazEOsgirEljFgRKcEj22/H6Wp2T8brlJ+rjTpzemMe2/20nZubmX1l32xiT1xdyB93dWF6YNz7Kf9NsHfv2Gh8z1dXx3dIpVEulpjEMayvwCZYUsewEtqGLDTShaTr58EaGFvLYnQX2gv1fHvaY8t59xfOj6/Mu4+lCRINqzyJMZOGY+Wg6UIdCR04xpIY9dZBxt9DfTwP8vfsR97O+fFi3vL0cXcEfYSMJ5KDRKliFIMoQR8k5DigsZDMRQJU26+PXZAAaRQob8/Fiaz/0jqEbsJBjOH9/lR6/nxcHdTNoN/VQr+/f7Hr77tnJmsv3Fjyt7sk9q5ZpU5iQQUDfwNFCfhLQiwTWJc61FbrmBIZ03599uf/hVq+HiZG0AOTNtIijjAnDtahkCGOecIgH2gtHRE2DNP873l9eU32fX79IE9L6+sZM8jnw5fzeCqy93R9ZXsTZpV0NMDcOYuZsQHWFpqBphL+mCFE+bE3U11UUbOe+Xilnt2bb/evaFgHK+UBUltdfBlzVFsT41gYiG9ELFaJA1FrqZWyxOg46tfzXdjHKTNi2N6x3HwHsYY+wYPcPD2/Jp/vXbWV+fZrylAwNHY6hDztDKxDq7AVzjoqwsTSaDhfLK2bL6rTBbze+9Ugr11JbJ1cHa+ccUpDHmAJCwXyWQipFRIcKFlHRAtGEkKK8vr1ifz81Fy3Mi8+p+gI9lFIpg7iSQWWKohxYg3lhgaSSzrMS9Lj5acPB+N3q5o/7tYy/rw+rqyFdbi2eL8q8mtv7V/xi3V1emADQic2ZPdMoOV5Nincn/c/mT/u3UcG/f2jOqp//sLZEfIHS0JNAh5ikXCDmZKwE0IhgimjoCQVxqHhxXFbuDPoxwfn+8fN39Mdh9nguMdFnu6L4rQwgv6koom10mKQvfN1BYE4mQhrzhOiQqUiZor9mI0H7avX88e1jg3G4we0Gj/akyv7oQ0nVDqBQwouMBURWL9QmVAa69hxRbn15qBLaV6soYNrM52Rzr7eWJ/F9Nr6jJOzG7I5h3NFvn9E5q2veZjr4OTg+hrOV919/tDG1eUrn6O14g47ISLY5yOGoQajmERBJBwDl5Qq+t1Tk/k8X58aIY8bog0JA2wkFKPMEoFjJSiOoOI32kCZIXr1dht8WtiY3ZO/X5q5Qf288Vx+vfhaa3pIZ37+U2Dvxalifov8bI/gZ5zYhFuoYrQiCvJXoLBSTGHHExEksWdB99cHE1OZn7ensnv7/djZ86NeH/R3Vzt/nJmb/hteKn3793TO/t17/m+s9Py/XI+9/wWYWJ0eFVcR7OwRVpLD+gtcgmNDLcjTAC0kdglL+Tqb8jWRPvP55xP/DOKfbS6OZ7W6r+l8DetrDV/r+Jzg92YfS6/5ZiP7raL3Hrl+NQqeLzeNoHeonaCwcljFETx3aWqgnjZQT0eRolpIY11vH2uArVc2Zve2p8p3UCVKlChRokSJEiVKlChR4r/HXw=='
    'khorvie.pow' = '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'
    'kirby.pow' = '7Vg7bBxFGP7v5bsYCxLkwkQIHRFFeEyyuzOzM0uDkBMEQooi0aT0PmaTk+3L6WxM0l1JQZECCeiQQOAOJKTIEo3FQ6K0EIU7IhoQEq8GmQbzz8yefbfsYltJx37S7M3O/Pvf/33z7Zw9Q3U9rQGAbltfNv767Yvdmu43wEL3u7pz2vbvFx99+87PP1z45cwn52Hu6b/PPJu/1zEf58aGq+urUOGB4y794GKlQoUKFSpUqFChQoUKFSr8P3Aj6vUh+/++CG/u7+/3l5+Dz/+c/VGfDegxHNofnw/Ilr2vY38JL+9m8y9n8wvYns/6T+n4DKTgMoZ5DnOsLdt8us1h2zHnEc23tvDzqyznPLY6fAhtw2EBHsO7Wt1MtfS5xZO6f1ZXAaN/jRfEd0vizfjpeXgBHoGaPQhpPaqvZ+fNNxeMjbIxI9Xk/GR/F3luLD9kNNqsaS72nOWSWouHvcF672Zfra/3+u9j3ACGcBM2oAcJKFiDLqxCCLfwfhVex9aFAY4PIcWooZnrQ4wjUDpzwRRyBXu2jjl4Bu+d+mEdLw17qp+s3L4Srpo6djDuVfzGIURwG/NexYxvmNxXYcXk7WKFLmb28Gkffsf4ESbq1Cf91IXv7tx94tfMT104PFsaNKx/xj7L+2kS2k+O43pKMUECh7mERTwhQSQE4ZSnUSgjlzFdiKlj0EQvNe0zRXUM6oe59zPooZ3Goa/H849ja07U4QsqlRczomTICQuZRyLXD4lymKOEHwjuq3EdK2kN9ur2Gav7wzrXCLKcNdTtxcXXjN7XX+kn6haH4rhFuDQVR6zeWO9m47/1LuL5U/1onh7jieQoNQ0YJSgu8nQ8TlwaCslSX6D6Y57fzOAnNieO+R7eb7VhikftgMe5HN9zU3H1CV3yfMf8vv5sml87q3mvczI/ccYp9bhLpBcpwqTHSODH6CwR+U4kmJM4DmTv7UraMJ7RfrrXsNpsN22O6f1zWv/tZrH+52eO1l9rGfno99hNUsJ8KogM3JAkKqY8pq7kkgJM65wc6DfI6bxYEpfX2THruYt7PcycnNe15gPhxcx6Yo5rHeuvO7jI8pR9tpjHezm+MyV8Icc3PjY/PXHjGPxYFHiJ4JLwEC3FJDosZMIh0uWJkKFSrhuUr9vmH9M8vn+7OM7N8fVPxOPTY/hPRJ7HpKQkonFMWCICpBCkRFLBXO7FkRJxOQ8nV593Ih9tHaM+GdBEKakIvr7oI1ehxEHsk4jzxAm8IPCZqW/bvL9tWGpZ/8hsn1po27W617ZcRx2bcwl9hjte3JkFiGLulOk/7aPLJ9IfZo/mp2uQceQTPw1w//U8QcJECqKCkKZKxY5M3Lz+rYP6Luf0l+Z92j0Fhfto2TrsHKNOrRGVqSAexSVgge/gPpqEhNIwClMeUK6Scp+EuTo3SvezvN7m9w/r25y1tXRb1d/4FSpUqFCEfwA='
    'kizzimo.pow' = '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'
    'L1 Final version.pow' = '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'
    'lawliet.pow' = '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'
    'llg.pow' = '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'
    'nexus.pow' = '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'
    'powerx.pow' = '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'
    'rek.pow' = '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'
    'ryzensnappy.pow' = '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'
    'sapphire.pow' = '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'
    'vtrl.pow' = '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'
    'xilly.pow' = '7Vg9bBxFFJ6zz/Yl9uUHWRAiikNCgiKD5m93ZyQEiYhQkBCKFEVKO7M7E59in8G+ELu70lWUCoUuSBRukKBApEGKEBKIyhVyFaVMQZGkSpXjze6evXfscWdBA+w7z3n+53tvvvdmbjbsdVdDCPn0sP71z8+a+zWfn0WZ+HzLZ05l+b8rT59+effh9u+nb7+y8+3pH2+ujpZ9n2cjdRtr3TVUyT8uP3z02xeVFSqppJJKKqmkkkoqqaSSSv4fsmLaHZT/vi+TnX6/37lxDn2uvrv9tLmfPgFAVb+Rt186kZVnIH9tFqG7efulvP0MpK08/wYkSjLBJV+50HQczLF5I5vPp5cg7aXvEfWd+/D/p3zOZUgz6Cu0kOpwBr0KpdpM2jTn3y1e9/mzHgXq/am+pH9rTP+0/tQyeg+dRLXsIWTOY0Jnl9OVS+p6eV36lFJsL+b3Qc/PbiymNtqteV2yd5aLdjPeaH/Sba93wgQL3oN+V9AqaqPraAV1UQsZtA6fzTTv0Abk1yDXhVabtvqeLZi3DaNW0bm013qaX0e3oLSOOmn/W9CjCx8Lc7TQeRhB017bUHoH8dzOGc4lxCB/eeYQ5wcbbdtJVrc/1mv2CfDj+Yt+/1q+5jZ6E/C10GV0E/B47HFa8uv71S5DnUad/6BX9ftPwF49MNBbM0U/aqEXL3//6cCPWujwTW2lnvnNwL9G/ago3o/ATZi1IsKKCIqFCRKsTBThgAfOaGmoEH6rkMex6mpIziFkEm7KcKzMFpFn4hvu1Q/9edD+GqR6AUcSchVQqbENUp6KAEvtGDbKceYMCylRRRxPZrMxGZ9O+Ll6KJ/Tr3nh/Su22213rn/YSSw4xXPot1WfbL9Hs0ezH+MyVk5LTLQG3NQmWHInsIqMZYLF0jEywN2bB9+cz2zu8dxZLMezWy+34/7cZDv6vYm8HUkoCRaJAjzaMGxpwozQsSRhcuiHk+zW7nic38wd4lx9d9huozg9TVtT4GQiSGQAlONKcAwkg60mLMCU60gKF0bAwuJ+/3IM9jsgzJfPHweuHc/m8Ph2m8P61A706fdHeVDeT8iLQ/2oHqdv7oZot3FEnuiIRwL0pYrDvgjCsEzAzwwz1hjNidS86N/Fdffmx9i5MdnOQtrQRDrEAXEBFpFkWAeJAP82RjoSWcbCgZ0fwHyPG9mYcn4IN2xPOtb/Lo7wyM+/B4fr84XhODaNng8WpogfwirpOMWBcxaL2FJsLBSp4RL+REyy+PE45dMMurSQ6Uka2dgx+tJhfdnU+o7jzyDOXJs/In8AKqVAHQjMNPdrSwRmAVNhaHRCAlH0l124T/GYmHK8V+NhvL++7e9hgQh4Ge5Tx8r3ZWV+in0Bn3WRtZgmcYSFdQnwDw4ZR4QJXRAD7GB8PLoaXxjBWd6P42F9NtEk+/cWj2Z/IcOIOS5xpJWGcxJCqjROYg5RzFiqEivsOF7fOV4ez8k0cdK4mAmncGA1w0ISiiWjHNY12hKqNVdJcd8bi9mYop3qB3baGInvBk2Kc3eaR7OT5xBngUdpwA8lg6MwjIGxkQmJiQRJCBlnp/uL5TxrNCfbiRsiEgHsorHnmWMca0NjnFDOI0lVDFs2sNNd4HPrZDZm2vvDdH6fzX9/Ce4RS+PjXJmevmFrCn+SiifWSovBvM7fNwiWKg6xAaciiikVirgY58hSpueZZja2qEfyF3oc4Lbl/rNz7Gi8iAIaGhU47KIohPMvFFjGAYdrCg0jJ0gcqzQ+30txN9K7pL8n+buQv2M9msvOe39G+LPUxyQfE71ved/0NvXc22tma427UZfp5ceU8W53aQreQYyNCaM4lnAJFJZEWKuI4xBuzrGJ4XiP7PT3LeDGv/SXyh8='
    'xos.pow' = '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'
    'Yuki High-Performance.pow' = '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'
}

### Startup ###
try {
    Start-Loading

    try {
        $script:Pool = [RunspaceFactory]::CreateRunspacePool(1, 2)
        $script:Pool.Open()
    } catch { $script:Pool = $null }

    Start-BgJob -Name 'Activation' -Work $script:ActivationQuery
    if ($script:PrefetchSpecs) { Start-BgJob -Name 'Specs' -Work $script:SpecsQuery }
    if (-not $script:Jobs.ContainsKey('Activation')) { $script:ActivationStatus = 'Unknown' }

    $userName = [Security.Principal.WindowsIdentity]::GetCurrent().Name.Split('\')[-1]

    $osInfo = Get-CimInstance -ClassName Win32_OperatingSystem -Property Caption, LastBootUpTime
    $osVersion = $osInfo.Caption -replace '^Microsoft ', ''
    $script:LastBoot = $osInfo.LastBootUpTime   # Cached once, uptime is computed live from this

    $timezoneDisplayName = [TimeZoneInfo]::Local.DisplayName

    $domain = [Net.NetworkInformation.IPGlobalProperties]::GetIPGlobalProperties().DomainName
    if (-not $domain) { $domain = (Get-CimInstance -ClassName Win32_ComputerSystem -Property Domain).Domain }

    $ip = Get-PrimaryIPv4

    Show-MainMenu
} finally {
    if ($script:CoreIsoUrlFile -and (Test-Path $script:CoreIsoUrlFile)) {
        Remove-Item -Path $script:CoreIsoUrlFile -Force -ErrorAction SilentlyContinue
    }
    foreach ($job in @($script:Jobs.Values)) {
        try { [void]$job.PS.BeginStop($null, $null) } catch { }
    }
    if ($script:Pool) { try { [void]$script:Pool.BeginClose($null, $null) } catch { } }
}
