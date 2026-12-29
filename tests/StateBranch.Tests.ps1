$ErrorActionPreference = 'Stop'

BeforeAll {
    $repositoryRoot = Split-Path -Parent $PSScriptRoot
    Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force -WarningAction SilentlyContinue

    function Invoke-TestGit {
        $output = & git @args 2>&1
        if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' ') failed: $output" }
        $output
    }

    function New-Checkout {
        param([string] $Name, [string] $Branch = 'state')
        $path = Join-Path $root $Name
        Invoke-TestGit clone --quiet --branch $Branch $remote $path | Out-Null
        $path
    }

    function Get-Remote {
        # The state as the next run would check it out.
        New-Checkout "verify-$([guid]::NewGuid().ToString('N'))"
    }

    $script:validation = @{ Version = '1.0.0'; ManifestHash = 'hash'; InstallerHashes = @('abc') }
}

Describe 'State branch' {
    BeforeEach {
        $root = Join-Path $TestDrive ([guid]::NewGuid().ToString('N'))
        $remote = Join-Path $root 'remote.git'
        $seed = Join-Path $root 'seed'
        New-Item -ItemType Directory -Path $root | Out-Null
        Invoke-TestGit init --quiet --bare --initial-branch=main $remote | Out-Null
        Invoke-TestGit init --quiet --initial-branch=state $seed | Out-Null
        Set-PackageState @validation -StatePath $seed -PackageIdentifier 'Vendor.App' -State VALIDATION_FAILED
        New-Item -ItemType Directory -Path "$seed/winmatsch-feedback" | Out-Null
        Set-Content "$seed/winmatsch-feedback/old.json" '{}'
        Set-Content "$seed/winmatsch-feedback/README.md" 'Keep me'
        Invoke-TestGit -C $seed add --all
        Invoke-TestGit -C $seed -c user.name=Test -c user.email=test@example.invalid commit --quiet -m Seed
        Invoke-TestGit -C $seed push --quiet $remote state state:main
    }

    It 'saves changed, new and removed packages in one commit' {
        $writer = New-Checkout 'writer'
        Set-PackageState @validation -StatePath $writer -PackageIdentifier 'Vendor.App' -State VALIDATION_FAILED
        Set-PackageStateOpenPr -StatePath $writer -PackageIdentifier 'Vendor.New' -Version '2.0'
        Save-PackageState -StatePath $writer
        (Get-PackageState -StatePath (Get-Remote) -PackageIdentifier 'Vendor.App').validationCount | Should -Be 2

        Set-PackageStateOpenPr -StatePath $writer -PackageIdentifier 'Vendor.New' -Clear
        Save-PackageState -StatePath $writer
        $result = Get-Remote
        (Get-PackageState -StatePath $result).Keys | Should -Be 'Vendor.App'
        Invoke-TestGit -C $result rev-list --count HEAD | Should -Be 3
    }

    It 'does not commit when nothing changed' {
        Save-PackageState -StatePath (New-Checkout 'writer')
        Invoke-TestGit -C (Get-Remote) rev-list --count HEAD | Should -Be 1
    }

    It 'keeps what another run saved in the meantime, also for the same package' {
        $first = New-Checkout 'first'
        $second = New-Checkout 'second'
        Set-PackageStateOpenPr -StatePath $first -PackageIdentifier 'Vendor.App' -Version '2.0'
        Set-PackageStateOpenPr -StatePath $first -PackageIdentifier 'Vendor.Other' -Version '2.0'
        Save-PackageState -StatePath $first

        Update-PackageStateConfigHealth -StatePath $second -Results @([PSCustomObject]@{ PackageId = 'Vendor.App'; Status = 'AssetMissing'; Detail = 'Gone'; Tag = 'v2' })
        Save-PackageState -StatePath $second

        $state = Get-PackageState -StatePath (Get-Remote)
        $state['Vendor.App'].openPr.version | Should -Be '2.0'
        $state['Vendor.App'].configHealth.status | Should -Be 'AssetMissing'
        $state['Vendor.App'].validationCount | Should -Be 1
        $state['Vendor.Other'].openPr.version | Should -Be '2.0'
    }

    It 'retries when another run pushes between fetch and push' {
        $writer = New-Checkout 'writer'
        $rival = New-Checkout 'rival'
        Set-PackageStateOpenPr -StatePath $rival -PackageIdentifier 'Vendor.Rival' -Version '1.0'
        InModuleScope WingetMaintainerModule -Parameters @{ Writer = $writer; Rival = $rival } {
            Mock Start-Sleep {}
            $script:attempts = 0
            Push-StateBranch -StatePath $Writer -Message 'Test' -WarningAction SilentlyContinue -Change {
                if (++$script:attempts -eq 1) { Save-PackageState -StatePath $Rival }
                Set-Content (Join-Path $Writer 'packages/Vendor.Late.json') '{"version":"1"}'
            }
            $script:attempts | Should -Be 2
        }
        $state = Get-PackageState -StatePath (Get-Remote)
        $state.Keys | Sort-Object | Should -Be @('Vendor.App', 'Vendor.Late', 'Vendor.Rival')
    }

    It 'fails when the push is refused for another reason' {
        $writer = New-Checkout 'writer'
        Set-PackageStateOpenPr -StatePath $writer -PackageIdentifier 'Vendor.New' -Version '2.0'
        Invoke-TestGit -C $writer remote set-url --push origin (Join-Path $root 'missing.git')
        { Save-PackageState -StatePath $writer } | Should -Throw '*Could not push*'
    }

    It 'refuses to touch a checkout of the code' {
        $code = New-Checkout 'code' -Branch main
        Set-Content "$code/work.json" '{"precious":true}'
        { Save-PackageState -StatePath $code } | Should -Throw '*must be a checkout of the state branch*'
        "$code/work.json" | Should -Exist
    }

    It 'rejects package identifiers that leave the packages folder' {
        { Set-PackageStateOpenPr -StatePath $root -PackageIdentifier '../evil' -Version '1' } | Should -Throw '*Invalid package identifier*'
    }

    It 'replaces the WinMatsch feedback but keeps other files' {
        $artifact = New-Item -ItemType Directory -Path "$root/artifact"
        Set-Content "$artifact/new.json" '{}'
        Set-Content "$artifact/new.json.lock" ''
        $writer = New-Checkout 'writer'

        Save-WinMatschFeedbackState -FeedbackSourcePath $artifact -StatePath $writer -WarningAction SilentlyContinue
        Invoke-TestGit -C (Get-Remote) rev-list --count HEAD | Should -Be 1 -Because 'the artifact has no ready marker'

        Set-Content "$artifact/artifact-ready.txt" 'true'
        Save-WinMatschFeedbackState -FeedbackSourcePath $artifact -StatePath $writer
        (Get-ChildItem "$(Get-Remote)/winmatsch-feedback").Name | Sort-Object | Should -Be @('new.json', 'README.md')
    }
}
