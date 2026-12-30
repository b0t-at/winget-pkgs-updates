$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repositoryRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force

InModuleScope WingetMaintainerModule {
    Describe 'Manifest generation steps' {
        Context 'Resolve-PackageRelease' {
            It 'uses a given version and splits its URLs' {
                $release = Resolve-PackageRelease -WingetPackage 'Test.App' -Version '1.0' -VersionUrl 'https://e.invalid/a.exe, https://e.invalid/b.exe' -ReleaseNotes 'notes'

                $release.Version | Should -Be '1.0'
                $release.URLs | Should -Be @('https://e.invalid/a.exe', 'https://e.invalid/b.exe')
                $release.ReleaseNotes | Should -Be 'notes'
                $release.GHTag | Should -BeNullOrEmpty
            }

            It 'fills the URL placeholders from the GitHub release' {
                Mock Get-LatestGHVersionTag { 'v2.0-win' }
                Mock Get-LatestARPVersion { '2.0' }

                $release = Resolve-PackageRelease -WingetPackage 'Test.App' -GHRepo 'o/r' -GHVersionSource 'Tag' `
                    -GHURLs 'https://e.invalid/{TAG}/{VERSION}.exe https://e.invalid/{ARPVERSION}.msi|x64'

                $release.Version | Should -Be '2.0'
                $release.GHTag | Should -Be 'v2.0-win'
                $release.URLs | Should -Be @('https://e.invalid/v2.0-win/2.0.exe', 'https://e.invalid/2.0.msi|x64')
            }

            It 'runs the package script otherwise and passes on its skip' {
                Mock Get-VersionAndUrl { $null }

                Resolve-PackageRelease -WingetPackage 'Test.App' -WebsiteURL 'https://e.invalid' | Should -BeNullOrEmpty
                Should -Invoke Get-VersionAndUrl -Times 1 -Exactly -ParameterFilter { $wingetPackage -eq 'Test.App' -and $WebsiteURL -eq 'https://e.invalid' }
            }
        }

        Context 'Select-ManifestGenerator' {
            It 'turns <Requested> into <Expected> for <Url>' -ForEach @(
                @{ Requested = 'Komac'; Url = 'https://e.invalid/a.exe|x64'; Expected = 'WinGetCreate' }
                @{ Requested = 'Komac'; Url = 'https://e.invalid/a.exe'; Expected = 'Komac' }
                @{ Requested = 'WinMatsch'; Url = 'https://e.invalid/a.exe|x64'; Expected = 'WinMatsch' }
            ) {
                Select-ManifestGenerator -Requested $Requested -InstallerEntries @(Get-InstallerUrlEntries $Url) -WarningAction SilentlyContinue |
                    Should -Be $Expected
            }
        }

        Context 'Assert-ManifestGeneratorOptions' {
            It 'rejects WinMatsch options for other generators' {
                { Assert-ManifestGeneratorOptions -Generator 'Komac' -AllowStructuralRewrite $true } | Should -Throw 'AllowStructuralRewrite can only*'
                { Assert-ManifestGeneratorOptions -Generator 'Komac' -OverridePack 'pack.json' } | Should -Throw 'WinMatschOverridePack can only*'
            }

            It 'accepts them for WinMatsch, and other generators without them' {
                { Assert-ManifestGeneratorOptions -Generator 'WinMatsch' -AllowStructuralRewrite $true -OverridePack 'pack.json' } | Should -Not -Throw
                { Assert-ManifestGeneratorOptions -Generator 'Komac' } | Should -Not -Throw
            }
        }

        Context 'Resolve-WinMatschOverridePack' {
            BeforeAll {
                $originalWorkspace = $env:GITHUB_WORKSPACE
                $env:GITHUB_WORKSPACE = Join-Path $TestDrive 'workspace'
                New-Item -ItemType Directory (Join-Path $env:GITHUB_WORKSPACE 'overrides') -Force | Out-Null
                Set-Content (Join-Path $env:GITHUB_WORKSPACE 'overrides/pack.json') '{}'
                Set-Content (Join-Path $TestDrive 'outside.json') '{}'
            }

            AfterAll {
                $env:GITHUB_WORKSPACE = $originalWorkspace
            }

            It 'returns the full path of a pack in the workspace' {
                $path = Resolve-WinMatschOverridePack -Path 'overrides/pack.json'

                [IO.Path]::IsPathRooted($path) | Should -BeTrue
                Get-Content -LiteralPath $path | Should -Be '{}'
            }

            It 'returns nothing without a pack' {
                Resolve-WinMatschOverridePack -Path ' ' | Should -BeNullOrEmpty
            }

            It 'rejects paths outside the workspace and missing files' {
                { Resolve-WinMatschOverridePack -Path '../outside.json' } | Should -Throw '*must stay within the repository workspace*'
                { Resolve-WinMatschOverridePack -Path (Join-Path $TestDrive 'outside.json') } | Should -Throw '*must be a repository-relative path*'
                { Resolve-WinMatschOverridePack -Path 'missing.json' } | Should -Throw 'WinMatsch override pack not found: missing.json'
            }
        }

        Context 'Resolve-ManifestVersion' {
            It '<Name>' -ForEach @(
                @{ Name = 'keeps a new version'; Exists = $false; Canonical = '1.5'; Published = $null; Version = '1.5'; Reported = '1.5' }
                @{ Name = 'adopts the notation of winget-pkgs'; Exists = $false; Canonical = '1.05'; Published = $null; Version = '1.05'; Reported = '1.05' }
                @{ Name = 'reports a published version as winget-pkgs writes it'; Exists = $true; Canonical = '1.5.0'; Published = '1.5.0'; Version = '1.5'; Reported = '1.5.0' }
            ) {
                $info = [pscustomobject]@{ VersionExists = $Exists; CanonicalVersion = $Canonical; PublishedVersion = $Published }

                $resolved = Resolve-ManifestVersion -DetectedVersion '1.5' -PublishedInfo $info

                $resolved.Version | Should -Be $Version
                $resolved.ReportedVersion | Should -Be $Reported
            }
        }

        Context 'Get-WinMatschUpdateArguments' {
            BeforeAll {
                $common = @{
                    PackageId        = 'Test.App'
                    Version          = '1.0'
                    InstallerEntries = @(Get-InstallerUrlEntries 'https://e.invalid/a.exe|x64')
                    OutputPath       = './'
                }
            }

            It 'passes only the required arguments by default' {
                (Get-WinMatschUpdateArguments @common) -join ' ' |
                    Should -Be 'update Test.App --version 1.0 --urls https://e.invalid/a.exe --url https://e.invalid/a.exe|x64 --output ./'
            }

            It 'adds every option' {
                (Get-WinMatschUpdateArguments @common -AllowStructuralRewrite $true -IgnoreUpstreamVerdict $true -OverridePack '/pack.json') -join ' ' |
                    Should -BeLike '* --allow-structural-rewrite --ignore-upstream-verdict --override-pack /pack.json --output ./'
            }
        }

        Context 'Running a generator' {
            BeforeAll {
                $originalToken = $env:WINGET_CREATE_GITHUB_TOKEN

                # Stand-ins for the external tools. They record their arguments.
                function Invoke-FakeTool {
                    # Like for a real program, a list becomes separate arguments.
                    $script:toolArguments = @($args | ForEach-Object { $_ })
                    $global:LASTEXITCODE = 3
                    'first line'
                    'second line'
                }
                Mock Install-WinMatsch { 'installer output' }
                Mock Install-Komac { 'installer output' }
                Mock Install-WingetCreate { 'installer output' }
            }

            AfterAll {
                $env:WINGET_CREATE_GITHUB_TOKEN = $originalToken
                $global:LASTEXITCODE = 0
            }

            It 'returns exit code, output and structured result of WinMatsch' {
                function winmatsch { Invoke-FakeTool @args }
                $jsonPath = Join-Path $TestDrive 'result.json'
                Set-Content $jsonPath '{"error":{"code":"X","message":"y"}}'
                Mock Test-WinMatschSupportsResultJson { $true }
                Mock New-WinMatschResultJsonPath { $jsonPath }

                $run = @(Invoke-WinMatschUpdate -Arguments 'update', 'Test.App')

                $run | Should -HaveCount 1
                $run[0].ExitCode | Should -Be 3
                $run[0].Output | Should -Be @('first line', 'second line')
                $run[0].Result.error.code | Should -Be 'X'
                $script:toolArguments | Should -Be @('update', 'Test.App', '--result-json', $jsonPath)
                Test-Path $jsonPath | Should -BeFalse
            }

            It 'leaves out --result-json for an older WinMatsch' {
                function winmatsch { Invoke-FakeTool @args }
                Mock Test-WinMatschSupportsResultJson { $false }

                (Invoke-WinMatschUpdate -Arguments 'update', 'Test.App').Result | Should -BeNullOrEmpty
                $script:toolArguments | Should -Be @('update', 'Test.App')
            }

            It 'lets Komac write the manifests without submitting' {
                function komac { Invoke-FakeTool @args }

                $run = @(Invoke-KomacUpdate -PackageId 'Test.App' -Version '1.0' -InstallerUrls 'https://e.invalid/a.exe', 'https://e.invalid/b.exe' -OutputPath './')

                $run | Should -HaveCount 1
                $run[0].ExitCode | Should -Be 3
                $script:toolArguments -join ' ' |
                    Should -Be 'update Test.App --version 1.0 --urls https://e.invalid/a.exe https://e.invalid/b.exe --exit --skip-pr-check --output ./'
            }

            It 'gives WinGetCreate its token through the environment' {
                function wingetcreate { Invoke-FakeTool @args }

                $run = @(Invoke-WingetCreateUpdate -PackageId 'Test.App' -Version '1.0' -InstallerValues 'https://e.invalid/a.exe|x64' -PrTitle 'title' -OutputPath './' -Token 'secret')

                $run | Should -HaveCount 1
                $run[0].ExitCode | Should -Be 3
                $env:WINGET_CREATE_GITHUB_TOKEN | Should -Be 'secret'
                $script:toolArguments -join ' ' | Should -Be 'update Test.App -v 1.0 -u https://e.invalid/a.exe|x64 --prtitle title -o ./'
            }
        }

        Context 'Resolve-GeneratorFailure' {
            It '<Generator> with exit code <ExitCode> and "<Output>" is <Reason>' -ForEach @(
                @{ Generator = 'WinMatsch'; ExitCode = 5; Output = 'WF_UPSTREAM_VERDICT : rejected'; Reason = 'BlockedByUpstreamVerdict'; Code = 'WF_UPSTREAM_VERDICT' }
                @{ Generator = 'WinMatsch'; ExitCode = 4; Output = 'ARCH_CONFLICT : which one'; Reason = 'QuestionsRequired'; Code = $null }
                @{ Generator = 'WinMatsch'; ExitCode = 1; Output = 'broke'; Reason = 'GeneratorFailed'; Code = $null }
                @{ Generator = 'Komac'; ExitCode = 4; Output = 'broke'; Reason = 'GeneratorFailed'; Code = $null }
            ) {
                $failure = Resolve-GeneratorFailure -Generator $Generator -Run ([pscustomobject]@{ ExitCode = $ExitCode; Output = $Output; Result = $null })

                $failure.Reason | Should -Be $Reason
                $failure.ErrorCode | Should -Be $Code
                $failure.Message | Should -Be $Output
            }

            It 'prefers the structured result over the console output' {
                $structured = [pscustomobject]@{ error = [pscustomobject]@{ code = 'WF_UPSTREAM_VERDICT'; message = 'rejected' } }

                $failure = Resolve-GeneratorFailure -Generator 'WinMatsch' -Run ([pscustomobject]@{ ExitCode = 4; Output = 'other text'; Result = $structured })

                $failure.Reason | Should -Be 'BlockedByUpstreamVerdict'
                $failure.Message | Should -Be 'WF_UPSTREAM_VERDICT : rejected'
            }
        }

        Context 'Set-GeneratedCustomSwitch' {
            BeforeEach {
                $manifest = Join-Path $TestDrive 'Test.App.installer.yaml'
            }

            It '<Name>' -ForEach @(
                @{
                    Name     = 'adds the switch to existing ones'
                    Before   = "InstallerSwitches:`n  Silent: /Silent`nScope: machine`nInstallers:`n- Architecture: x64`n"
                    Expected = "InstallerSwitches:`n  Silent: /Silent`n  Custom: '/ALLUSERS'`nScope: machine`nInstallers:`n- Architecture: x64`n"
                }
                @{
                    Name     = 'replaces an inherited switch and keeps the line endings'
                    Before   = "InstallerSwitches:`r`n  Custom: /OLD`r`n  Silent: /S`r`nInstallers:`r`n- Architecture: x64`r`n"
                    Expected = "InstallerSwitches:`r`n  Silent: /S`r`n  Custom: '/ALLUSERS'`r`nInstallers:`r`n- Architecture: x64`r`n"
                }
                @{
                    Name     = 'adds the block when there is none'
                    Before   = "InstallerType: inno`nInstallers:`n- Architecture: x64`n"
                    Expected = "InstallerType: inno`nInstallerSwitches:`n  Custom: '/ALLUSERS'`nInstallers:`n- Architecture: x64`n"
                }
            ) {
                Set-Content -LiteralPath $manifest -Value $Before -NoNewline

                Set-GeneratedCustomSwitch -ManifestPath $TestDrive -CustomSwitch '/ALLUSERS'

                Get-Content -LiteralPath $manifest -Raw | Should -BeExactly $Expected
            }

            It 'refuses a manifest with switches per installer' {
                Set-Content -LiteralPath $manifest -Value "Installers:`n- Architecture: x64`n  InstallerSwitches:`n    Custom: /A`n" -NoNewline

                { Set-GeneratedCustomSwitch -ManifestPath $TestDrive -CustomSwitch '/ALLUSERS' } | Should -Throw '*per installer*'
            }
        }

        Context 'Get-GeneratedManifestPath' {
            It 'follows the folder layout of winget-pkgs' {
                (Get-GeneratedManifestPath -OutputPath 'out' -PackageId 'Test.App.Beta' -Version '1.0').Replace('\', '/') |
                    Should -Be 'out/manifests/t/Test/App/Beta/1.0'
            }
        }
    }
}
