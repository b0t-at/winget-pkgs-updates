<#
.SYNOPSIS
    Records on the state branch which packages stopped for a known reason.
.DESCRIPTION
    The update check leaves them out until something changes. Environment:
    SELECTED (the generation matrix). Expects the outcomes in ./outcomes and
    the state in ./.state.
#>
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '../../modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force
. (Join-Path $PSScriptRoot 'PipelineSteps.ps1')

$outcomes = @(Get-ChildItem ./outcomes -Filter '*.json' -File -Recurse -ErrorAction Ignore |
        ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json })
foreach ($hold in Get-GenerationHold -Outcomes $outcomes -Selected @($env:SELECTED | ConvertFrom-Json)) {
    Write-Host "$($hold.PackageIdentifier) $($hold.Version): $($hold.Reason)"
    Set-PackageStateHold -StatePath ./.state @hold
}
Save-PackageState -StatePath ./.state
