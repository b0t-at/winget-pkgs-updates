<#
.SYNOPSIS
    Checks the automation on main and keeps one alert issue in step with it.
.DESCRIPTION
    Needs GH_TOKEN with actions: read and issues: write. Also sends an ntfy
    message when NTFY_URL and NTFY_TOPIC are set.
#>
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PipelineHealth.ps1')

# Workflow file to the longest acceptable time without a success, in hours.
# 0 means that only the latest result counts, for workflows without a schedule.
$workflows = [ordered]@{
    'update-github-packages-1-z.yml' = 12
    'update-script-packages.yml'     = 12
    'sync-fork.yml'                  = 36
    'upstream-pr-hygiene.yml'        = 36
    'config-health.yml'              = 200
    'module-tests.yml'               = 36
    'zizmor.yml'                     = 0
    'orchestrate-gh-packages.yml'    = 0
}
$title = 'Pipeline alert: automation on main needs attention'

function Invoke-GitHubApi {
    param([Parameter(Mandatory)] [string] $Path, [string] $Method = 'GET', [hashtable] $Body)

    $arguments = @('api', '--method', $Method, "repos/$env:GITHUB_REPOSITORY/$Path")
    $response = if ($Body) {
        $Body | ConvertTo-Json | gh @arguments --input -
    }
    else {
        gh @arguments
    }
    if ($LASTEXITCODE -ne 0) { throw "GitHub API call failed: $Method $Path" }
    $response | ConvertFrom-Json
}

$problems = @{}
foreach ($workflow in $workflows.Keys) {
    $runs = @((Invoke-GitHubApi "actions/workflows/$workflow/runs?branch=main&status=completed&per_page=30").workflow_runs)
    $problem = Get-WorkflowProblem -Runs $runs -MaxHoursSinceSuccess $workflows[$workflow]
    Write-Host "${workflow}: $(if ($problem) { $problem } else { 'healthy' })"
    if ($problem) { $problems[$workflow] = $problem }
}

$issue = @(Invoke-GitHubApi 'issues?state=open&creator=github-actions%5Bbot%5D&per_page=100') |
    Where-Object { $_.title -ceq $title } | Select-Object -First 1
$alert = Get-AlertAction -Problems $problems -OpenIssueBody $(if ($issue) { "$($issue.body)" })
Write-Host "Alert issue: $($alert.Action)"

$url = if ($issue) { $issue.html_url }
switch ($alert.Action) {
    'Open' {
        $url = (Invoke-GitHubApi 'issues' -Method POST -Body @{ title = $title; body = $alert.Body }).html_url
    }
    'Comment' {
        # Comment first: if it fails, the unchanged body makes the next run retry.
        $null = Invoke-GitHubApi "issues/$($issue.number)/comments" -Method POST -Body @{ body = "Now affected:`n`n$($alert.Message)" }
        $null = Invoke-GitHubApi "issues/$($issue.number)" -Method PATCH -Body @{ body = $alert.Body }
    }
    'Update' {
        $null = Invoke-GitHubApi "issues/$($issue.number)" -Method PATCH -Body @{ body = $alert.Body }
    }
    'Close' {
        $null = Invoke-GitHubApi "issues/$($issue.number)/comments" -Method POST -Body @{ body = 'Every monitored workflow is healthy again.' }
        $null = Invoke-GitHubApi "issues/$($issue.number)" -Method PATCH -Body @{ state = 'closed' }
    }
}

if ($alert.Action -in @('Open', 'Comment', 'Close') -and $env:NTFY_URL -and $env:NTFY_TOPIC) {
    Import-Module (Join-Path $PSScriptRoot '../../modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -WarningAction SilentlyContinue
    $recovered = $alert.Action -eq 'Close'
    $result = Send-NtfyNotification -NtfyUrl $env:NTFY_URL -Topic $env:NTFY_TOPIC -Click $url `
        -Title $(if ($recovered) { 'Winget pipeline recovered' } else { 'Winget pipeline needs attention' }) `
        -Message $(if ($recovered) { 'Every monitored workflow is healthy again.' } else { $alert.Message }) `
        -Priority $(if ($recovered) { 3 } else { 4 })
    if (-not $result.Success) { throw 'The ntfy notification could not be sent.' }
}
