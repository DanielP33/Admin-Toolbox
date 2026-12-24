#Requires -Version 5.1
[CmdletBinding()]
param([switch]$Analyze)

$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$toolPath = Join-Path $root 'Admin-Toolbox.ps1'
$helperPath = Join-Path $root 'Allow-Scripts-Safely.bat'
$readmePath = Join-Path $root 'README.md'

function Get-ParsedScript {
    param([string]$Path)
    $tokens = $null
    $parseErrors = $null
    $ast = [System.Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) {
        $messages = @($parseErrors | ForEach-Object { "Line $($_.Extent.StartLineNumber): $($_.Message)" })
        throw "Parse errors in ${Path}: $($messages -join '; ')"
    }
    Write-Host "Parsed: $Path"
    return $ast
}

# Parse source only; never execute or dot-source the interactive toolbox.
$ast = Get-ParsedScript $toolPath
foreach ($testScript in Get-ChildItem -LiteralPath $PSScriptRoot -Filter '*.ps1' -File) {
    [void](Get-ParsedScript $testScript.FullName)
}
$functions = @{}
foreach ($node in $ast.FindAll({ param($n) $n -is [System.Management.Automation.Language.FunctionDefinitionAst] }, $true)) {
    $functions[$node.Name] = $node
}

if (-not $functions.ContainsKey('Confirm-ToolboxChange')) {
    throw 'Missing explicit confirmation helper.'
}
if (-not $functions['Confirm-ToolboxChange'].Extent.Text.Contains('^\s*(y|yes)\s*$')) {
    throw 'Confirmation should accept only an explicit y or yes.'
}

$protectedFunctions = @(
    'Set-DnsServers', 'Set-BluetoothService', 'Set-DLSSIndicator', 'Set-NISMode',
    'Select-ActivePowerPlan', 'Remove-PowerPlan', 'Start-PowerPlanImport',
    'Set-WallpaperQuality', 'Remove-PowerShellHistory', 'Enable-ContextMenu',
    'Disable-ContextMenu', 'Set-SpicetifyContextMenu', 'Set-SoundsContextMenu',
    'Show-ShaderCacheCleaner'
)
foreach ($name in $protectedFunctions) {
    if (-not $functions.ContainsKey($name)) {
        throw "Missing protected function: $name"
    }
    $confirmation = @($functions[$name].FindAll({
        param($n)
        $n -is [System.Management.Automation.Language.CommandAst] -and
            $n.GetCommandName() -eq 'Confirm-ToolboxChange'
    }, $true))
    if ($confirmation.Count -eq 0) {
        throw "$name is missing the confirmation call."
    }
}
Write-Host "Confirmed static confirmation calls in $($protectedFunctions.Count) functions."

$helper = Get-Content -LiteralPath $helperPath -Raw
if ($helper -match '(?im)^\s*(?:reg(?:\.exe)?\s+(?:add|delete)\b|(?:powershell|pwsh)(?:\.exe)?\b|start\s+)') {
    throw 'The retired batch helper must remain a read-only notice.'
}

$readme = Get-Content -LiteralPath $readmePath -Raw
# Allow only the documented, opt-in quick-launch command, with the risk clearly stated.
$quickLaunch = 'irm https://raw.githubusercontent.com/DanielP33/Admin-Toolbox/refs/heads/main/Admin-Toolbox.ps1 | iex'
$evaluationLines = @($readme -split '\r?\n' | Where-Object { $_ -match '(?i)\|\s*(?:iex|Invoke-Expression)\b' })
if ($evaluationLines.Count -ne 1 -or $evaluationLines[0].Trim() -cne $quickLaunch) {
    throw 'The README must contain exactly the approved quick-launch command and no other download-to-evaluation pipelines.'
}
if (-not $readme.Contains('downloads and immediately executes the current') -or
    -not $readme.Contains('recommended [download-and-review method]') -or
    -not $readme.Contains('## Download, inspect, then run')) {
    throw 'Quick launch must retain the execution-risk warning and manual review instructions.'
}
Write-Host 'Read-only batch helper and quick-launch documentation checks passed.'

if ($Analyze) {
    Import-Module PSScriptAnalyzer -RequiredVersion 1.24.0 -ErrorAction Stop
    $findings = @(Invoke-ScriptAnalyzer -Path $toolPath -Severity @('Error', 'Warning'))
    Write-Host "PSScriptAnalyzer findings (advisory for the legacy script): $($findings.Count)"
    $findings | Group-Object -Property Severity | Sort-Object Name | Format-Table Name, Count -AutoSize
    $findings | Group-Object -Property RuleName | Sort-Object Name |
        Format-Table Name, Count -AutoSize
}
Write-Host 'Static checks passed. No toolbox actions were executed.'
