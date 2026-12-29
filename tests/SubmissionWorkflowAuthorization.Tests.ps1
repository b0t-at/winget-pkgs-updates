BeforeAll {
    $repositoryRoot = Split-Path -Parent $PSScriptRoot
    $workflowPath = Join-Path $repositoryRoot '.github/workflows/update-packages.yml'
    $script:workflowText = Get-Content -LiteralPath $workflowPath -Raw
    $script:workflow = yq --output-format json '.' $workflowPath | ConvertFrom-Json -AsHashtable
    $script:jobs = $script:workflow['jobs']
    $script:probeAction = Get-Content -LiteralPath (Join-Path $repositoryRoot '.github/actions/probe-winget-upstream-read/action.yml') -Raw

    function Get-Step {
        param([string] $Job, [string] $Name)
        $step = @($script:jobs[$Job]['steps'] | Where-Object { $_['name'] -ceq $Name })
        $step.Count | Should -Be 1 -Because "job '$Job' needs exactly one step '$Name'"
        return $step[0]
    }

    $script:readToken = '${{ secrets.WINGET_PUBLIC_READ_TOKEN || secrets.WINGET_PAT || github.token }}'
    $script:fallbackToken = '${{ steps.upstream-read-probe.outputs.available == ''true'' && github.token || secrets.WINGET_PUBLIC_READ_TOKEN }}'
    $script:submissionRepository = '${{ inputs.submission_repository || ''microsoft/winget-pkgs'' }}'
}

Describe 'Update workflow tokens' {
    It 'gives the bare submission PAT to the Submit PR step only' {
        $users = foreach ($jobName in $jobs.Keys) {
            foreach ($step in $jobs[$jobName]['steps']) {
                if (-not $step.Contains('env')) { continue }
                foreach ($value in $step['env'].Values) {
                    if ("$value" -ceq '${{ secrets.WINGET_PAT }}') { "$jobName/$($step['name'])" }
                }
            }
        }
        $users | Select-Object -Unique | Should -Be 'submit-pr/Submit PR'
        (Get-Step 'submit-pr' 'Submit PR')['env']['GITHUB_TOKEN'] | Should -BeExactly '${{ secrets.WINGET_PAT }}'
    }

    It 'prefers the read-only token in <Job>' -ForEach @(
        @{ Job = 'check-updates'; Step = 'Select packages' }
        @{ Job = 'generate-manifest'; Step = 'Generate manifest' }
    ) {
        $environment = (Get-Step $Job $Step)['env']
        $environment['GITHUB_TOKEN'] | Should -BeExactly $readToken
        $environment['WINGET_UPSTREAM_READ_TOKEN'] | Should -BeExactly $readToken
    }

    It 'mentions no secret anywhere else' {
        # Four assignments prefer the read token, two are the submission PAT.
        [regex]::Matches($workflowText, 'secrets\.WINGET_PAT\b').Count | Should -Be 6
        [regex]::Matches($workflowText, 'secrets\.(?!WINGET_PAT\b|WINGET_PUBLIC_READ_TOKEN\b)').Count | Should -Be 0
        $workflowText | Should -Not -Match 'secrets:\s*inherit|toJSON\(secrets\)'
    }

    It 'keeps every secret and write permission away from the self-hosted runner' {
        $selfHosted = @($jobs.Keys | Where-Object { @($jobs[$_]['runs-on']) -contains 'self-hosted' })
        $selfHosted | Should -Be 'validate-and-test'
        $job = $jobs['validate-and-test']
        $job | ConvertTo-Json -Depth 10 | Should -Not -Match 'secrets\.'
        $job.Contains('environment') | Should -BeFalse
        $job.Contains('permissions') | Should -BeFalse
        $workflow['permissions'].Keys | Should -Be 'contents'
        $workflow['permissions']['contents'] | Should -Be 'read'
    }

    It 'grants write access only to the jobs that save state' {
        $writers = $jobs.Keys | Where-Object {
            $jobs[$_].Contains('permissions') -and $jobs[$_]['permissions'].Values -contains 'write'
        } | Sort-Object
        $writers | Should -Be @('check-updates', 'record-holds', 'record-validation')
    }

    It 'persists checkout credentials only for the state in those jobs' {
        foreach ($jobName in $jobs.Keys) {
            foreach ($step in $jobs[$jobName]['steps'] | Where-Object { "$($_['uses'])" -like 'actions/checkout@*' }) {
                $expected = $jobName -in 'check-updates', 'record-holds', 'record-validation' -and $step['name'] -eq 'Checkout state'
                $step['with']['persist-credentials'] | Should -Be $expected -Because "$jobName/$($step['name'])"
            }
        }
    }

    It 'uses the read probe only for the fallback token in <Job>' -ForEach @(
        @{ Job = 'generate-manifest'; Step = 'Generate manifest' }
        @{ Job = 'submit-pr'; Step = 'Submit PR' }
    ) {
        $probe = Get-Step $Job 'Probe upstream read access'
        $probe['id'] | Should -Be 'upstream-read-probe'
        $probe['with']['github-token'] | Should -BeExactly '${{ github.token }}'
        (Get-Step $Job $Step)['env']['WINGET_UPSTREAM_READ_FALLBACK_TOKEN'] | Should -BeExactly $fallbackToken
    }

    It 'probes with a single read' {
        $probeAction | Should -Match '(?m)^        WINGET_UPSTREAM_READ_PROBE_TOKEN: \$\{\{\s*inputs\.github-token\s*\}\}\s*$'
        $probeAction | Should -Match "(?s)-Method Get .*?-Uri 'https://api\.github\.com/repos/microsoft/winget-pkgs'"
        $probeAction | Should -Not -Match '(?i)-Method\s+(Post|Put|Patch|Delete)\b'
    }
}

Describe 'Update workflow submission' {
    It 'submits and saves state on main only' {
        $jobs['submit-pr']['if'] | Should -Match "github\.ref == 'refs/heads/main' && "
        $jobs['submit-pr']['environment'] | Should -Be 'Production'
        # A job's `if` sees no variables of the environment, so it once skipped every submission.
        $jobs['submit-pr']['if'] | Should -Not -Match 'vars\.'
        (Get-Step 'submit-pr' 'Submit PR')['env']['SUBMIT_PR'] | Should -BeExactly '${{ vars.SUBMIT_PR }}'
        $jobs['record-validation']['if'] | Should -Match "github\.ref == 'refs/heads/main' && "
        $jobs['record-holds']['if'] | Should -Match "github\.ref == 'refs/heads/main' && "
        (Get-Step 'check-updates' 'Save package state')['if'] | Should -Be "github.ref == 'refs/heads/main'"
        foreach ($jobName in 'check-updates', 'generate-manifest') {
            $jobs[$jobName]['environment'] | Should -BeExactly '${{ github.ref == ''refs/heads/main'' && ''Production'' || ''Test'' }}'
        }
    }

    It 'validates and submits the artifact recorded before validation' {
        # Everything the self-hosted runner produces is untrusted.
        foreach ($jobName in 'validate-and-test', 'submit-pr') {
            (Get-Step $jobName 'Download manifest')['with']['artifact-ids'] | Should -BeExactly '${{ matrix.artifactId }}'
        }
    }

    It 'serializes submissions of the same package' {
        $jobs['submit-pr']['concurrency']['group'] | Should -BeExactly 'winget-pkgs-submit-${{ matrix.PackageName }}'
        $jobs['submit-pr']['concurrency']['cancel-in-progress'] | Should -BeFalse
        $workflow['concurrency']['cancel-in-progress'] | Should -BeFalse
    }

    It 'targets winget-pkgs unless a manual run picks the test fork' {
        $inputs = $workflow['on']['workflow_dispatch']['inputs']
        $inputs['submission_repository']['default'] | Should -Be 'microsoft/winget-pkgs'
        $inputs['submission_repository']['options'] | Should -Be @('microsoft/winget-pkgs', 'damn-good-b0t/winget-pkgs')
        # Generation uses the target for its duplicate checks.
        (Get-Step 'generate-manifest' 'Generate manifest')['env']['WINGET_PKGS_SUBMISSION_REPOSITORY'] | Should -BeExactly $submissionRepository
        (Get-Step 'submit-pr' 'Submit PR')['env']['WINGET_PKGS_SUBMISSION_REPOSITORY'] | Should -BeExactly $submissionRepository
        (Get-Step 'generate-manifest' 'Generate manifest')['env']['WINGET_PKGS_FORK_REPO'] | Should -BeExactly '${{ vars.WINGET_PKGS_FORK_REPO }}'
        (Get-Step 'submit-pr' 'Submit PR')['env']['WINGET_PKGS_FORK_REPO'] | Should -BeExactly '${{ vars.WINGET_PKGS_FORK_REPO }}'
    }

    It 'limits the load on the GitHub API' {
        $jobs['generate-manifest']['strategy']['max-parallel'] | Should -Be 10
        $jobs['submit-pr']['strategy']['max-parallel'] | Should -Be 10
        $workflow['on']['workflow_dispatch']['inputs']['batch_size']['default'] | Should -Be 30
        (Get-Step 'check-updates' 'Select packages')['env']['UPDATE_BATCH_SIZE'] | Should -BeExactly '${{ inputs.batch_size || 30 }}'
    }

    It 'lets run-health judge every other job' {
        $others = $jobs.Keys | Where-Object { $_ -ne 'run-health' } | Sort-Object
        $jobs['run-health']['needs'] | Sort-Object | Should -Be $others
        $jobs['run-health']['if'] | Should -Be 'always()'
        foreach ($jobName in 'generate-manifest', 'validate-and-test', 'submit-pr') {
            $jobs[$jobName]['continue-on-error'] | Should -BeTrue
        }
    }
}
