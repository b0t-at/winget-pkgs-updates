$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repositoryRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force

InModuleScope WingetMaintainerModule {
    Describe 'Published manifest rules' {
        BeforeAll {
            function New-TestManifestSet {
                param(
                    [string] $Version,
                    [hashtable] $Properties = @{},
                    [hashtable[]] $Installers = @(@{ Architecture = 'x64' })
                )

                $data = @{ PackageIdentifier = 'Test.App'; PackageVersion = $Version; ManifestType = 'installer'; Installers = $Installers } + $Properties
                return ConvertTo-ManifestSet -Source $Version -Documents @([pscustomobject]@{ Name = 'Test.App.installer.yaml'; Data = $data })
            }
        }

        Context 'Test-VersionNotPublished' {
            It 'accepts a new version, also without any published one' {
                $current = New-TestManifestSet '1.1'

                Test-VersionNotPublished -CurrentManifestSet $current -PublishedManifestSets @(New-TestManifestSet '1.0') | Should -BeNullOrEmpty
                Test-VersionNotPublished -CurrentManifestSet $current -PublishedManifestSets @() | Should -BeNullOrEmpty
            }

            It 'reports a published version' {
                Test-VersionNotPublished -CurrentManifestSet (New-TestManifestSet '1.0') -PublishedManifestSets @(New-TestManifestSet '1.0') |
                    Should -Be 'Package version 1.0 is already published in winget-pkgs.'
            }

            It 'reports every version that is the same number written differently' {
                $published = @(New-TestManifestSet '1.0.0'), (New-TestManifestSet '1.01'), (New-TestManifestSet '1')

                Test-VersionNotPublished -CurrentManifestSet (New-TestManifestSet '1.0') -PublishedManifestSets $published | Should -Be @(
                    'Package version 1.0 normalizes to the same numeric alias as published version 1.0.0.'
                    'Package version 1.0 normalizes to the same numeric alias as published version 1.'
                )
            }
        }

        Context 'Test-InstallerHashNotPublished' {
            BeforeAll {
                $current = New-TestManifestSet '2.0' -Installers @{ Architecture = 'x64'; InstallerSha256 = 'ab' * 32 }
            }

            It 'reports a hash of another version, whatever its case' {
                $published = New-TestManifestSet '1.0' -Installers @{ Architecture = 'x86'; InstallerSha256 = 'AB' * 32 }

                Test-InstallerHashNotPublished -CurrentManifestSet $current -PublishedManifestSets @($published) |
                    Should -Be "Installer SHA256 $('AB' * 32) already exists in published version 1.0 (x86)."
            }

            It 'accepts new hashes and ignores the same version' {
                $published = @(
                    New-TestManifestSet '1.0' -Installers @{ Architecture = 'x64'; InstallerSha256 = 'cd' * 32 }
                    New-TestManifestSet '2.0' -Installers @{ Architecture = 'x64'; InstallerSha256 = 'ab' * 32 }
                )

                Test-InstallerHashNotPublished -CurrentManifestSet $current -PublishedManifestSets $published | Should -BeNullOrEmpty
                Test-InstallerHashNotPublished -CurrentManifestSet $current -PublishedManifestSets @() | Should -BeNullOrEmpty
            }
        }

        Context 'Get-BaselineManifestSet' {
            It 'returns the newest other version' {
                $published = '1.9', '1.10', '1.10-rc1', '2.0' | ForEach-Object { New-TestManifestSet $_ }

                (Get-BaselineManifestSet -CurrentManifestSet (New-TestManifestSet '2.0') -PublishedManifestSets $published).PackageVersion |
                    Should -Be '1.10'
            }

            It 'returns nothing without another version' {
                Get-BaselineManifestSet -CurrentManifestSet (New-TestManifestSet '2.0') -PublishedManifestSets @() | Should -BeNullOrEmpty
            }
        }

        Context 'Test-InstallerMetadataConsistency' {
            It 'reports metadata that the new version lost' {
                $previous = New-TestManifestSet '1.0' -Properties @{ Scope = 'machine' }

                Test-InstallerMetadataConsistency -CurrentManifestSet (New-TestManifestSet '2.0') -PreviousManifestSet $previous | Should -Be @(
                    'Missing property Scope compared to published version 1.0'
                    "Missing installer property Scope for architecture 'x64' compared to published version 1.0"
                )
            }

            It 'accepts metadata that moved to the installer entries' {
                $previous = New-TestManifestSet '1.0' -Properties @{ Scope = 'machine' }
                $current = New-TestManifestSet '2.0' -Installers @{ Architecture = 'x64'; Scope = 'machine' }

                Test-InstallerMetadataConsistency -CurrentManifestSet $current -PreviousManifestSet $previous | Should -BeNullOrEmpty
            }

            It 'compares entries of the same scope' {
                $user = @{ Architecture = 'x64'; Scope = 'user' }
                $machine = @{ Architecture = 'x64'; Scope = 'machine'; ElevationRequirement = 'elevatesSelf' }
                $previous = New-TestManifestSet '1.0' -Installers $user, $machine

                Test-InstallerMetadataConsistency -CurrentManifestSet (New-TestManifestSet '2.0' -Installers $user, $machine) -PreviousManifestSet $previous |
                    Should -BeNullOrEmpty
                Test-InstallerMetadataConsistency -CurrentManifestSet (New-TestManifestSet '2.0' -Installers $user, @{ Architecture = 'x64'; Scope = 'machine' }) -PreviousManifestSet $previous |
                    Should -Be "Missing installer property ElevationRequirement for architecture 'x64' compared to published version 1.0"
            }

            It 'requires nested metadata only for archives (<Type>: <Count> messages)' -ForEach @(
                @{ Type = 'zip'; Count = 2 }
                @{ Type = 'exe'; Count = 0 }
            ) {
                $previous = New-TestManifestSet '1.0' -Properties @{ InstallerType = 'zip'; NestedInstallerType = 'exe' }
                $current = New-TestManifestSet '2.0' -Properties @{ InstallerType = $Type }

                @(Test-InstallerMetadataConsistency -CurrentManifestSet $current -PreviousManifestSet $previous) | Should -HaveCount $Count
            }
        }

        Context 'Test-UpstreamDomainChange' {
            BeforeAll {
                $previous = New-TestManifestSet '1.0' -Installers @{ Architecture = 'x64'; InstallerUrl = 'https://old.invalid/1.exe' }
            }

            It 'warns about a new download host' {
                $current = New-TestManifestSet '2.0' -Installers @{ Architecture = 'x64'; InstallerUrl = 'https://new.invalid/2.exe' }

                Test-UpstreamDomainChange -CurrentManifestSet $current -PreviousManifestSet $previous |
                    Should -BeLike "Installer download host changed from 'old.invalid' to include 'new.invalid'*"
            }

            It 'accepts the same host' {
                $current = New-TestManifestSet '2.0' -Installers @{ Architecture = 'x64'; InstallerUrl = 'https://OLD.invalid/2.exe' }

                Test-UpstreamDomainChange -CurrentManifestSet $current -PreviousManifestSet $previous | Should -BeNullOrEmpty
            }
        }
    }
}
