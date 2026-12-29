<#
.SYNOPSIS
    Records on the state branch which packages passed or failed validation.
.DESCRIPTION
    Environment: GENERATED_MATRIX and VALIDATED_MATRIX. Expects the state in ./.state.
#>
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '../../modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force

$validated = @(($env:VALIDATED_MATRIX | ConvertFrom-Json).include)
foreach ($package in ($env:GENERATED_MATRIX | ConvertFrom-Json).include) {
    $state = if ($package.PackageName -cin $validated.PackageName) { 'VALIDATION_PASSED' } else { 'VALIDATION_FAILED' }
    Write-Host "$($package.PackageName) $($package.version): $state"
    Set-PackageState -StatePath ./.state -PackageIdentifier $package.PackageName -Version $package.version `
        -ManifestHash $package.manifestHash -InstallerHashes $package.installerHashes -State $state
}
Save-PackageState -StatePath ./.state
