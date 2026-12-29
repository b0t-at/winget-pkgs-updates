BeforeAll {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/monitoring/PipelineHealth.ps1')

    function New-Job([string] $Name, [string] $Conclusion) {
        [PSCustomObject]@{ name = $Name; conclusion = $Conclusion }
    }
    function New-Run([string] $Conclusion, [int] $HoursAgo, [string] $Trigger = 'schedule') {
        [PSCustomObject]@{ conclusion = $Conclusion; event = $Trigger; created_at = $now.AddHours(-$HoursAgo).UtcDateTime; html_url = "run-$HoursAgo" }
    }
    $now = [DateTimeOffset] '2026-12-28T12:00:00Z'
}

Describe 'Get-UpdateRunHealth' {
    BeforeAll {
        $healthyNeeds = @{ 'check-updates' = @{ result = 'success' }; 'submit-pr' = @{ result = 'skipped' } }
    }

    It 'tolerates single packages that fail in every stage' {
        $health = Get-UpdateRunHealth -Needs $healthyNeeds -Jobs @(
            New-Job 'Generate A.A' 'failure'; New-Job 'Generate B.B' 'success'
            New-Job 'Validate B.B' 'failure'; New-Job 'Validate C.C' 'failure'
            New-Job 'Submit D.D' 'success'; New-Job 'Submit E.E' 'failure'
        )
        $health.Problems | Should -BeNullOrEmpty
        $health.Stages[0].Failed | Should -Be 'A.A'
        $health.Stages[0].Succeeded | Should -Be 1
    }

    It 'reports a stage in which every job failed' -ForEach @(
        @{ Stage = 'Generate'; Count = 3 }
        @{ Stage = 'Validate'; Count = 3 }
        @{ Stage = 'Submit'; Count = 1 }
    ) {
        $jobs = @(1..$Count | ForEach-Object { New-Job "$Stage P.$_" 'failure' })
        (Get-UpdateRunHealth -Needs $healthyNeeds -Jobs $jobs).Problems | Should -Be "All $Count '$Stage' job(s) failed."
    }

    It 'reports a shared job that <Result>' -ForEach @(@{ Result = 'failure' }, @{ Result = 'cancelled' }) {
        $health = Get-UpdateRunHealth -Needs @{ 'collect-validated' = @{ result = $Result } } -Jobs @()
        $health.Problems | Should -Be "Job 'collect-validated' ended as $Result."
    }

    It 'reports validated packages that were not submitted, on main only' {
        $needs = @{ 'collect-validated' = @{ result = 'success'; outputs = @{ has_packages = 'true' } }; 'submit-pr' = @{ result = 'skipped' } }
        (Get-UpdateRunHealth -Needs $needs -Jobs @() -MustSubmit).Problems | Should -Be 'Packages passed validation, but the submission was skipped.'
        (Get-UpdateRunHealth -Needs $needs -Jobs @()).Problems | Should -BeNullOrEmpty
        $needs['collect-validated'].outputs.has_packages = 'false'
        (Get-UpdateRunHealth -Needs $needs -Jobs @() -MustSubmit).Problems | Should -BeNullOrEmpty
    }

    It 'ignores stages that were skipped' {
        (Get-UpdateRunHealth -Needs $healthyNeeds -Jobs @(New-Job 'Submit ${{ matrix.PackageName }}' 'skipped')).Problems | Should -BeNullOrEmpty
    }
}

Describe 'Get-WorkflowProblem' {
    It 'accepts a recent success after older failures' {
        Get-WorkflowProblem -Runs @((New-Run 'success' 2), (New-Run 'failure' 6)) -MaxHoursSinceSuccess 12 -Now $now | Should -BeNullOrEmpty
    }

    It 'reports a failed latest run' {
        Get-WorkflowProblem -Runs @((New-Run 'failure' 2), (New-Run 'success' 6)) -Now $now | Should -Match 'failure: run-2'
    }

    It 'looks past cancelled runs and pull requests' {
        $runs = @((New-Run 'cancelled' 1), (New-Run 'failure' 1 'pull_request'), (New-Run 'success' 2))
        Get-WorkflowProblem -Runs $runs -MaxHoursSinceSuccess 12 -Now $now | Should -BeNullOrEmpty
    }

    It 'reports a workflow that stopped running' {
        Get-WorkflowProblem -Runs @(New-Run 'success' 13) -MaxHoursSinceSuccess 12 -Now $now | Should -Match 'last 12 hours'
        Get-WorkflowProblem -Runs @() -MaxHoursSinceSuccess 12 -Now $now | Should -Match 'last 12 hours'
        Get-WorkflowProblem -Runs @(New-Run 'success' 500) -Now $now | Should -BeNullOrEmpty
    }
}

Describe 'Get-AlertAction' {
    BeforeAll {
        $openBody = (Get-AlertAction -Problems @{ 'a.yml' = 'x'; 'b.yml' = 'y' } -OpenIssueBody $null).Body
    }

    It 'chooses <Expected> for <Case>' -ForEach @(
        @{ Case = 'nothing broken'; Problems = @{}; Open = $false; Expected = 'None' }
        @{ Case = 'a first problem'; Problems = @{ 'a.yml' = 'x' }; Open = $false; Expected = 'Open' }
        @{ Case = 'the same problems with new details'; Problems = @{ 'a.yml' = 'new'; 'b.yml' = 'y' }; Open = $true; Expected = 'None' }
        @{ Case = 'another broken workflow'; Problems = @{ 'a.yml' = 'x'; 'c.yml' = 'z' }; Open = $true; Expected = 'Comment' }
        @{ Case = 'a partial recovery'; Problems = @{ 'a.yml' = 'x' }; Open = $true; Expected = 'Update' }
        @{ Case = 'a full recovery'; Problems = @{}; Open = $true; Expected = 'Close' }
        @{ Case = 'an issue whose body was edited'; Problems = @{ 'a.yml' = 'x' }; Open = 'edited'; Expected = 'Comment' }
    ) {
        $body = switch ($Open) { $true { $openBody } $false { $null } default { "$Open" } }
        (Get-AlertAction -Problems $Problems -OpenIssueBody $body).Action | Should -Be $Expected
    }
}
