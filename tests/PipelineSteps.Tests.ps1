$ErrorActionPreference = 'Stop'

BeforeAll {
    $repositoryRoot = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force -WarningAction SilentlyContinue
    . (Join-Path $repositoryRoot 'scripts/pipeline/PipelineSteps.ps1')

    function New-Manifest {
        param([string] $Folder, [string] $Id)
        New-Item -ItemType Directory -Path $Folder -Force | Out-Null
        Set-Content "$Folder/$Id.installer.yaml" "# comment`nPackageIdentifier: $Id`nInstallers:`n- InstallerSha256: $('a' * 64)"
    }
}

Describe 'Get-GeneratedPackage' {
    BeforeEach {
        $manifests = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
    }

    It 'builds matrix entries from artifacts and the package list' {
        New-Manifest "$manifests/manifest__Vendor.App__1.0" 'Vendor.App'
        New-Manifest "$manifests/manifest__Vendor.Tool__2__0" 'Vendor.Tool'
        $artifacts = @(
            [PSCustomObject]@{ id = 11; name = 'manifest__Vendor.App__1.0' }
            [PSCustomObject]@{ id = 12; name = 'manifest__Vendor.Tool__2.0' }
            [PSCustomObject]@{ id = 13; name = 'generation-outcome__Vendor.Bad' }
        )
        $selected = '[{"id":"Vendor.App","allowStructuralRewrite":true},{"id":"Vendor.Tool"}]' | ConvertFrom-Json

        $result = @(Get-GeneratedPackage -Artifacts $artifacts -Selected $selected -ManifestIndex (Get-ManifestIndex $manifests))

        $result.PackageName | Should -Be @('Vendor.App', 'Vendor.Tool')
        $result.artifactId | Should -Be @(11, 12)
        $result.allowStructuralRewrite | Should -Be @($true, $false)
        $result[0].manifestHash | Should -Match '^[0-9A-F]{64}$'
        ($result | ForEach-Object { ConvertTo-MatrixJson @($_) } | Select-Object -First 1 | ConvertFrom-Json).include[0].installerHashes.Count | Should -Be 1
    }

    It 'finds a manifest that was downloaded without its own folder' {
        New-Manifest $manifests 'Vendor.App'
        $artifacts = @([PSCustomObject]@{ id = 11; name = 'manifest__Vendor.App__1.0' })
        (Get-GeneratedPackage -Artifacts $artifacts -Selected @() -ManifestIndex (Get-ManifestIndex $manifests)).version | Should -Be '1.0'
    }

    It 'fails when an uploaded manifest is missing' {
        $artifacts = @([PSCustomObject]@{ id = 11; name = 'manifest__Vendor.App__1.0' })
        { Get-GeneratedPackage -Artifacts $artifacts -Selected @() -ManifestIndex @{} } | Should -Throw '*Vendor.App*'
    }

    It 'accepts a run without manifests' {
        @(Get-GeneratedPackage -Artifacts @() -Selected @() -ManifestIndex (Get-ManifestIndex $manifests)).Count | Should -Be 0
        ConvertTo-MatrixJson @() | Should -Be '{"include":[]}'
    }
}

Describe 'Select-ValidatedPackage' {
    It 'returns only entries of the generated matrix that have a marker' {
        $generated = '[{"PackageName":"Vendor.App","version":"1.0","artifactId":11},{"PackageName":"Vendor.Bad","version":"1.0","artifactId":12}]' | ConvertFrom-Json
        $names = 'validated__Vendor.App__1.0', 'validated__Vendor.Bad__2.0', 'validated__Vendor.Injected__1.0'
        $result = @(Select-ValidatedPackage -Generated $generated -ArtifactNames $names)
        $result.artifactId | Should -Be @(11)
    }
}

Describe 'Format-GenerationSummary' {
    It 'groups packages by reason and keeps the table intact' {
        $text = Format-GenerationSummary @(
            [PSCustomObject]@{ package = 'B'; reason = 'Failed'; version = '1'; code = '1'; error = "a|b`nc" }
            [PSCustomObject]@{ package = 'A'; reason = 'QuestionsRequired'; version = $null; code = 'ARCH_CONFLICT'; error = 'x' }
        )
        $text | Should -Match 'safety-question decision \(1\)'
        $text | Should -Match 'Failed generations \(1\)'
        $text | Should -Not -Match 'upstream verdicts'
        $text | Should -Match ([regex]::Escape('| B | 1 | 1 | a\|b c |'))
        $text | Should -Match ([regex]::Escape('| A | - | ARCH_CONFLICT | x |'))
    }

    It 'is empty when every package produced a manifest' {
        Format-GenerationSummary @() | Should -BeNullOrEmpty
    }
}

Describe 'Write-GenerationOutcome.ps1' {
    It '<Reason> becomes <Expected>' -ForEach @(
        @{ Reason = 'QuestionsRequired'; Expected = 'QuestionsRequired' }
        @{ Reason = 'PRExists'; Expected = 'PRExists' }
        @{ Reason = 'GeneratorFailed'; Expected = 'Failed' }
        @{ Reason = 'UnhandledError'; Expected = 'Failed' }
        @{ Reason = $null; Expected = 'Failed' }
    ) {
        $env:PACKAGE_NAME = 'Vendor.App'
        $env:GENERATE_OUTPUTS = if ($Reason) { @{ reason = $Reason; 'error-code' = 'E1'; error = 'Broken' } | ConvertTo-Json } else { '{}' }
        Push-Location $TestDrive
        try {
            & (Join-Path $repositoryRoot 'scripts/pipeline/Write-GenerationOutcome.ps1') | Out-Null
            $outcome = Get-Content ./generation-outcome/outcome.json -Raw | ConvertFrom-Json
        }
        finally {
            Pop-Location
            $env:PACKAGE_NAME = $env:GENERATE_OUTPUTS = $null
        }
        $outcome.reason | Should -Be $Expected
        $outcome.error | Should -Not -BeNullOrEmpty
    }
}

Describe 'Write-StepOutput' {
    It 'keeps every value on its own line' {
        $env:GITHUB_OUTPUT = Join-Path $TestDrive 'output.txt'
        try { Write-StepOutput ([ordered]@{ error = "first`r`nreason=Injected"; count = 0 }) }
        finally {
            $lines = Get-Content $env:GITHUB_OUTPUT
            $env:GITHUB_OUTPUT = $null
        }
        $lines | Should -Be @('error=first reason=Injected', 'count=0')
    }
}
