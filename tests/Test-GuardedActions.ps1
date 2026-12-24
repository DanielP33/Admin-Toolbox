#Requires -Version 5.1
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$toolPath = Join-Path $root 'Admin-Toolbox.ps1'
$tokens = $null
$parseErrors = $null
$ast = [System.Management.Automation.Language.Parser]::ParseFile($toolPath, [ref]$tokens, [ref]$parseErrors)
if ($parseErrors.Count) { throw 'The toolbox source could not be parsed.' }

# Import only these exact function bodies, not the file or its startup code.
# Every command in the extracted bodies must be one of the reviewed names below.
# Mutation/elevation boundaries and all system reads are replaced by test doubles.
$names = @(
    'Confirm-ToolboxChange', 'Set-DnsServers', 'Set-BluetoothService',
    'Set-DLSSIndicator', 'Set-NISMode', 'Select-ActivePowerPlan', 'Remove-PowerPlan'
)
$allowed = @(
    'Read-Host', 'Confirm-ToolboxChange', 'ForEach-Object', 'Write-Host',
    'Invoke-AdminMutation', 'Show-Notice', 'Invoke-Elevated', 'Get-NISRegistryPath',
    'Clear-Host', 'Get-PowerPlans', 'Read-ListChoice', 'Set-ActivePowerPlan',
    'Where-Object', 'Select-Object', 'Clear-PowerPlanCache', 'Get-PowerPlanState',
    'Save-PowerPlanState'
)
$definitions = @{}
foreach ($n in $ast.FindAll({ param($x) $x -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    if ($n.Name -in $names) {
        if ($definitions.ContainsKey($n.Name)) { throw "Duplicate definition: $($n.Name)" }
        $definitions[$n.Name] = $n
    }
}
foreach ($name in $names) {
    if (-not $definitions.ContainsKey($name)) { throw "Missing definition: $name" }
    $commands = $definitions[$name].FindAll({
        param($x)
        $x -is [System.Management.Automation.Language.CommandAst]
    }, $true)
    foreach ($command in $commands) {
        $commandName = $command.GetCommandName()
        if (-not $commandName -or $commandName -notin $allowed) {
            throw "Unexpected command in isolated function $name; review tests before proceeding."
        }
    }
    # Treat newly added direct type references as unreviewed dependencies.
    foreach ($type in $definitions[$name].FindAll({
        param($x)
        $x -is [System.Management.Automation.Language.TypeExpressionAst]
    }, $true)) {
        throw "Unexpected type expression in isolated function $name."
    }
    . ([scriptblock]::Create($definitions[$name].Extent.Text))
}

$script:DnsTarget = @{ Name = "Example adapter" }
$script:RegExe = 'test-reg.exe'
$script:NisPrimary = 'HKLM:\TEST'
$script:NisProperty = 'TestNis'
$script:PowerCfg = 'test-powercfg.exe'
$script:BalancedPlanGuid = 'test-balanced'

function Read-Host {
    param([string]$Prompt)
    $script:PromptCount = $script:PromptCount + 1
    return $script:Answer
}
function Invoke-AdminMutation {
    param([string]$ScriptText, [string]$Change)
    $script:Calls += [pscustomobject]@{ Kind = 'Admin'; Payload = $ScriptText; Change = $Change }
    return $true
}
function Invoke-Elevated {
    param([string]$File, [string]$Arguments, [string]$Change)
    $script:Calls += [pscustomobject]@{ Kind = 'Elevated'; Payload = $Arguments; Change = $Change }
    # Simulate refusal/failure; removal cannot reach the post-success state writer.
    return $false
}
function Get-NISRegistryPath { return 'HKLM:\TEST' }
function Clear-Host {}
function Show-Notice { param($Title, $Message, $Color, $Milliseconds) }
function Get-PowerPlans {
    [pscustomobject]@{ Name = 'Test plan'; Guid = 'test-guid'; Active = $false; Protected = $false }
}
function Read-ListChoice { param($Prompt, $Count) return 1 }
function Set-ActivePowerPlan {
    param($Guid, $Name)
    $script:Calls += [pscustomobject]@{ Kind = 'Power'; Payload = $Guid; Change = $Name }
    return $true
}
function Clear-PowerPlanCache {}
function Get-PowerPlanState { throw 'Unexpected post-mutation state read.' }
function Save-PowerPlanState { throw 'Unexpected state write.' }

$cases = @(
    @{ Name = 'DNS'; Action = { Set-DnsServers -Name 'Example DNS' -Servers @('192.0.2.53') }; Kind = 'Admin'; Payload = '192.0.2.53' }
    @{ Name = 'Bluetooth'; Action = { Set-BluetoothService -Enable $false }; Kind = 'Admin'; Payload = "StartupType Disabled" }
    @{ Name = 'DLSS'; Action = { Set-DLSSIndicator -Enable $true }; Kind = 'Elevated'; Payload = 'ShowDlssIndicator /t REG_DWORD /d 1024' }
    @{ Name = 'NIS'; Action = { Set-NISMode -Mode New }; Kind = 'Elevated'; Payload = 'TestNis /t REG_DWORD /d 1' }
    @{ Name = 'Activate plan'; Action = { Select-ActivePowerPlan }; Kind = 'Power'; Payload = 'test-guid' }
    @{ Name = 'Remove plan'; Action = { Remove-PowerPlan }; Kind = 'Elevated'; Payload = '/delete test-guid' }
)
$answers = @('', 'n', 'no', 'yikes', 'yes please', 'y', 'YES', ' yes ')
$checks = 0
foreach ($case in $cases) {
    foreach ($answer in $answers) {
        $script:Answer = $answer
        $script:PromptCount = 0
        $script:Calls = @()
        & $case.Action
        if ($script:PromptCount -ne 1) { throw "$($case.Name): expected exactly one confirmation prompt." }
        $expected = $answer -match '^\s*(y|yes)\s*$'
        $count = if ($expected) { 1 } else { 0 }
        if ($script:Calls.Count -ne $count) {
            throw "$($case.Name): confirmation '$answer' expected $count dispatch(es), found $($script:Calls.Count)."
        }
        if ($expected -and ($script:Calls[0].Kind -ne $case.Kind -or -not $script:Calls[0].Payload.Contains($case.Payload))) {
            throw "$($case.Name): mock received unexpected requested operation."
        }
        $checks++
    }
    Write-Host "Passed 8 confirmation cases: $($case.Name)"
}
Write-Host "Passed $checks isolated confirmation/dispatch cases. No toolbox startup or real mutation was executed."
