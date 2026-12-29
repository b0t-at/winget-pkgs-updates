$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repositoryRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force

InModuleScope WingetMaintainerModule {
    Describe 'Manifest rules' {
        BeforeAll {
            # Changes are applied to a valid manifest set; $null removes a file.
            function New-TestManifestSet {
                param([hashtable] $Installer = @{}, [hashtable] $Files = @{})

                $entry = @{
                    Architecture    = 'x64'
                    InstallerUrl    = 'https://example.invalid/app.exe'
                    InstallerSha256 = 'A' * 64
                }
                foreach ($name in $Installer.Keys) { $entry[$name] = $Installer[$name] }

                $all = [ordered]@{
                    'Test.App.installer.yaml'    = @{ PackageIdentifier = 'Test.App'; PackageVersion = '1.0'; ManifestType = 'installer'; InstallerType = 'exe'; Installers = @($entry) }
                    'Test.App.locale.en-US.yaml' = @{ PackageIdentifier = 'Test.App'; PackageVersion = '1.0'; ManifestType = 'defaultLocale'; PackageLocale = 'en-US' }
                    'Test.App.yaml'              = @{ PackageIdentifier = 'Test.App'; PackageVersion = '1.0'; ManifestType = 'version'; DefaultLocale = 'en-US' }
                }
                foreach ($name in $Files.Keys) { $all[$name] = $Files[$name] }

                $documents = foreach ($name in $all.Keys) {
                    if ($null -ne $all[$name]) { [pscustomobject]@{ Name = $name; Path = $name; Data = $all[$name] } }
                }
                return ConvertTo-ManifestSet -Documents @($documents) -Source 'test'
            }

            function New-TestLocale {
                param([string] $Locale)
                return @{ PackageIdentifier = 'Test.App'; PackageVersion = '1.0'; ManifestType = 'locale'; PackageLocale = $Locale }
            }
        }

        It 'accept a valid manifest set' {
            $set = New-TestManifestSet -Files @{ 'Test.App.locale.de-DE.yaml' = New-TestLocale 'de-DE' }

            Test-ManifestFileSet -ManifestSet $set -Documents $set.Documents | Should -BeNullOrEmpty
            Test-ManifestCollisions -ManifestSet $set | Should -BeNullOrEmpty
            Test-ManifestTypeAndLocalePolicy -ManifestSet $set | Should -BeNullOrEmpty
            Test-InstallerTypeMatchesUrl -ManifestSet $set | Should -BeNullOrEmpty
            Test-ManifestIdentity -ManifestSet $set | Should -BeNullOrEmpty
            Test-OptionalManifests -ManifestSet $set | Should -BeNullOrEmpty
            Test-InstallerEntries -ManifestSet $set | Should -BeNullOrEmpty
        }

        Context 'Test-ManifestFileSet' {
            It 'reports an unexpected and a missing file' {
                $set = New-TestManifestSet -Files @{
                    'Test.App.locale.de-DE.yaml' = New-TestLocale 'fr-FR'
                }

                $messages = @(Test-ManifestFileSet -ManifestSet $set -Documents $set.Documents)

                $messages | Should -HaveCount 2
                $messages[0] | Should -BeLike "Unexpected manifest file 'Test.App.locale.de-DE.yaml'*"
                $messages[1] | Should -BeLike "Expected manifest file 'Test.App.locale.fr-FR.yaml' is missing*"
            }

            It 'reports a set without installer data' {
                $set = New-TestManifestSet -Files @{ 'Test.App.installer.yaml' = $null }

                Test-ManifestFileSet -ManifestSet $set -Documents $set.Documents |
                    Should -Be 'Installer manifest data not found in local manifest set.'
            }

            It 'expects one file for a singleton' {
                $singleton = @{ PackageIdentifier = 'Test.App'; PackageVersion = '1.0'; ManifestType = 'singleton'; Installers = @(@{ Architecture = 'x64' }) }
                $set = New-TestManifestSet -Files @{
                    'Test.App.installer.yaml' = $null; 'Test.App.locale.en-US.yaml' = $null; 'Test.App.yaml' = $singleton
                }

                Test-ManifestFileSet -ManifestSet $set -Documents $set.Documents | Should -BeNullOrEmpty
            }
        }

        Context 'Test-ManifestCollisions' {
            It 'reports two manifests for one locale' {
                $set = New-TestManifestSet -Files @{
                    'Test.App.locale.de-DE.yaml' = New-TestLocale 'de-DE'
                    'Test.App.locale.de.yaml'    = New-TestLocale 'DE-de'
                }

                Test-ManifestCollisions -ManifestSet $set | Should -BeLike 'Duplicate locale manifest detected for PackageLocale*'
            }

            It 'reports a repeated installer and its URL' {
                $entry = @{ Architecture = 'x64'; InstallerUrl = 'https://example.invalid/app.exe' }
                $set = New-TestManifestSet -Files @{
                    'Test.App.installer.yaml' = @{ PackageIdentifier = 'Test.App'; ManifestType = 'installer'; InstallerType = 'exe'; Installers = @($entry, $entry.Clone()) }
                }

                $messages = @(Test-ManifestCollisions -ManifestSet $set)

                $messages | Should -HaveCount 2
                $messages[0] | Should -BeLike "Duplicate installer entry detected for Architecture='x64'*InstallerType='exe'*"
                $messages[1] | Should -BeLike 'Duplicate InstallerUrl detected*'
            }

            It 'accepts one URL for two architectures' {
                $set = New-TestManifestSet -Files @{
                    'Test.App.installer.yaml' = @{ ManifestType = 'installer'; Installers = @(
                            @{ Architecture = 'x64'; InstallerUrl = 'https://example.invalid/app.exe' }
                            @{ Architecture = 'arm64'; InstallerUrl = 'https://example.invalid/app.exe' }
                        )
                    }
                }

                Test-ManifestCollisions -ManifestSet $set | Should -BeNullOrEmpty
            }
        }

        Context 'Test-ManifestTypeAndLocalePolicy' {
            It 'reports a <Type> manifest with the wrong file name' -ForEach @(
                @{ Type = 'installer'; Expected = "Installer manifest must be named 'Test.App.installer.yaml', got 'Wrong.yaml'." }
                @{ Type = 'defaultLocale'; Expected = "DefaultLocale manifest must be named 'Test.App.locale.de-DE.yaml', got 'Wrong.yaml'." }
                @{ Type = 'locale'; Expected = "Locale manifest must be named 'Test.App.locale.de-DE.yaml', got 'Wrong.yaml'." }
                @{ Type = 'singleton'; Expected = "Singleton manifest must be named 'Test.App.yaml', got 'Wrong.yaml'." }
            ) {
                $set = New-TestManifestSet -Files @{
                    'Wrong.yaml' = @{ PackageIdentifier = 'Test.App'; ManifestType = $Type; PackageLocale = 'de-DE' }
                }

                Test-ManifestTypeAndLocalePolicy -ManifestSet $set | Should -Be $Expected
            }

            It 'reports a locale manifest that repeats the default locale' {
                $set = New-TestManifestSet
                $set.LocaleDocuments = @(New-TestLocale 'en-us')

                Test-ManifestTypeAndLocalePolicy -ManifestSet $set | Should -BeLike "Locale manifest duplicates the default locale 'en-US'*"
            }
        }

        Context 'Test-InstallerTypeMatchesUrl' {
            It 'reports <Type> with <File>' -ForEach @(
                @{ Type = 'msi'; File = 'app.exe' }
                @{ Type = 'msix'; File = 'app.msi' }
                @{ Type = 'appx'; File = 'app.msix' }
                @{ Type = 'zip'; File = 'app.exe' }
                @{ Type = 'portable'; File = 'app.msi' }
            ) {
                $set = New-TestManifestSet -Installer @{ InstallerType = $Type; InstallerUrl = "https://example.invalid/$File" }

                Test-InstallerTypeMatchesUrl -ManifestSet $set | Should -BeLike "InstallerType '$Type' should*$File'."
            }

            It 'accepts <Type> with <File>' -ForEach @(
                @{ Type = 'msi'; File = 'APP.MSI?download=1' }
                @{ Type = 'msix'; File = 'app.msixbundle' }
                @{ Type = 'appx'; File = 'app.appxbundle' }
                @{ Type = 'portable'; File = 'app.exe' }
                @{ Type = 'exe'; File = 'download' }
            ) {
                $set = New-TestManifestSet -Installer @{ InstallerType = $Type; InstallerUrl = "https://example.invalid/$File" }

                Test-InstallerTypeMatchesUrl -ManifestSet $set | Should -BeNullOrEmpty
            }

            It 'reports a nested type without nested files' {
                $set = New-TestManifestSet -Installer @{ InstallerType = 'zip'; InstallerUrl = 'https://example.invalid/app.zip'; NestedInstallerType = 'exe' }

                Test-InstallerTypeMatchesUrl -ManifestSet $set | Should -BeLike 'Nested installer metadata must provide both*'
            }

            It 'reports a nested type for a URL that is no archive' {
                $set = New-TestManifestSet -Installer @{
                    InstallerUrl = 'https://example.invalid/app.msi'; NestedInstallerType = 'exe'; NestedInstallerFiles = @(@{ RelativeFilePath = 'app.exe' })
                }

                Test-InstallerTypeMatchesUrl -ManifestSet $set | Should -BeLike "NestedInstallerType 'exe' requires an archive-like installer URL*"
            }
        }

        Context 'Test-ManifestIdentity' {
            It 'reports a missing identifier and version' {
                $set = ConvertTo-ManifestSet -Source 'test' -Documents @([pscustomobject]@{ Name = 'a.yaml'; Data = @{ ManifestType = 'version' } })

                Test-ManifestIdentity -ManifestSet $set | Should -Be @(
                    'PackageIdentifier is missing from the manifest set.'
                    'PackageVersion is missing from the manifest set.'
                )
            }

            It 'reports files that disagree' {
                $set = New-TestManifestSet -Files @{ 'Test.App.yaml' = @{ PackageIdentifier = 'Test.Other'; PackageVersion = '2.0'; ManifestType = 'version' } }

                Test-ManifestIdentity -ManifestSet $set | Should -Be @(
                    'PackageIdentifier is inconsistent across manifest files: Test.App, Test.Other'
                    'PackageVersion is inconsistent across manifest files: 1.0, 2.0'
                )
            }
        }

        Context 'Test-OptionalManifests' {
            It 'warns about missing version and locale manifests' {
                $set = New-TestManifestSet -Files @{ 'Test.App.yaml' = $null; 'Test.App.locale.en-US.yaml' = $null }

                $messages = @(Test-OptionalManifests -ManifestSet $set)

                $messages | Should -HaveCount 2
                $messages[0] | Should -BeLike 'Version manifest not found*'
                $messages[1] | Should -BeLike 'No locale manifest was found*'
            }
        }

        Context 'Test-InstallerEntries' {
            It 'reports a set without installers' {
                $set = New-TestManifestSet -Files @{ 'Test.App.installer.yaml' = @{ ManifestType = 'installer' } }

                Test-InstallerEntries -ManifestSet $set | Should -Be 'No Installers entries were found in the manifest set.'
            }

            It 'reports a missing URL and hash' {
                $set = New-TestManifestSet -Installer @{ InstallerUrl = ''; InstallerSha256 = $null }

                Test-InstallerEntries -ManifestSet $set | Should -Be @('InstallerUrl is missing for x64.', 'InstallerSha256 is missing for x64.')
            }

            It 'reports a hash that is not SHA256' {
                $set = New-TestManifestSet -Installer @{ InstallerSha256 = 'abc'; Architecture = $null }

                Test-InstallerEntries -ManifestSet $set |
                    Should -Be "InstallerSha256 'abc' for unknown architecture is not a valid 64-character SHA256 hash."
            }
        }
    }
}
