<#
.SYNOPSIS
    Builds the submission matrix from the packages that passed validation.
.DESCRIPTION
    Environment: GENERATED_MATRIX, SKIP_VALIDATION and GH_TOKEN.
#>
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '../../modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force
. (Join-Path $PSScriptRoot 'PipelineSteps.ps1')
. (Join-Path $PSScriptRoot 'RunArtifacts.ps1')

$generated = @(($env:GENERATED_MATRIX | ConvertFrom-Json).include)
if ($env:SKIP_VALIDATION -eq 'true') {
    Write-Host '::warning::SKIP_VALIDATION is on: submitting the generated manifests without validation.'
    $packages = $generated
}
else {
    $packages = @(Select-ValidatedPackage -Generated $generated -ArtifactNames @((Get-RunArtifact).name))
}

Write-Host "Validated: $($packages.Count) of $($generated.Count)"
$packages | Format-Table PackageName, version | Out-Host
Write-StepOutput @{ matrix = ConvertTo-MatrixJson $packages; has_packages = "$($packages.Count -gt 0)".ToLower() }
