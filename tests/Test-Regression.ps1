#Requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$tokens = $null; $parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile((Join-Path $root 'Admin-Toolbox.ps1'), [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw 'Toolbox parsing failed.' }
$names = @(
    'Test-QuitChoice','Read-ListChoice','ConvertTo-NumberSelection','Test-DnsAddress',
    'Read-CustomDns','Format-ByteSize','Get-BytesSha256','ConvertTo-BatchText',
    'Invoke-DataMenu','Show-MainMenu','Invoke-Elevated','Invoke-AdminMutation'
)
# Test exact selected definitions; never dot-source the toolbox or run its startup.
# Every external operation is intercepted. Only deterministic parsing, formatting,
# menu construction, and synthetic script text can run in these tests.
$allowed = @(
    'Read-Host','Test-QuitChoice','Write-Host','Start-Sleep','New-Object',
    'Clear-Host','Test-DnsAddress','Show-Notice','Set-DnsServers','Write-Batches',
    'Show-SystemSpecifications','Start-Process','CreateAndOpenCoreIsolationURL',
    'Show-EnergyMenu','Show-NetworkTools','Show-Changelog','WindowsTweaksMenu',
    'NvidiaTweaksMenu','Where-Object','Update-ActivationStatus','Write-MainMenuScreen',
    'Read-MenuChoice','Write-ToolChange','Out-Null','Invoke-Elevated'
)
$dynamic = @('& $StatusBlock','& $selected.Action','& $selectedItem.Action','& ([scriptblock]::Create($ScriptText))')
$defs = @{}
foreach ($n in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    if ($n.Name -in $names) {
        if ($defs.ContainsKey($n.Name)) { throw "Duplicate definition: $($n.Name)" }
        $defs[$n.Name] = $n
    }
}
foreach ($name in $names) {
    if (-not $defs.ContainsKey($name)) { throw "Missing definition: $name" }
    foreach ($command in $defs[$name].FindAll({ param($x) $x -is [System.Management.Automation.Language.CommandAst] }, $true)) {
        $commandName = $command.GetCommandName()
        $isAllowed = if ($commandName) { $commandName -in $allowed } else { $command.Extent.Text.Trim() -in $dynamic }
        if (-not $isAllowed) { throw "Unexpected command in isolated regression function ${name}: $($command.Extent.Text)" }
    }
    . ([scriptblock]::Create($defs[$name].Extent.Text))
}

$script:Checks = 0
function Assert-Equal {
    param([string]$Label, [object]$Actual, [object]$Expected)
    if ($Actual -cne $Expected) {
        throw "$Label - expected [$Expected], got [$Actual]"
    }
    $script:Checks++
}
function Reset-Fixtures {
    $script:InputQueue = New-Object 'System.Collections.Generic.Queue[string]'
    $script:Routes = @(); $script:Messages = @(); $script:Notices = @()
    $script:Dispatches = @(); $script:Changes = @(); $script:ProcessCalls = @()
    $script:DrawCount = 0; $script:StatusCount = 0
    $script:ExitCode = 0; $script:ProcessThrows = $false
    $script:IsAdmin = $false; $script:PsExe = 'test-powershell.exe'
}
function Set-Inputs { param([string[]]$Values) foreach ($v in $Values) { $script:InputQueue.Enqueue($v) } }
function Next-FixtureInput {
    if (-not $script:InputQueue.Count) { throw 'Fixture input exhausted; refusing an interactive read.' }
    return $script:InputQueue.Dequeue()
}
function Read-Host { param($Prompt) return (Next-FixtureInput) }
function Read-MenuChoice { param($Prompt,$Poll,$Redraw) return (Next-FixtureInput) }
function Write-Host { param($Object,$ForegroundColor,[switch]$NoNewline) $script:Messages += [string]$Object }
function Clear-Host {}
function Write-Batches { param($Body) }
function Start-Sleep { param($Milliseconds,$Seconds) }
function Show-Notice { param($Title,$Message,$Color,$Milliseconds) $script:Notices += [string]$Message }
function Set-DnsServers {
    param([string]$Name,[string[]]$Servers)
    $script:Dispatches += "$Name|$($Servers -join ',')"
}
function Write-ToolChange { param($Change) $script:Changes += [string]$Change }
function Start-Process {
    param($FilePath,$ArgumentList,$WindowStyle,[switch]$Wait,[switch]$PassThru,$Verb)
    $script:ProcessCalls += [pscustomobject]@{ FilePath=$FilePath; Arguments=$ArgumentList; Verb=$Verb; Wait=$Wait.IsPresent; PassThru=$PassThru.IsPresent }
    if ($PassThru) {
        if ($script:ProcessThrows) { throw 'Synthetic UAC cancellation' }
        return [pscustomobject]@{ ExitCode=$script:ExitCode }
    }
    $script:Routes += [string]$FilePath
}
function Show-SystemSpecifications { $script:Routes += 'System' }
function CreateAndOpenCoreIsolationURL { $script:Routes += 'Core isolation' }
function Show-EnergyMenu { $script:Routes += 'Energy' }
function Show-NetworkTools { $script:Routes += 'Network' }
function Show-Changelog { $script:Routes += 'Changelog' }
function WindowsTweaksMenu { $script:Routes += 'Windows' }
function NvidiaTweaksMenu { $script:Routes += 'NVIDIA' }
function Update-ActivationStatus { throw 'Activation polling must not access the runner.' }
function Write-MainMenuScreen { $script:DrawCount++ }

# Numeric selections: valid order/deduplication, separators, boundaries and overflow.
$selectionCases = @(
    @('1','1'), @('3, 1,3,2','3,1,2'), @('1-4','1,2,3,4'),
    @('2-4,1','2,3,4,1'), @('1 3, 4','1,3,4'), @('1,,2','1,2'),
    @('0',''), @('6',''), @('4-2',''), @('1-6',''), @('1-',''),
    @('1.5',''), @('-1',''), @('abc',''), @('',''), @(',,',''),
    @('2147483648',''), @('999999999999999999999999',''),
    @('1-2147483648',''), @('2147483648-2147483649','')
)
foreach ($case in $selectionCases) {
    Assert-Equal "Number selection '$($case[0])'" (@(ConvertTo-NumberSelection -Text $case[0] -Max 5) -join ',') $case[1]
}
Assert-Equal 'Zero item count' (@(ConvertTo-NumberSelection '1' 0) -join ',') ''
Assert-Equal 'Int32 upper bound (single item)' (@(ConvertTo-NumberSelection '2147483647' 2147483647) -join ',') '2147483647'
Write-Output 'Number selection: 22 cases passed.'

$dnsCases = @(
    @('192.0.2.53',$true), @('0.0.0.0',$true), @('255.255.255.255',$true),
    @('2001:db8::1',$true), @('::1',$true), @('::ffff:192.0.2.8',$true),
    @('fe80::1%12',$true),
    @('192.000.2.53',$false), @('010.1.1.1',$false), @('0x7f.0.0.1',$false),
    @('127.1',$false), @('256.0.0.1',$false), @('1.2.3.4:53',$false),
    @('192.0.2.53/24',$false), @('localhost',$false), @('1.2.3',$false),
    @('2001:::1',$false), @('[2001:db8::1]',$false), @('fe80::1%bogus',$false),
    @('',$false), @('   ',$false), @("192.0.2.53'",$false)
)
foreach ($case in $dnsCases) { Assert-Equal "DNS literal '$($case[0])'" (Test-DnsAddress $case[0]) $case[1] }
Write-Output 'DNS literal validation: 22 cases passed.'

foreach ($case in @(@('q',$true),@('QUIT',$true),@(' quit ',$true),@('quit!',$false),@('',$false),@('qwerty',$false))) {
    Assert-Equal "Quit '$($case[0])'" (Test-QuitChoice $case[0]) $case[1]
}
foreach ($case in @(@('1',1),@(' 5 ',5),@('0',0),@('6',0),@('q',0),@('',0),@('2.5',0),@('2147483648',0))) {
    Reset-Fixtures; Set-Inputs @($case[0]); Assert-Equal "List input '$($case[0])'" (Read-ListChoice -Prompt 'test' -Count 5) $case[1]
}
$script:DnsTarget = @{ Name='Fixture adapter' }
$customCases = @(
    @{ Input=@('192.0.2.53',''); Dispatch='Custom DNS|192.0.2.53'; Notices=0 }
    @{ Input=@('192.0.2.53','2001:db8::1'); Dispatch='Custom DNS|192.0.2.53,2001:db8::1'; Notices=0 }
    @{ Input=@('q'); Dispatch=''; Notices=0 }
    @{ Input=@('192.0.2.53','q'); Dispatch=''; Notices=0 }
    @{ Input=@('256.0.0.1'); Dispatch=''; Notices=1 }
    @{ Input=@('192.0.2.53','010.1.1.1'); Dispatch=''; Notices=1 }
)
foreach ($case in $customCases) {
    Reset-Fixtures; Set-Inputs $case.Input; Read-CustomDns
    Assert-Equal 'Custom DNS dispatch' ($script:Dispatches -join ',') $case.Dispatch
    Assert-Equal 'Custom DNS invalid-input notice count' $script:Notices.Count $case.Notices
    Assert-Equal 'Custom DNS consumed fixture input' $script:InputQueue.Count 0
}
Write-Output 'Custom DNS: 6 isolated dispatch/cancel/error scenarios passed.'

# Check pure formatting and hash calculations without opening any local files.
$priorCulture = [Threading.Thread]::CurrentThread.CurrentCulture
try {
    [Threading.Thread]::CurrentThread.CurrentCulture = [Globalization.CultureInfo]::GetCultureInfo('en-US')
    foreach ($case in @(@(0,'0 B'),@(1023,'1023 B'),@(1024,'1 KB'),@(1048576,'1.0 MB'),@(1073741824,'1.00 GB'))) {
        Assert-Equal "Byte size $($case[0])" (Format-ByteSize $case[0]) $case[1]
    }
} finally { [Threading.Thread]::CurrentThread.CurrentCulture = $priorCulture }
Assert-Equal 'Known SHA256 digest' (Get-BytesSha256 ([Text.Encoding]::ASCII.GetBytes('abc'))) 'BA7816BF8F01CFEA414140DE5DAE2223B00361A396177A9CB410FF61F20015AD'
Assert-Equal 'Remove batch special characters' (ConvertTo-BatchText ' A&|<>^%!"B ') 'AB'

# Real submenu dispatch with synthetic menu entries and only mocked console I/O.
Reset-Fixtures
$items = @(
    @{ Section='Fixture' },
    @{ Key='1'; Label='First'; Action={ $script:Routes += 'First' } },
    @{ Key='2'; Label='Second'; Action={ $script:Routes += 'Second' }; Exit=$true },
    @{ Key='3'; Label='Return'; Exit=$true }
)
Set-Inputs @('bad','1','2')
Invoke-DataMenu -Title 'Fixture' -Items $items -StatusBlock { $script:StatusCount++ }
Assert-Equal 'Data menu action order and Exit' ($script:Routes -join ',') 'First,Second'
Assert-Equal 'Data menu redraws status' $script:StatusCount 3
Assert-Equal 'Data menu invalid selection' (@($script:Messages | Where-Object { $_ -eq 'Invalid option.' }).Count) 1
Reset-Fixtures; Set-Inputs @('q'); Invoke-DataMenu -Title 'Fixture' -Items $items
Assert-Equal 'Data menu quit invokes nothing' $script:Routes.Count 0
Reset-Fixtures; Set-Inputs @('3'); Invoke-DataMenu -Title 'Fixture' -Items $items
Assert-Equal 'Data menu return invokes nothing' $script:Routes.Count 0

# Actual main-menu construction and all 25 dispatch routes, never launching a
# real executable or URI. The fixture reader bypasses actual console key input.
Reset-Fixtures
$userName='Fixture'; $domain='example.invalid'; $ip='192.0.2.5'; $osVersion='Windows 11'; $timezoneDisplayName='Fixture TZ'
Set-Inputs (@('bad') + @(1..25 | ForEach-Object { [string]$_ }) + @('QUIT'))
Show-MainMenu
$expectedRoutes=@(
    'System','ms-settings:activation','SystemPropertiesComputerName.exe','ms-settings:dateandtime','Core isolation',
    'compmgmt.msc','ncpa.cpl','Energy','taskschd.msc','control.exe','eventvwr.msc','ms-settings:windowsupdate',
    'taskmgr.exe','Network','Changelog','Windows','NVIDIA','https://ninite.com',
    'https://www.techpowerup.com/download/amd-ryzen-chipset-drivers/',
    'https://www.techpowerup.com/download/visual-c-redistributable-runtime-package-all-in-one/',
    'https://www.techpowerup.com/download/techpowerup-nvcleanstall/',
    'https://www.techpowerup.com/download/techpowerup-throttlestop/',
    'https://github.com/krisgfx9/Wireless-Device-Battery-Monitor',
    'https://github.com/builtbybel/FluentCleaner/releases/tag/26.11.99','https://github.com/BlueHeisenberg/SCSKiller'
)
Assert-Equal 'All 25 main menu routes' $script:Routes.Count 25
for ($i=0; $i -lt $expectedRoutes.Count; $i++) {
    Assert-Equal "Main menu option $($i+1)" $script:Routes[$i] $expectedRoutes[$i]
}
Assert-Equal 'Main menu invalid selection' (@($script:Messages | Where-Object { $_ -eq 'Invalid option.' }).Count) 1
Assert-Equal 'Main menu draw count' $script:DrawCount 27
Assert-Equal 'Mouse shortcut arguments' (@($script:ProcessCalls | Where-Object FilePath -eq 'control.exe')[0].Arguments) 'main.cpl,,2'
Write-Output 'Main menu: all 25 routes and invalid/quit handling passed with synthetic actions.'

# Real elevation/error wrappers, synthetic process and known harmless fixture code.
Reset-Fixtures
Assert-Equal 'Elevation success' (Invoke-Elevated -File 'fixture.exe' -Arguments '/fixture' -Change 'fixture success') $true
Assert-Equal 'Standard user requests RunAs' $script:ProcessCalls[0].Verb 'RunAs'
Assert-Equal 'Success recorded once' $script:Changes.Count 1
Reset-Fixtures; $script:IsAdmin = $true
Assert-Equal 'Elevated session success' (Invoke-Elevated -File 'fixture.exe' -Arguments '/fixture' -Change 'fixture success') $true
Assert-Equal 'No RunAs for elevated session' ([string]$script:ProcessCalls[0].Verb) ''
Reset-Fixtures; $script:ExitCode = 5
Assert-Equal 'Nonzero exit fails' (Invoke-Elevated -File 'fixture.exe' -Arguments '/fixture' -Change 'not successful') $false
Assert-Equal 'Nonzero exit no success log' $script:Changes.Count 0
Assert-Equal 'Nonzero exit actionable error' ($script:Messages -join ' ' -like '*exit code 5*') $true
Reset-Fixtures; $script:ProcessThrows = $true
Assert-Equal 'Synthetic UAC cancellation fails' (Invoke-Elevated -File 'fixture.exe' -Arguments '/fixture' -Change 'not successful') $false
Assert-Equal 'Cancellation no success log' $script:Changes.Count 0
Assert-Equal 'Cancellation actionable error' ($script:Messages -join ' ' -like '*Synthetic UAC cancellation*') $true
Reset-Fixtures; $script:IsAdmin = $true
Assert-Equal 'Admin wrapper success (harmless fixture)' (Invoke-AdminMutation -ScriptText "'fixture'" -Change 'fixture success') $true
Assert-Equal 'Admin success logged' $script:Changes.Count 1
Reset-Fixtures; $script:IsAdmin = $true
Assert-Equal 'Admin wrapper handles throw' (Invoke-AdminMutation -ScriptText "throw 'Synthetic failure'" -Change 'not successful') $false
Assert-Equal 'Admin failure no success log' $script:Changes.Count 0
Assert-Equal 'Admin error reported' ($script:Messages -join ' ' -like '*Synthetic failure*') $true
Reset-Fixtures
Assert-Equal 'Nonadmin wrapper dispatch to fake PowerShell' (Invoke-AdminMutation -ScriptText "'fixture'" -Change 'fixture success') $true
Assert-Equal 'Only synthetic PowerShell process' $script:ProcessCalls[0].FilePath 'test-powershell.exe'
Assert-Equal 'Encoded fixture wrapper requested' ($script:ProcessCalls[0].Arguments -like '*-EncodedCommand *') $true
Write-Output 'Elevation wrappers: success, nonzero exit, cancellation and synthetic exceptions passed.'
Write-Output "Extended regression suite passed $script:Checks assertions. Real toolbox startup, processes, network, registry and device operations were not executed."
