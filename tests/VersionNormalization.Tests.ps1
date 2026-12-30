$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repositoryRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force

Describe 'ConvertTo-WingetVersionStyle' {
    It 'preserves upstream leading zeros when the published style has none (qaac 3.05 regression)' {
        InModuleScope WingetMaintainerModule {
            ConvertTo-WingetVersionStyle -Version '3.05' -PublishedVersions @('2.84', '2.89') | Should -Be '3.05'
        }
    }

    It 'pads a segment to match a zero-padded published style' {
        InModuleScope WingetMaintainerModule {
            ConvertTo-WingetVersionStyle -Version '1.3' -PublishedVersions @('1.01', '1.02') | Should -Be '1.03'
        }
    }

    It 'keeps an already padded version when the published style is zero-padded' {
        InModuleScope WingetMaintainerModule {
            ConvertTo-WingetVersionStyle -Version '3.05' -PublishedVersions @('3.03', '3.04') | Should -Be '3.05'
        }
    }

    It 'returns the version unchanged when no published versions exist' {
        InModuleScope WingetMaintainerModule {
            ConvertTo-WingetVersionStyle -Version '3.05' -PublishedVersions @() | Should -Be '3.05'
        }
    }

    It 'returns the version unchanged when published segment counts differ' {
        InModuleScope WingetMaintainerModule {
            ConvertTo-WingetVersionStyle -Version '3.05' -PublishedVersions @('1.2.3') | Should -Be '3.05'
        }
    }

    It 'returns non-numeric versions unchanged' {
        InModuleScope WingetMaintainerModule {
            ConvertTo-WingetVersionStyle -Version '1.2-beta' -PublishedVersions @('1.1') | Should -Be '1.2-beta'
        }
    }
}

Describe 'Find-WingetPublishedVersionMatch' {
    It 'still matches an already published numeric alias so no duplicate PR is opened' {
        InModuleScope WingetMaintainerModule {
            $match = Find-WingetPublishedVersionMatch -Version '3.05' -PublishedVersions @('2.89', '3.5')
            $match | Should -Not -BeNullOrEmpty
            $match.Version | Should -Be '3.5'
            $match.MatchType | Should -Be 'NumericAlias'
        }
    }

    It 'finds a version that was published with a leading v' {
        InModuleScope WingetMaintainerModule {
            (Find-WingetPublishedVersionMatch -Version '0.7.1' -PublishedVersions @('0.7.0', 'v0.7.1')).Version | Should -Be 'v0.7.1'
            Find-WingetPublishedVersionMatch -Version '0.8.0' -PublishedVersions @('0.7.0', 'v0.7.1') | Should -BeNullOrEmpty
        }
    }

    It 'prefers an exact match over an alias' {
        InModuleScope WingetMaintainerModule {
            $match = Find-WingetPublishedVersionMatch -Version '3.05' -PublishedVersions @('3.05', '3.5')
            $match.MatchType | Should -Be 'Exact'
        }
    }
}

Describe 'Get-WingetSortableVersionKey' {
    It 'sorts <Older> below <Newer>' -ForEach @(
        # Prereleases
        @{ Older = '1.2.0-rc1'; Newer = '1.2.0' }
        @{ Older = '1.2.0-beta.2'; Newer = '1.2.0' }
        @{ Older = '1.2.0-RC1'; Newer = '1.2.0' }
        @{ Older = '1.2.0rc1'; Newer = '1.2.0' }
        @{ Older = '1.2.0.beta'; Newer = '1.2.0' }
        @{ Older = '2026.1 EAP'; Newer = '2026.1' }
        @{ Older = '1.2.0-pre-release.3'; Newer = '1.2.0' }
        @{ Older = '1.2.0-rc1'; Newer = '1.2' }
        @{ Older = '1.2-rc1'; Newer = '1.2.0' }
        @{ Older = '1.1.9'; Newer = '1.2.0-rc1' }
        @{ Older = '1.2.0-rc1'; Newer = '1.2.0.1' }
        @{ Older = '1.2.0-alpha.9'; Newer = '1.2.0-beta.1' }
        @{ Older = '1.2.0-beta.2'; Newer = '1.2.0-rc1' }
        @{ Older = '1.2.0-rc'; Newer = '1.2.0-rc1' }
        @{ Older = '1.2.0-rc.2'; Newer = '1.2.0-rc10' }
        @{ Older = '1.2.0-beta'; Newer = '1.2.0-mac' }
        # Suffixes that are not prereleases
        @{ Older = '3.9'; Newer = '3.9a' }
        @{ Older = '3.9a'; Newer = '3.9b' }
        @{ Older = '3.9a'; Newer = '3.10' }
        @{ Older = '0.3.37'; Newer = '0.3.37-hotfix1' }
        @{ Older = '8.1.4'; Newer = '8.1.4-1' }
        @{ Older = '8.1.4-2'; Newer = '8.1.4-10' }
        @{ Older = '1.2.0'; Newer = '1.2.0-devolutions' }
        # Plain numbers
        @{ Older = '1.9.0'; Newer = '1.10.0' }
        @{ Older = '1.2'; Newer = '1.2.1' }
        @{ Older = '1.2.0'; Newer = '1.2.0.1' }
        @{ Older = 'v0.7.1'; Newer = '0.8.0' }
        @{ Older = '0.7.0'; Newer = 'v0.7.1' }
    ) {
        InModuleScope WingetMaintainerModule -Parameters @{ Older = $Older; Newer = $Newer } {
            $olderKey = Get-WingetSortableVersionKey -Version $Older
            $newerKey = Get-WingetSortableVersionKey -Version $Newer
            $olderKey -lt $newerKey | Should -BeTrue
            @($newerKey, $olderKey | Sort-Object)[0] | Should -Be $olderKey
        }
    }

    It 'returns an empty key without a version' {
        InModuleScope WingetMaintainerModule {
            Get-WingetSortableVersionKey -Version $null | Should -Be ''
        }
    }
}

Describe 'Test-PackageAndVersionInGithub' {
    It 'reports the release as the latest published version, not its release candidate' {
        InModuleScope WingetMaintainerModule {
            Mock Get-WingetPublishedVersionsFromGitHub {
                [PSCustomObject]@{ PackageExists = $true; Versions = @('1.1.0', '1.2.0', '1.2.0-rc1') }
            }
            $result = Test-PackageAndVersionInGithub -latestVersion '1.3.0' -wingetPackage 'Foo.Bar'
            $result.LatestPublishedVersion | Should -Be '1.2.0'
        }
    }
}
