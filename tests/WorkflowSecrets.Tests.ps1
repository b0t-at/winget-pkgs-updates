$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

BeforeDiscovery {
    $workflows = Join-Path (Split-Path -Parent $PSScriptRoot) '.github/workflows'
    $jobs = foreach ($file in Get-ChildItem -LiteralPath $workflows -Filter '*.yml') {
        $content = (Get-Content -LiteralPath $file.FullName -Raw) -replace '\r\n', "`n"
        $jobsBlock = [regex]::Match($content, '(?ms)^jobs:\n(.*)').Groups[1].Value
        # The first job sets the indentation of all job keys in the file.
        $indent = [regex]::Match($jobsBlock, '(?m)^( +)[\w-]+:').Groups[1].Value
        foreach ($job in [regex]::Matches($jobsBlock, "(?ms)^$indent(?<Name>[\w-]+):[^\n]*\n(?<Body>.*?)(?=^$indent[\w-]+:|\z)")) {
            @{ Workflow = $file.Name; Job = $job.Groups['Name'].Value; Body = $job.Groups['Body'].Value }
        }
    }
    $secretJobs = @($jobs | Where-Object { $_.Body -match '\$\{\{[^}]*secrets\.(?!GITHUB_TOKEN\b)' })
    $selfHostedJobs = @($jobs | Where-Object { $_.Body -match '(?m)^\s+runs-on:.*self-hosted' })
}

Describe 'Workflow secrets' {
    It '<Workflow> / <Job> takes its secrets from an environment' -ForEach $secretJobs {
        $Body | Should -Match '(?m)^\s+environment: '
    }

    It '<Workflow> / <Job> gets no secrets or environment on the self-hosted runner' -ForEach $selfHostedJobs {
        $Body | Should -Not -Match 'secrets\.'
        $Body | Should -Not -Match '(?m)^\s+environment: '
    }

    It 'covers secret-using and self-hosted jobs' -ForEach @(@{ Secret = $secretJobs.Count; SelfHosted = $selfHostedJobs.Count }) {
        $Secret | Should -BeGreaterThan 5
        $SelfHosted | Should -BeGreaterThan 1
    }
}
