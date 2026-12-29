BeforeAll {
    $modulePath = Join-Path $PSScriptRoot '../modules/WingetMaintainerModule/WingetMaintainerModule.psd1'
    $module = Import-Module $modulePath -Force -PassThru -DisableNameChecking
}

Describe 'Get-ScriptPackageVersion' {
    BeforeAll {
        # The function runs scripts/Packages/Update-<id>.ps1 below the current folder.
        $scripts = @{
            'Test.New'      = "param(`$WebsiteURL) [PSCustomObject]@{ Version = `$WebsiteURL.Split('/')[-1]; URLs = 'https://example.invalid/a.exe' }"
            'Test.Nothing'  = '[PSCustomObject]@{ SilentFail = $true }'
            'Test.Broken'   = "throw 'The website changed.'"
            'Test.NoNumber' = "[PSCustomObject]@{ Version = '.'; URLs = 'https://example.invalid/a.exe' }"
            'Test.Slow'     = 'Start-Sleep -Seconds 120'
        }
        $folder = New-Item -ItemType Directory (Join-Path $TestDrive 'scripts/Packages') -Force
        foreach ($id in $scripts.Keys) { Set-Content (Join-Path $folder "Update-$id.ps1") $scripts[$id] }

        Push-Location $TestDrive
        try {
            $packages = @([PSCustomObject]@{ id = 'Test.New'; websiteUrl = 'https://example.invalid/2.1.0' }) +
                @('Test.Nothing', 'Test.Broken', 'Test.NoNumber', 'Test.Slow' | ForEach-Object { [PSCustomObject]@{ id = $_ } })
            $versions = Get-ScriptPackageVersion -Packages $packages -TimeoutSeconds 15 -WarningVariable warnings -WarningAction SilentlyContinue
        }
        finally { Pop-Location }
    }

    It 'returns the version that the script finds' {
        $versions['Test.New'] | Should -Be '2.1.0'
    }

    It 'returns an empty version when there is no usable release' {
        $versions['Test.Nothing'] | Should -BeExactly ''
    }

    It 'leaves out <Id> and says why' -ForEach @(
        @{ Id = 'Test.Broken'; Reason = 'The website changed.' }
        @{ Id = 'Test.NoNumber'; Reason = "'.' is not a version." }
        @{ Id = 'Test.Slow'; Reason = 'The script did not finish within 15 seconds.' }
    ) {
        $versions.ContainsKey($Id) | Should -BeFalse
        "$warnings" | Should -BeLike "*${Id}: $Reason*"
    }
}

Describe 'Get-PeProductVersion' {
    It 'reads the same version as .NET' {
        $path = Join-Path $PSHOME 'System.Management.Automation.dll'
        $expected = [System.Diagnostics.FileVersionInfo]::GetVersionInfo($path)
        $actual = & $module { param($Path) Get-PeProductVersion -Path $Path } $path

        $actual.ProductVersion | Should -Be $expected.ProductVersion
        "$($actual.ProductVersionRaw)" | Should -Be ($expected.ProductMajorPart, $expected.ProductMinorPart, $expected.ProductBuildPart, $expected.ProductPrivatePart -join '.')
    }
}

Describe 'Update check of script packages' {
    BeforeAll {
        $published = @{
            Published = '1.9.0', '1.10.0'
            Newer     = '1.9.0', '1.10.0'
            Older     = '1.9.0', '1.10.0'
            # SublimeHQ.SublimeMerge.Dev and .Portable are packages of their own.
            Nested    = '2130', '2136', 'Dev', 'Portable'
        }
        $known = @{ 'Vendor.Published' = '1.10.0'; 'Vendor.Newer' = '1.11.0'; 'Vendor.Older' = '1.9.5'; 'Vendor.Nested' = '2140'; 'Vendor.None' = '' }
        $result = & $module {
            param($Known, $Published)
            $invoker = {
                param([string] $Query)
                $repository = @{}
                foreach ($alias in [regex]::Matches($Query, '(p\d+): object\(expression: "master:manifests/v/Vendor/([^"]+)"')) {
                    $repository[$alias.Groups[1].Value] = @{ entries = @($Published[$alias.Groups[2].Value] | ForEach-Object { @{ name = $_; type = 'tree' } }) }
                }
                @{ data = @{ repository = $repository } }
            }.GetNewClosure()
            Select-GitHubPackagesNeedingUpdate -Packages @($Known.Keys | ForEach-Object { [PSCustomObject]@{ id = $_ } }) -KnownVersions $Known -GraphQlInvoker $invoker
        } $known $published
    }

    It '<Id> is included for its new version' -ForEach @(@{ Id = 'Vendor.Newer'; Version = '1.11.0' }, @{ Id = 'Vendor.Nested'; Version = '2140' }) {
        $entry = $result.Include | Where-Object { $_.Package.id -eq $Id }
        $entry.Reason | Should -Be 'NewVersion'
        $entry.Version | Should -Be $Version
    }

    It '<Id> is skipped: <Reason>' -ForEach @(
        @{ Id = 'Vendor.Published'; Reason = 'AlreadyPublished' }
        @{ Id = 'Vendor.Older'; Reason = 'OlderThanPublished' }
        @{ Id = 'Vendor.None'; Reason = 'NoUsableRelease' }
    ) {
        ($result.Skipped | Where-Object { $_.Package.id -eq $Id }).Reason | Should -Be $Reason
        $result.Include.Package.id | Should -Not -Contain $Id
    }

    It 'names the published version that is newer' {
        ($result.Skipped | Where-Object Reason -EQ 'OlderThanPublished').PublishedVersion | Should -Be '1.10.0'
    }
}

Describe 'Update-WingetPackage with an older version' {
    BeforeAll {
        Mock -ModuleName WingetMaintainerModule Test-GitHubToken { 'test-token' }
        Mock -ModuleName WingetMaintainerModule Get-VersionAndUrl { [PSCustomObject]@{ Version = '1.9.5'; URLs = 'https://example.invalid/a.exe'; ReleaseNotes = $null } }
        Mock -ModuleName WingetMaintainerModule Get-WingetPublishedVersionsFromGitHub { [PSCustomObject]@{ PackageExists = $true; Versions = '1.9.0', '1.10.0' } }
        Mock -ModuleName WingetMaintainerModule Test-ExistingPRs { $true }
        Mock -ModuleName WingetMaintainerModule Write-StepOutput { }
    }

    It 'stops a script package and says why' {
        (Update-WingetPackage -WingetPackage 'Test.Package').Reason | Should -Be 'OlderThanPublished'
        Should -Invoke -ModuleName WingetMaintainerModule Write-StepOutput -ParameterFilter { $Values.detail -like '*1.9.5*1.10.0 is already published*' }
    }

    It 'does not apply to a version that was passed in' {
        (Update-WingetPackage -WingetPackage 'Test.Package' -latestVersion '1.9.5' -latestVersionURL 'https://example.invalid/a.exe').Reason | Should -Be 'PRExists'
    }
}
