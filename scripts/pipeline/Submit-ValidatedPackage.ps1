<#
.SYNOPSIS
    Opens the winget-pkgs pull request for one validated manifest.
.DESCRIPTION
    Then closes older open pull requests for the same package. Environment:
    SUBMIT_PR (submits only when 'true'), PACKAGE_NAME, PACKAGE_VERSION,
    GITHUB_TOKEN, WINGET_PKGS_FORK_REPO and WINGET_PKGS_SUBMISSION_REPOSITORY.
    Expects the manifest in ./manifest.
#>
$ErrorActionPreference = 'Stop'
if ($env:SUBMIT_PR -ne 'true') {
    Write-Host "::warning::Not submitting ${env:PACKAGE_NAME}: the variable SUBMIT_PR is not 'true'."
    return
}

Import-Module (Join-Path $PSScriptRoot '../../modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force
. (Join-Path $PSScriptRoot 'PipelineSteps.ps1')

$package = @{ PackageId = $env:PACKAGE_NAME; Version = $env:PACKAGE_VERSION; Repository = $env:WINGET_PKGS_SUBMISSION_REPOSITORY }
$manifestPath = (Get-ManifestIndex ./manifest)[$env:PACKAGE_NAME]
if (-not $manifestPath) { throw "The artifact contains no manifest for $env:PACKAGE_NAME." }

$result = Submit-WingetPackage @package -ManifestPath $manifestPath
if (-not $result.Success) { throw "Could not submit the pull request: $($result.Error)" }

$link = if ($result.PrUrl) { "[#$($result.PrNumber)]($($result.PrUrl))" } else { 'not found, see the step log' }
$summary = @("## :rocket: $env:PACKAGE_NAME $env:PACKAGE_VERSION", '', "**Pull request:** $link")

# Best effort: moderators should not see two versions of a package, but a
# failure here must not turn a successful submission red.
try {
    $superseded = Close-SupersededWingetPrs @package `
        -BotLogin ($env:WINGET_PKGS_FORK_REPO -split '/')[0].Trim() `
        -NewPrNumber ([int] "0$($result.PrNumber)") `
        -NewPrUrl "$($result.PrUrl)"
    $superseded.Warnings | Where-Object { $_ } | ForEach-Object { Write-Warning $_ }
    if ($superseded.ClosedPrNumbers) {
        $summary += '', "**Closed older pull requests:** $(($superseded.ClosedPrNumbers | ForEach-Object { "#$_" }) -join ', ')"
    }
}
catch {
    Write-Warning "Could not close older pull requests: $($_.Exception.Message)"
}
$summary -join "`n" | Tee-Object -FilePath $env:GITHUB_STEP_SUMMARY -Append
