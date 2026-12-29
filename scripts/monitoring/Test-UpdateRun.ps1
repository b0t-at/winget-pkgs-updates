<#
.SYNOPSIS
    Fails an update run only when the pipeline itself is broken.
.DESCRIPTION
    Runs as the last job of the update workflow. Needs GH_TOKEN with
    actions: read and the `needs` context as JSON in NEEDS.
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PipelineHealth.ps1')

$jobs = @(for ($page = 1; ; $page++) {
    $response = gh api "repos/$env:GITHUB_REPOSITORY/actions/runs/$env:GITHUB_RUN_ID/jobs?per_page=100&page=$page"
    if ($LASTEXITCODE -ne 0) { throw 'Could not read the jobs of this run.' }
    $batch = @(($response | ConvertFrom-Json).jobs)
    $batch
    if ($batch.Count -lt 100) { break }
})

$health = Get-UpdateRunHealth -Needs ($env:NEEDS | ConvertFrom-Json -AsHashtable) -Jobs $jobs `
    -MustSubmit:($env:GITHUB_REF -eq 'refs/heads/main')

$summary = @('## Run health', '', '| Stage | Succeeded | Failed |', '| --- | --- | --- |')
foreach ($stage in $health.Stages) {
    $failed = if ($stage.Failed.Count -gt 0) { "$($stage.Failed.Count): $($stage.Failed -join ', ')" } else { '0' }
    $summary += "| $($stage.Stage) | $($stage.Succeeded) | $failed |"
}
$summary -join "`n" | Tee-Object -FilePath $env:GITHUB_STEP_SUMMARY -Append

if ($health.Problems.Count -gt 0) {
    $health.Problems | ForEach-Object { Write-Host "::error::$_" }
    exit 1
}
