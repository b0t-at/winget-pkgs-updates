$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repositoryRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force

Describe 'Pinned tools' {
    It 'pins a versioned HTTPS URL and a SHA-256 hash for every asset' {
        $pinsPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'modules/WingetMaintainerModule/PinnedTools.json'
        $pins = Get-Content -LiteralPath $pinsPath -Raw | ConvertFrom-Json -AsHashtable

        $pins.Keys | Sort-Object | Should -Be @('komac', 'wingetcreate', 'winmatsch')
        foreach ($tool in $pins.Values) {
            foreach ($asset in $tool.assets.Values) {
                $asset.url | Should -Match '^https://'
                $asset.url | Should -BeLike "*$($tool.version)*"
                $asset.sha256 | Should -Match '^[0-9A-F]{64}$' -Because $asset.url
            }
        }
    }

    It 'rejects a runtime without a pinned download' {
        InModuleScope WingetMaintainerModule {
            { Get-PinnedToolAsset -Name 'komac' -Runtime 'linux-x64' } | Should -Throw '*no pinned download for linux-x64*'
        }
    }

    Context 'installation' {
        BeforeEach {
            InModuleScope WingetMaintainerModule {
                $script:AliasValue = $null
                Mock Get-Command { $null } -ParameterFilter { $Name -eq 'testtool' }
                Mock New-Alias { $script:AliasValue = $Value }
                Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value 'content' -NoNewline }
                Mock Get-PinnedToolAsset {
                    [pscustomobject]@{
                        Version  = '1.0.0'
                        Url      = 'https://example.invalid/testtool.exe'
                        # SHA-256 of 'content'
                        Sha256   = 'ED7002B439E9AC845F22357D822BAC1444730FBDB6016D3EC9432297B9EC9F73'
                        FileName = 'testtool.exe'
                    }
                }
            }
            Push-Location TestDrive:\
            Remove-Item -Path 'testtool.exe' -ErrorAction SilentlyContinue
        }

        AfterEach { Pop-Location }

        It 'installs a download that matches the pinned hash' {
            InModuleScope WingetMaintainerModule {
                Install-PinnedTool -Name 'testtool'
                Split-Path -Leaf $script:AliasValue | Should -Be 'testtool.exe'
            }
        }

        It 'deletes and rejects a download that does not match' {
            InModuleScope WingetMaintainerModule {
                Mock Invoke-WebRequest { Set-Content -LiteralPath $OutFile -Value 'tampered' -NoNewline }

                { Install-PinnedTool -Name 'testtool' } | Should -Throw '*does not match its pinned SHA-256 hash*'
                $script:AliasValue | Should -BeNullOrEmpty
                Test-Path 'testtool.exe' | Should -BeFalse
            }
        }

        It 'verifies a file that is already in the working directory' {
            InModuleScope WingetMaintainerModule {
                Set-Content -Path 'testtool.exe' -Value 'planted' -NoNewline

                { Install-PinnedTool -Name 'testtool' } | Should -Throw '*does not match its pinned SHA-256 hash*'
                Assert-MockCalled Invoke-WebRequest -Times 0 -Exactly -Scope It
            }
        }
    }
}
