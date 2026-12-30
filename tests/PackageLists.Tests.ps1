$ErrorActionPreference = 'Stop'

BeforeAll {
    $repositoryRoot = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force -WarningAction SilentlyContinue
    $monitored = @(Get-MonitoredPackage -Path (Join-Path $repositoryRoot 'github-releases-monitored.yml'))
    $scripted = @(Get-MonitoredPackage -Path (Join-Path $repositoryRoot 'script-packages.yml'))
}

Describe 'Package lists' {
    It 'github-releases-monitored.yml matches its schema' {
        # Read directly: Get-MonitoredPackage joins the URLs of an entry.
        $json = (& yq --input-format yaml --output-format json '.' (Join-Path $repositoryRoot 'github-releases-monitored.yml')) -join "`n"
        Test-Json -Json $json -SchemaFile (Join-Path $repositoryRoot 'github-releases-monitored.schema.json') -ErrorAction Stop | Should -BeTrue
    }

    It 'rejects <Name>' -ForEach @(
        @{ Name = 'several URLs in one string'; Url = 'https://example.com/a.exe https://example.com/b.exe' }
        @{ Name = 'an invalid URL in a list'; Url = @('https://example.com/a.exe', 'example.com/b.exe') }
        @{ Name = 'a list with a single URL'; Url = @('https://example.com/a.exe') }
    ) {
        $json = ConvertTo-Json -InputObject @(@{ id = 'Vendor.App'; repo = 'vendor/app'; url = $Url }) -Depth 5
        Test-Json -Json $json -SchemaFile (Join-Path $repositoryRoot 'github-releases-monitored.schema.json') -ErrorAction SilentlyContinue | Should -BeFalse
    }

    It 'reads a URL list like the same URLs in one string' {
        $list = Join-Path $TestDrive 'list.yml'
        $text = Join-Path $TestDrive 'text.yml'
        Set-Content $list "- id: Vendor.App`n  url:`n    - https://example.com/a.exe`n    - https://example.com/b.exe|x64"
        Set-Content $text "- id: Vendor.App`n  url: https://example.com/a.exe https://example.com/b.exe|x64"
        $fromList = Get-MonitoredPackage -Path $list
        $fromList.url | Should -BeExactly 'https://example.com/a.exe https://example.com/b.exe|x64'
        Get-PackageEntryHash $fromList | Should -Be (Get-PackageEntryHash (Get-MonitoredPackage -Path $text))
    }

    It 'lists every package once' {
        $duplicates = @($monitored.id) + @($scripted.id) | Group-Object | Where-Object Count -GT 1
        $duplicates.Name | Should -BeNullOrEmpty
    }

    It 'has a script for every script package' {
        foreach ($package in $scripted) {
            Join-Path $repositoryRoot "scripts/Packages/Update-$($package.id).ps1" | Should -Exist
        }
    }

    It 'uses only known keys for script packages' {
        $scripted | ForEach-Object { $_.PSObject.Properties.Name } | Sort-Object -Unique |
            Should -BeIn @('id', 'websiteUrl', 'with', 'ignoreUpstreamVerdict')
    }

    It 'references existing override packs' {
        foreach ($pack in $monitored.overridePack | Where-Object { $_ }) {
            Join-Path $repositoryRoot $pack | Should -Exist
        }
    }

    It 'pins the stream of stream-versioned packages' {
        # Without a pin OpenJS.Electron.39 once resolved to 43.4.0.
        (Get-WingetStreamConfigViolation -Packages $monitored).Message | Should -BeNullOrEmpty
    }

    It 'does not monitor <_>, which is excluded for a documented reason' -ForEach @(
        'benaclejames.VRCFaceTracking'
        'SVGExplorerExtension.SVGExplorerExtension'
        'Gruntwork.Terragrunt'
        'Harmonoid.Harmonoid'
    ) {
        $monitored.id | Should -Not -Contain $_
    }
}
