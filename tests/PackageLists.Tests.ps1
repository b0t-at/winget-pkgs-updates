$ErrorActionPreference = 'Stop'

# Windows runners have no yq; the Linux job covers the lists.
$skip = $IsWindows -and -not (Get-Command yq -ErrorAction Ignore)

BeforeAll {
    if ($IsWindows -and -not (Get-Command yq -ErrorAction Ignore)) { return }
    $repositoryRoot = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force -WarningAction SilentlyContinue
    $monitored = @(Get-MonitoredPackage -Path (Join-Path $repositoryRoot 'github-releases-monitored.yml'))
    $scripted = @(Get-MonitoredPackage -Path (Join-Path $repositoryRoot 'script-packages.yml'))
}

Describe 'Package lists' -Skip:$skip {
    It 'github-releases-monitored.yml matches its schema' {
        $json = ConvertTo-Json -InputObject $monitored -Depth 5
        Test-Json -Json $json -SchemaFile (Join-Path $repositoryRoot 'github-releases-monitored.schema.json') -ErrorAction Stop | Should -BeTrue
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
    ) {
        $monitored.id | Should -Not -Contain $_
    }
}
