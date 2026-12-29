<#
.SYNOPSIS
    Builds the validation matrix from the generated manifests.
.DESCRIPTION
    Leaves out manifests that already failed validation too often. Environment:
    SELECTED (the generation matrix), SKIP_VALIDATION and GH_TOKEN. Expects the
    manifests in ./manifests, the outcomes in ./outcomes and the state in ./.state.
#>
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '../../modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force
. (Join-Path $PSScriptRoot 'PipelineSteps.ps1')
. (Join-Path $PSScriptRoot 'RunArtifacts.ps1')

$outcomes = @(Get-ChildItem ./outcomes -Filter '*.json' -File -Recurse -ErrorAction Ignore |
        ForEach-Object { Get-Content -LiteralPath $_.FullName -Raw | ConvertFrom-Json })
$summary = @(Format-GenerationSummary -Outcomes $outcomes)

$selected = if ($env:SELECTED) { @($env:SELECTED | ConvertFrom-Json) } else { @() }
$generated = @(Get-GeneratedPackage -Artifacts @(Get-RunArtifact) -Selected $selected -ManifestIndex (Get-ManifestIndex ./manifests))

$held = @(if ($env:SKIP_VALIDATION -ne 'true') {
    $generated | Where-Object {
        Test-PackageStateSkip -StatePath ./.state -PackageIdentifier $_.PackageName -Version $_.version -ManifestHash $_.manifestHash
    }
})
if ($held.Count -gt 0) {
    $summary += '## :pause_button: Held after repeated validation failures', '', ($held | ForEach-Object { "- $($_.PackageName) $($_.version)" })
}
$packages = @($generated | Where-Object PackageName -NotIn $held.PackageName)

$summary | Out-File -FilePath $env:GITHUB_STEP_SUMMARY -Append
Write-Host "Generated: $($generated.Count), held: $($held.Count), no manifest: $($outcomes.Count)"
$packages | Format-Table PackageName, version, allowStructuralRewrite | Out-Host
Write-StepOutput @{ matrix = ConvertTo-MatrixJson $packages; has_packages = "$($packages.Count -gt 0)".ToLower() }
