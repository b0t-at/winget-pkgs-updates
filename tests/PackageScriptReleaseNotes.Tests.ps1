BeforeAll {
    $repositoryRoot = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force

    function Invoke-PackageScript {
        # Same name as in Get-VersionAndUrl: the KONNEKT script reads it from its caller.
        param([string] $WingetPackage)
        & (Join-Path $repositoryRoot "scripts/Packages/Update-$WingetPackage.ps1") -WebsiteURL '' -wingetPackage $WingetPackage
    }

    function New-WebsiteResponse {
        # The scripts read .Content and .Links, or use the response as a string.
        param([string] $Content, [string[]] $Links = @())
        $Content |
            Add-Member -NotePropertyName Content -NotePropertyValue $Content -PassThru |
            Add-Member -NotePropertyName Links -NotePropertyValue @($Links | ForEach-Object { [pscustomobject]@{ href = $_ } }) -PassThru
    }
}

Describe 'Release notes of the package scripts' {
    # Update-WingetPackage adds the ReleaseNotes key. GitButler.GitButler 0.23.8
    # was published with a second key inside the text because the script did too.

    It 'returns the GitButler notes as plain text' {
        Mock Invoke-WebRequest {
            New-WebsiteResponse -Content (@{
                    version   = '1.2.3'
                    notes     = "## Changes`n`n- First`n- Second`n"
                    platforms = @{ 'windows-x86_64' = @{ url = 'https://example.invalid/GitButler_1.2.3_x64.msi.zip' } }
                } | ConvertTo-Json -Depth 5)
        }

        $latest = Invoke-PackageScript 'GitButler.GitButler'

        $latest.Version | Should -Be '1.2.3'
        $latest.URLs | Should -Be 'https://example.invalid/GitButler_1.2.3_x64.msi'
        $latest.ReleaseNotes | Should -Be "## Changes`n`n- First`n- Second"
    }

    Context 'KONNEKT' {
        BeforeAll {
            $installerUrl = 'https://example.invalid/konnekt-X64-1.2.3.0.Msi'
        }

        It 'returns the notes as plain text' {
            Mock Invoke-WebRequest {
                New-WebsiteResponse -Links $installerUrl -Content (
                    '<h3>1.2.3</h3><p>Added</p><ul><li>First</li></ul><p>Fixed</p><ul><li>Second</li></ul><p>Downloads</p>' +
                    '<h3>1.2.2</h3><p>Fixed</p><ul><li>Old</li></ul>')
            }

            $latest = Invoke-PackageScript 'glueckkanja.KONNEKT'

            $latest.Version | Should -Be '1.2.3'
            $latest.URLs | Should -Be $installerUrl
            $latest.ReleaseNotes | Should -Be "* Added`n  - First`n* Fixed`n  - Second"
        }

        It 'returns no notes when the changelog lacks the version' {
            Mock Invoke-WebRequest {
                New-WebsiteResponse -Links $installerUrl -Content '<h3>1.2.2</h3><p>Fixed</p><ul><li>Old</li></ul>'
            }

            (Invoke-PackageScript 'glueckkanja.KONNEKT').ReleaseNotes | Should -BeNullOrEmpty
        }

        It 'skips a public beta' {
            $betaUrl = 'https://example.invalid/konnekt-X64-2.0.0.5.Msi'
            Mock Invoke-WebRequest {
                New-WebsiteResponse -Links $betaUrl, $installerUrl -Content (
                    '<h3>2.0.0 Public beta (Published 2026-11-30)</h3><div>Add:</div><ul><li>Beta</li></ul>' +
                    '<h3>1.2.3 (Published 2026-07-15)</h3><div>Fix:</div><ul><li>Stable</li></ul>')
            }

            $latest = Invoke-PackageScript 'glueckkanja.KONNEKT'

            $latest.Version | Should -Be '1.2.3'
            $latest.URLs | Should -Be $installerUrl
            $latest.ReleaseNotes | Should -Be "* Fix:`n  - Stable"
        }

        It 'skips the run when the changelog only links a beta' {
            Mock Invoke-WebRequest {
                New-WebsiteResponse -Links $installerUrl -Content '<h3>1.2.3 Public beta</h3><div>Add:</div><ul><li>Beta</li></ul>'
            }

            (Invoke-PackageScript 'glueckkanja.KONNEKT').SilentFail | Should -BeTrue
        }

        It 'includes breaking changes and decodes HTML' {
            Mock Invoke-WebRequest {
                New-WebsiteResponse -Links $installerUrl -Content (
                    '<h3>1.2.3</h3><div>Intro</div><div>Add:</div><ul><li>First</li></ul>' +
                    '<div>Breaking changes:</div><ul><li>Can&#x27;t be turned off</li></ul>' +
                    '<div>Downloads</div><ul><li>Installer</li></ul>')
            }

            (Invoke-PackageScript 'glueckkanja.KONNEKT').ReleaseNotes |
                Should -Be "* Add:`n  - First`n* Breaking changes:`n  - Can't be turned off"
        }
    }
}
