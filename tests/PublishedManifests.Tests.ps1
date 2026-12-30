BeforeAll {
    Import-Module (Join-Path $PSScriptRoot '../modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force
}

Describe 'Published manifest reads' {
    It 'retries <Function> after a transient server error' -ForEach @(
        @{ Function = 'Invoke-GitHubGraphQl'; Arguments = @{ Query = 'query { viewer { login } }' } }
        @{ Function = 'Invoke-GitHubApiJson'; Arguments = @{ Uri = 'https://api.github.com/repos/microsoft/winget-pkgs' } }
    ) {
        InModuleScope WingetMaintainerModule -Parameters @{ Function = $Function; Arguments = $Arguments } {
            param($Function, $Arguments)
            Mock Get-WingetGitHubHeaders { @{ Authorization = 'Bearer test' } }
            $script:calls = 0
            Mock Start-Sleep { }
            Mock Invoke-RestMethod {
                $script:calls++
                if ($script:calls -eq 1) {
                    $failure = [System.Exception]::new('502 (Bad Gateway)')
                    $failure.Data['StatusCode'] = 502
                    throw $failure
                }
                [pscustomobject]@{ data = [pscustomobject]@{ ok = $true } }
            }

            & $Function @Arguments | Should -Not -BeNullOrEmpty
            $script:calls | Should -Be 2
        }
    }
}
