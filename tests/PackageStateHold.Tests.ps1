$ErrorActionPreference = 'Stop'

BeforeAll {
    $repositoryRoot = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force -WarningAction SilentlyContinue
    . (Join-Path $repositoryRoot 'scripts/pipeline/PipelineSteps.ps1')

    $package = [PSCustomObject]@{ id = 'Vendor.App'; repo = 'vendor/app'; url = 'https://example.com/{VERSION}.exe' }
}

Describe 'Get-PackageEntryHash' {
    It 'ignores the order of the keys and the type of the entry' {
        $reordered = @{ url = $package.url; id = $package.id; repo = $package.repo }
        Get-PackageEntryHash $reordered | Should -Be (Get-PackageEntryHash $package)
    }

    It 'changes with every added key' {
        $changed = $package | Select-Object *, @{ Name = 'allowStructuralRewrite'; Expression = { $true } }
        Get-PackageEntryHash $changed | Should -Not -Be (Get-PackageEntryHash $package)
    }
}

Describe 'Package holds' {
    BeforeEach {
        $statePath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $hold = @{ StatePath = $statePath; PackageIdentifier = 'Vendor.App'; EntryHash = Get-PackageEntryHash $package; Reason = 'QuestionsRequired' }
    }

    It 'applies to the same version and entry' {
        Set-PackageStateHold @hold -Version '2.0' -Detail 'ARCH_CONFLICT'
        $active = Get-PackageStateHold -StatePath $statePath -Package $package -Version '2.0'
        $active['reason'] | Should -Be 'QuestionsRequired'
        $active['detail'] | Should -Be 'ARCH_CONFLICT'
    }

    It 'ends with a new version' {
        Set-PackageStateHold @hold -Version '2.0'
        Get-PackageStateHold -StatePath $statePath -Package $package -Version '2.1' | Should -BeNullOrEmpty
    }

    It 'ends when the package list entry changes' {
        Set-PackageStateHold @hold -Version '2.0'
        $changed = $package | Select-Object *, @{ Name = 'overridePack'; Expression = { 'overrides/app.yaml' } }
        Get-PackageStateHold -StatePath $statePath -Package $changed -Version '2.0' | Should -BeNullOrEmpty
    }

    It 'ends after seven days' {
        Set-PackageStateHold @hold -Version '2.0' -HeldAt ([datetime]::UtcNow.AddDays(-6.9))
        Get-PackageStateHold -StatePath $statePath -Package $package -Version '2.0' | Should -Not -BeNullOrEmpty
        Set-PackageStateHold @hold -Version '2.0' -HeldAt ([datetime]::UtcNow.AddDays(-7.1))
        Get-PackageStateHold -StatePath $statePath -Package $package -Version '2.0' | Should -BeNullOrEmpty
    }

    It 'keeps the other parts of the state' {
        Set-PackageStateOpenPr -StatePath $statePath -PackageIdentifier 'Vendor.App' -Version '1.9'
        Set-PackageStateHold @hold -Version '2.0'
        (Get-PackageState -StatePath $statePath -PackageIdentifier 'Vendor.App')['openPr']['version'] | Should -Be '1.9'
    }
}

Describe 'Select-GitHubPackagesNeedingUpdate with holds' {
    BeforeAll {
        # One new version, one repository without a release, one tagPattern without a match.
        $packages = @(
            $package
            [PSCustomObject]@{ id = 'Vendor.Empty'; repo = 'vendor/empty'; url = 'https://example.com/{VERSION}.exe' }
            [PSCustomObject]@{ id = 'Vendor.Tool.41'; repo = 'vendor/tool'; url = 'https://example.com/{VERSION}.exe'; tagPattern = '^v41\.' }
        )
        $invoker = {
            param([string] $Query)
            if ($Query -match 'u0: repository') {
                return @{ data = @{ u0 = @{ releases = @{ nodes = @(@{ tagName = $newestToolTag; isDraft = $false; isPrerelease = $false; publishedAt = '2026-12-01T00:00:00Z' }) } } } }
            }
            if ($Query -match 'winget-pkgs') {
                $published = @{ entries = @(@{ name = '1.0'; type = 'tree' }) }
                return @{ data = @{ repository = @{ p0 = $published; p1 = $published } } }
            }
            @{ data = @{ r0 = @{ latestRelease = @{ tagName = 'v2.0' } }; r1 = @{ latestRelease = $null } } }
        }

        function Select-TestPackage {
            Select-GitHubPackagesNeedingUpdate -Packages $packages -StatePath $statePath -GraphQlInvoker $invoker -OpenPrTester {
                $script:prSearches++
                $false
            }
        }
    }

    BeforeEach {
        $statePath = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $newestToolTag = 'v42.0'
        $script:prSearches = 0
    }

    It 'reports the pending version of every included package' {
        $result = Select-TestPackage
        $result.Include.Package.id | Should -Be @('Vendor.Empty', 'Vendor.Tool.41', 'Vendor.App')
        $result.Include.Version | Should -Be @('', '', '2.0')
        $result.Include.Reason | Should -Be @('NoReleaseFound', 'NoReleaseFound', 'NewVersion')
    }

    It 'skips held packages without searching for pull requests' {
        foreach ($item in $packages) {
            $version = if ($item.id -eq 'Vendor.App') { '2.0' } else { '' }
            Set-PackageStateHold -StatePath $statePath -PackageIdentifier $item.id -Version $version -EntryHash (Get-PackageEntryHash $item) -Reason 'Test'
        }
        $result = Select-TestPackage
        $result.Include | Should -BeNullOrEmpty
        $result.Skipped.Reason | Should -Be @('Held', 'Held', 'Held')
        $result.Skipped.HoldReason | Should -Be @('Test', 'Test', 'Test')
        $script:prSearches | Should -Be 0
    }

    It 'runs a package again as soon as it has a matching release' {
        Set-PackageStateHold -StatePath $statePath -PackageIdentifier 'Vendor.Tool.41' -Version '' -EntryHash (Get-PackageEntryHash $packages[2]) -Reason 'NoReleaseFound'
        $newestToolTag = 'v41.9'
        (Select-TestPackage).Include | Where-Object { $_.Package.id -eq 'Vendor.Tool.41' } | ForEach-Object Version | Should -Be '41.9'
    }
}

Describe 'Get-GenerationHold' {
    BeforeAll {
        $selected = '[{"id":"Vendor.App","precheck":{"version":"2.0","entryHash":"abc"}},{"id":"Vendor.Script"}]' | ConvertFrom-Json
        function New-Outcome([string] $Id, [string] $Reason) {
            [PSCustomObject]@{ package = $Id; reason = $Reason; version = '2.0.0'; code = 'X'; error = 'Why' }
        }
    }

    It 'holds <_> with the version that the update check saw' -ForEach @(
        'QuestionsRequired', 'BlockedByUpstreamVerdict', 'BlockedByUpstreamValidation', 'NoReleaseFound', 'PRExists', 'VersionExists'
    ) {
        $hold = Get-GenerationHold -Outcomes @(New-Outcome 'Vendor.App' $_) -Selected $selected
        $hold.Version | Should -Be '2.0'
        $hold.EntryHash | Should -Be 'abc'
        $hold.Reason | Should -Be $_
        $hold.Detail | Should -Be 'Why'
    }

    It 'does not hold <_>' -ForEach @('Failed', 'ReleaseTooFresh', 'HeldForWaivedValidation', 'PackageMissing') {
        Get-GenerationHold -Outcomes @(New-Outcome 'Vendor.App' $_) -Selected $selected | Should -BeNullOrEmpty
    }

    It 'does not hold a package whose pending version is unknown' {
        Get-GenerationHold -Outcomes @(New-Outcome 'Vendor.Script' 'VersionExists') -Selected $selected | Should -BeNullOrEmpty
    }
}

Describe 'Save-GenerationHold.ps1' {
    It 'saves the holds of a run on the state branch' {
        $remote = Join-Path $TestDrive 'remote.git'
        $work = New-Item -ItemType Directory (Join-Path $TestDrive 'work')
        git init --quiet --bare --initial-branch=state $remote
        git clone --quiet $remote "$work/.state" 2>&1 | Out-Null
        git -C "$work/.state" checkout --quiet -B state
        git -C "$work/.state" -c user.name=Test -c user.email=test@example.invalid commit --quiet --allow-empty -m Seed
        git -C "$work/.state" push --quiet origin state 2>&1 | Out-Null
        New-Item -ItemType Directory "$work/outcomes" | Out-Null
        '{"package":"Vendor.App","reason":"PRExists","version":null,"code":null,"error":null}' | Set-Content "$work/outcomes/outcome.json"

        $env:SELECTED = '[{"id":"Vendor.App","precheck":{"version":"2.0","entryHash":"abc"}}]'
        Push-Location $work
        try { & (Join-Path $repositoryRoot 'scripts/pipeline/Save-GenerationHold.ps1') }
        finally {
            Pop-Location
            $env:SELECTED = $null
        }

        $saved = git --git-dir $remote show state:packages/Vendor.App.json | ConvertFrom-Json
        $saved.hold.reason | Should -Be 'PRExists'
        $saved.hold.version | Should -Be '2.0'
    }
}
