# Decides what counts as a broken pipeline. Pure functions, no API calls.

function Get-UpdateRunHealth {
    <#
    .SYNOPSIS
        Separates single-package failures from a broken update run.
    .DESCRIPTION
        One package failing to generate, validate or submit is routine. A run is
        broken when a job that serves all packages did not finish, or when a
        whole stage produced only failures.
    .PARAMETER Needs
        The parsed `needs` context of the calling job.
    .PARAMETER Jobs
        The run's jobs from the GitHub API. Package jobs use continue-on-error,
        so `needs` reports them as successful; only the API has the real result.
    .PARAMETER MustSubmit
        Reports validated packages that no job submitted. Only runs on main submit.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Needs,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Jobs,
        [switch] $MustSubmit
    )

    $problems = @(foreach ($name in $Needs.Keys | Sort-Object) {
        if ($Needs[$name].result -in @('failure', 'cancelled')) {
            "Job '$name' ended as $($Needs[$name].result)."
        }
    })
    if ($MustSubmit -and $Needs['collect-validated'].outputs.has_packages -eq 'true' -and $Needs['submit-pr'].result -eq 'skipped') {
        $problems += 'Packages passed validation, but the submission was skipped.'
    }

    # Few packages can all fail by coincidence, so generation and validation
    # need three attempts to count. A run without any successful submission
    # always counts: that is how the December 2026 outage looked.
    $minimumAttempts = [ordered]@{ Generate = 3; Validate = 3; Submit = 1 }
    $stages = @(foreach ($stage in $minimumAttempts.Keys) {
        $attempts = @($Jobs | Where-Object { $_.name -like "$stage *" -and $_.conclusion -ne 'skipped' })
        $failed = @($attempts | Where-Object { $_.conclusion -ne 'success' })
        if ($attempts.Count -ge $minimumAttempts[$stage] -and $failed.Count -eq $attempts.Count) {
            $problems += "All $($attempts.Count) '$stage' job(s) failed."
        }
        [PSCustomObject]@{
            Stage     = $stage
            Succeeded = $attempts.Count - $failed.Count
            Failed    = @($failed | ForEach-Object { $_.name.Substring($stage.Length + 1) } | Sort-Object)
        }
    })

    [PSCustomObject]@{ Problems = @($problems); Stages = $stages }
}

function Get-WorkflowProblem {
    <#
    .SYNOPSIS
        Returns why a workflow needs attention, or nothing when it is healthy.
    .PARAMETER Runs
        Completed runs from the GitHub API, newest first.
    .PARAMETER MaxHoursSinceSuccess
        Reports the workflow when its last successful run is older. This covers
        runs that never start or never finish. 0 disables the check.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Runs,
        [int] $MaxHoursSinceSuccess = 0,
        [DateTimeOffset] $Now = [DateTimeOffset]::UtcNow
    )

    # A pull request from a fork branch called "main" also matches branch=main.
    # Cancelled runs are superseded or stopped by hand, so they say nothing.
    $relevant = @($Runs | Where-Object {
        $_.event -ne 'pull_request' -and $_.conclusion -notin @('cancelled', 'skipped')
    })

    if ($relevant.Count -gt 0 -and $relevant[0].conclusion -ne 'success') {
        return "The latest run ended as $($relevant[0].conclusion): $($relevant[0].html_url)"
    }

    if ($MaxHoursSinceSuccess -gt 0) {
        $lastSuccess = $relevant | Select-Object -First 1
        if (-not $lastSuccess -or $Now - [DateTimeOffset] $lastSuccess.created_at -gt [TimeSpan]::FromHours($MaxHoursSinceSuccess)) {
            return "No successful run in the last $MaxHoursSinceSuccess hours."
        }
    }
}

function Get-AlertAction {
    <#
    .SYNOPSIS
        Decides how the alert issue has to change.
    .DESCRIPTION
        One issue stays open while anything is broken. Only a workflow that is
        newly broken, and the recovery of all of them, notify again.
    .PARAMETER Problems
        Workflow file name to problem text.
    .PARAMETER OpenIssueBody
        Body of the open alert issue, or $null when there is none.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.IDictionary] $Problems,
        [AllowNull()] [AllowEmptyString()] [object] $OpenIssueBody
    )

    $names = @($Problems.Keys | Sort-Object)
    $known = @()
    if ("$OpenIssueBody" -match '<!-- broken: (?<Names>[^>]*) -->') {
        $known = @($Matches['Names'] -split ',' | Where-Object { $_ })
    }

    $action = if ($names.Count -eq 0) {
        if ($null -eq $OpenIssueBody) { 'None' } else { 'Close' }
    }
    elseif ($null -eq $OpenIssueBody) { 'Open' }
    elseif (@($names | Where-Object { $_ -notin $known }).Count -gt 0) { 'Comment' }
    elseif (@($known | Where-Object { $_ -notin $names }).Count -gt 0) { 'Update' }
    else { 'None' }

    $list = @($names | ForEach-Object { "- **$_**: $($Problems[$_])" }) -join "`n"
    [PSCustomObject]@{
        Action  = $action
        Message = $list
        Body    = "$list`n`nThis issue closes itself once every workflow is healthy again.`n<!-- broken: $($names -join ',') -->"
    }
}
