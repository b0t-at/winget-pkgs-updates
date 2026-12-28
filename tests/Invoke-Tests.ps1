<#
.SYNOPSIS
    Runs every tests/*.Tests.ps1 file through Pester and fails on any failure.
.DESCRIPTION
    Test files are discovered, so a new file cannot be forgotten. A file that
    contributes no test fails the run too: plain script checks outside a
    Describe block would otherwise look green without being counted.
#>
[CmdletBinding()]
param(
    [string] $Path = $PSScriptRoot
)

$ErrorActionPreference = 'Stop'
Import-Module Pester -MinimumVersion 5.0 -MaximumVersion 5.99

$configuration = New-PesterConfiguration
$configuration.Run.Path = $Path
$configuration.Run.PassThru = $true
$configuration.Output.Verbosity = 'Detailed'
if ($env:GITHUB_ACTIONS -eq 'true') {
    $configuration.Output.CIFormat = 'GithubActions'
}
$result = Invoke-Pester -Configuration $configuration

$emptyFiles = @($result.Containers | Where-Object { $_.TotalCount -eq 0 } | ForEach-Object { $_.Item.Name })
if ($emptyFiles.Count -gt 0) {
    throw "These test files contain no Pester test: $($emptyFiles -join ', ')"
}
if ($result.Result -ne 'Passed') {
    throw "$($result.FailedCount) test(s), $($result.FailedBlocksCount) block(s) and $($result.FailedContainersCount) file(s) failed."
}
