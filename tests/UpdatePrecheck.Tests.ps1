$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

$repositoryRoot = Split-Path -Parent $PSScriptRoot
Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force

InModuleScope WingetMaintainerModule {
    Describe 'Update precheck steps' {
        BeforeAll {
            function New-TestPackage {
                param([string] $Id = 'Test.App', [hashtable] $Fields = @{})
                return @{ id = $Id; repo = 'test/app'; url = 'https://e.invalid/{VERSION}.exe' } + $Fields
            }
        }

        Context 'Get-PrecheckRoute' {
            It '<Name>' -ForEach @(
                @{ Name = 'looks up the latest tag by default'; Fields = @{}; Route = 'LatestTag'; Reason = $null }
                @{ Name = 'accepts an explicit Tag source'; Fields = @{ versionSource = 'Tag' }; Route = 'LatestTag'; Reason = $null }
                @{ Name = 'reads release metadata for a tag pattern'; Fields = @{ tagPattern = '^v' }; Route = 'ReleaseMetadata'; Reason = $null }
                @{ Name = 'reads release metadata for a release name'; Fields = @{ versionSource = 'ReleaseName' }; Route = 'ReleaseMetadata'; Reason = $null }
                @{ Name = 'includes an unknown version source'; Fields = @{ versionSource = 'ARP' }; Route = 'Include'; Reason = 'UnpredictableVersionSource' }
                @{ Name = 'includes a package with an override pack'; Fields = @{ overridePack = 'pack.json' }; Route = 'Include'; Reason = 'UnpredictableVersionSource' }
                @{ Name = 'includes a prerelease package'; Fields = @{ 'pre-release' = $true }; Route = 'Include'; Reason = 'PrereleaseChannel' }
            ) {
                $decision = Get-PrecheckRoute -Package (New-TestPackage -Fields $Fields) -ConfigHealthBlocks @{} -ChannelCooldownBlocks @{} -KnownVersions @{}

                $decision.Route | Should -Be $Route
                if ($Reason) { $decision.Entry.Reason | Should -Be $Reason }
            }

            It 'includes a list entry with the repository <Repo> as <Reason>' -ForEach @(
                @{ Repo = ''; Reason = 'IncompleteConfiguration' }
                @{ Repo = 'https://github.com/test/app'; Reason = 'InvalidRepoFormat' }
            ) {
                $decision = Get-PrecheckRoute -Package @{ id = 'Test.App'; repo = $Repo; url = '' } -ConfigHealthBlocks @{} -ChannelCooldownBlocks @{} -KnownVersions @{}

                $decision.Route | Should -Be 'Include'
                $decision.Entry.Reason | Should -Be $Reason
            }

            It 'skips blocked packages, Config Health first' {
                $health = @{ 'Test.App' = @{ status = 'AssetMissing'; detail = 'gone'; checkedAt = 'today' } }
                $cooldown = @{ 'Test.App' = @{ lastUpdated = 'today'; lastVersion = '1.0'; ageDays = 1; lastState = 'FAILED'; cooldownDays = 3 } }

                $blocked = Get-PrecheckRoute -Package (New-TestPackage) -ConfigHealthBlocks $health -ChannelCooldownBlocks $cooldown -KnownVersions @{}
                $blocked.Route | Should -Be 'Skipped'
                $blocked.Entry.Reason | Should -Be 'ConfigHealthBlocked'
                $blocked.Entry.HealthStatus | Should -Be 'AssetMissing'

                $throttled = Get-PrecheckRoute -Package (New-TestPackage) -ConfigHealthBlocks @{} -ChannelCooldownBlocks $cooldown -KnownVersions @{}
                $throttled.Entry.Reason | Should -Be 'ChannelCooldown'
                $throttled.Entry.Detail | Should -BeLike 'last validation run 1 day(s) ago (1.0 FAILED)*wait 3 day(s)*'
            }

            It 'takes a known version without a lookup' {
                $known = @{ 'Test.App' = '2.0'; 'Test.None' = '' }

                $found = Get-PrecheckRoute -Package @{ id = 'Test.App' } -ConfigHealthBlocks @{} -ChannelCooldownBlocks @{} -KnownVersions $known
                $found.Route | Should -Be 'Candidate'
                $found.Entry.Version | Should -Be '2.0'

                $none = Get-PrecheckRoute -Package @{ id = 'Test.None' } -ConfigHealthBlocks @{} -ChannelCooldownBlocks @{} -KnownVersions $known
                $none.Entry.Reason | Should -Be 'NoUsableRelease'
            }
        }

        Context 'Invoke-PrecheckBatchQuery' {
            BeforeAll {
                $common = @{ AliasPrefix = 'x'; Description = 'test'; FieldBuilder = { param($Item) "field$Item" }; WarningAction = 'SilentlyContinue' }
            }

            It 'splits items into batches and returns their values' {
                $queries = [System.Collections.Generic.List[string]]::new()

                $results = Invoke-PrecheckBatchQuery @common -Items 'A', 'B', 'C' -BatchSize 2 -GraphQlInvoker {
                    param($Query)
                    $queries.Add($Query)
                    @{ data = @{ x0 = "first of $($queries.Count)"; x1 = 'second' } }
                }

                $queries | Should -Be @("query {`n  x0: fieldA`n  x1: fieldB`n}", "query {`n  x0: fieldC`n}")
                $results | ForEach-Object Item | Should -Be @('A', 'B', 'C')
                $results.Value | Should -Be @('first of 1', 'second', 'first of 2')
                $results.Failed | Should -Be @($false, $false, $false)
            }

            It 'fails only the items of a failed batch' {
                $results = Invoke-PrecheckBatchQuery @common -Items 'A', 'B' -BatchSize 1 -GraphQlInvoker {
                    param($Query)
                    if ($Query -match 'fieldA') { throw 'offline' }
                    @{ data = @{ x0 = 'ok' } }
                }

                $results.Failed | Should -Be @($true, $false)
            }

            It 'fails only the item whose alias has an error' {
                $results = Invoke-PrecheckBatchQuery @common -Items 'A', 'B', 'C' -BatchSize 10 -GraphQlInvoker {
                    @{ data = @{ x0 = $null; x1 = $null; x2 = 'ok' }; errors = @(@{ path = @('x0'); message = 'timeout' }) }
                }

                $results.Failed | Should -Be @($true, $false, $false)
                $results[1].Value | Should -BeNullOrEmpty
            }

            It 'names the items that have an error in the warning' -ForEach @(
                @{ Items = @('owner/a', 'owner/b') }
                @{ Items = @(@{ id = 'owner/a' }, @{ id = 'owner/b' }) }
            ) {
                Invoke-PrecheckBatchQuery -Items $Items -AliasPrefix 'x' -Description 'test' -FieldBuilder { 'field' } -BatchSize 10 -WarningVariable warnings -WarningAction SilentlyContinue -GraphQlInvoker {
                    @{ data = @{ x0 = 'ok'; x1 = $null }; errors = @(@{ path = @('x1'); message = 'denied' }) }
                } | Out-Null

                "$warnings" | Should -Be 'Update precheck test query returned errors for: owner/b.'
            }

            It 'fails the batch when winget-pkgs itself cannot be read' {
                $results = Invoke-PrecheckBatchQuery @common -Items @('A') -BatchSize 10 -InWingetPkgs -GraphQlInvoker { @{ data = @{ repository = $null } } }

                $results.Failed | Should -BeTrue
            }

            It 'sends nothing without items' {
                Invoke-PrecheckBatchQuery @common -Items @() -BatchSize 10 -GraphQlInvoker { throw 'called' } | Should -BeNullOrEmpty
            }
        }

        Context 'Resolve-PrecheckLatestTag' {
            It 'asks once per repository and returns a candidate per package' {
                Mock Invoke-PrecheckBatchQuery { foreach ($item in $Items) { [PSCustomObject]@{ Item = $item; Failed = $false; Value = @{ latestRelease = @{ tagName = 'v1.2' } } } } }

                $decisions = @(Resolve-PrecheckLatestTag -Packages (New-TestPackage 'Test.A'), (New-TestPackage 'Test.B') -GraphQlInvoker { } -BatchSize 10)

                $decisions.Route | Should -Be @('Candidate', 'Candidate')
                $decisions.Entry.Version | Should -Be @('1.2', '1.2')
                Should -Invoke Invoke-PrecheckBatchQuery -Times 1 -Exactly -ParameterFilter { $Items.Count -eq 1 -and $Items[0] -eq 'test/app' }
            }

            It 'includes a package with <Name>' -ForEach @(
                @{ Name = 'a failed lookup'; Failed = $true; Value = $null; Reason = 'PrecheckBatchFailed' }
                @{ Name = 'no release'; Failed = $false; Value = @{ latestRelease = $null }; Reason = 'NoReleaseFound' }
            ) {
                Mock Invoke-PrecheckBatchQuery { [PSCustomObject]@{ Item = 'test/app'; Failed = $Failed; Value = $Value } }

                $decision = Resolve-PrecheckLatestTag -Packages @(New-TestPackage) -GraphQlInvoker { } -BatchSize 10

                $decision.Route | Should -Be 'Include'
                $decision.Entry.Reason | Should -Be $Reason
            }
        }

        Context 'Get-PrecheckReleaseSelection' {
            It 'asks only for the fields that the package needs' {
                Get-PrecheckReleaseSelection -Package (New-TestPackage -Fields @{ versionSource = 'ReleaseName' }) | Should -Be 'latestRelease { tagName name }'
                Get-PrecheckReleaseSelection -Package @{ url = 'https://e.invalid/{ARPVERSION}.exe' } | Should -Be 'latestRelease { tagName releaseAssets(first: 100) { nodes { downloadUrl } } }'
                Get-PrecheckReleaseSelection -Package (New-TestPackage -Fields @{ tagPattern = '^v' }) | Should -BeLike 'releases(first: *publishedAt*'
            }
        }

        Context 'Resolve-PrecheckReleaseMetadata' {
            It 'turns <Name> into <Expected>' -ForEach @(
                @{ Name = 'a release name'; Failed = $false; Value = @{ latestRelease = @{ tagName = 'x'; name = '3.0' } }; Expected = 'Candidate 3.0' }
                @{ Name = 'a blank release name'; Failed = $false; Value = @{ latestRelease = @{ tagName = 'x'; name = ' ' } }; Expected = 'Include UnpredictableVersionSource' }
                @{ Name = 'a missing release'; Failed = $false; Value = @{ latestRelease = $null }; Expected = 'Include NoReleaseFound' }
                @{ Name = 'a missing repository'; Failed = $false; Value = $null; Expected = 'Include UnpredictableVersionSource' }
                @{ Name = 'a failed lookup'; Failed = $true; Value = $null; Expected = 'Include PrecheckBatchFailed' }
            ) {
                Mock Invoke-PrecheckBatchQuery { [PSCustomObject]@{ Item = $Items[0]; Failed = $Failed; Value = $Value } }

                $decision = Resolve-PrecheckReleaseMetadata -Packages @(New-TestPackage -Fields @{ versionSource = 'ReleaseName' }) -GraphQlInvoker { } -BatchSize 10

                $detail = if ($decision.Route -eq 'Candidate') { $decision.Entry.Version } else { $decision.Entry.Reason }
                "$($decision.Route) $detail" | Should -Be $Expected
            }
        }

        Context 'Get-PrecheckPublishedVersions' {
            BeforeAll {
                $candidates = 'Test.Read', 'Test.Absent', 'Test.Indexed', 'Test.Unknown' |
                    ForEach-Object { [PSCustomObject]@{ Package = @{ id = $_ }; Version = '1.0' } }
                Mock Invoke-PrecheckBatchQuery {
                    [PSCustomObject]@{ Item = 'Test.Read'; Failed = $false; Value = @{ entries = @(@{ name = '1.0'; type = 'tree' }, @{ name = '.validation'; type = 'blob' }) } }
                    [PSCustomObject]@{ Item = 'Test.Absent'; Failed = $false; Value = $null }
                    [PSCustomObject]@{ Item = 'Test.Indexed'; Failed = $true; Value = $null }
                    [PSCustomObject]@{ Item = 'Test.Unknown'; Failed = $true; Value = $null }
                }
            }

            It 'reads version folders and uses the index for failed lookups' {
                $published = Get-PrecheckPublishedVersions -Candidates $candidates -GraphQlInvoker { } -BatchSize 10 -WarningAction SilentlyContinue `
                    -SourceIndexProvider { [PSCustomObject]@{ PackageIdentifier = 'test.indexed'; WingetVersion = '0.9' } }

                $published['Test.Read'].Versions | Should -Be @('1.0')
                $published['Test.Absent'].Status | Should -Be 'Missing'
                $published['Test.Indexed'].Status | Should -Be 'Resolved'
                $published['Test.Indexed'].Versions | Should -Be @('0.9')
                $published['Test.Unknown'].Status | Should -Be 'Failed'
            }

            It 'marks failed lookups as failed without an index' {
                $published = Get-PrecheckPublishedVersions -Candidates $candidates -GraphQlInvoker { } -BatchSize 10 -WarningAction SilentlyContinue `
                    -SourceIndexProvider { throw 'offline' }

                $published['Test.Indexed'].Status | Should -Be 'Failed'
                $published['Test.Read'].Status | Should -Be 'Resolved'
            }
        }

        Context 'Get-PrecheckPublishedDecision' {
            It '<Version> against <Status> <Versions> is <Expected>' -ForEach @(
                @{ Version = '1.0'; Status = 'Failed'; Versions = @(); SkipOlder = $false; Expected = 'Include PrecheckBatchFailed' }
                @{ Version = '1.0'; Status = 'Missing'; Versions = @(); SkipOlder = $false; Expected = 'Skipped PackageMissing' }
                @{ Version = '1.0'; Status = 'Resolved'; Versions = @('1.0.0'); SkipOlder = $false; Expected = 'Skipped AlreadyPublished' }
                @{ Version = '1.0'; Status = 'Resolved'; Versions = @('2.0'); SkipOlder = $true; Expected = 'Skipped OlderThanPublished' }
                @{ Version = '1.0'; Status = 'Resolved'; Versions = @('2.0'); SkipOlder = $false; Expected = 'new' }
                @{ Version = '3.0'; Status = 'Resolved'; Versions = @('2.0'); SkipOlder = $true; Expected = 'new' }
            ) {
                $decision = Get-PrecheckPublishedDecision -Candidate ([PSCustomObject]@{ Package = @{ id = 'Test.App' }; Version = $Version }) `
                    -Published ([PSCustomObject]@{ Status = $Status; Versions = $Versions }) -SkipOlder $SkipOlder -WarningAction SilentlyContinue

                $(if ($decision) { "$($decision.Route) $($decision.Entry.Reason)" } else { 'new' }) | Should -Be $Expected
            }
        }

        Context 'Get-PrecheckHeldDecision' {
            It 'reports the stored hold' {
                Mock Get-PackageStateHold { @{ reason = 'QuestionsRequired'; detail = 'which one'; heldAt = 'today' } }

                $decision = Get-PrecheckHeldDecision -Package (New-TestPackage) -Version '1.0' -StatePath 'state'

                $decision.Route | Should -Be 'Skipped'
                $decision.Entry.Reason | Should -Be 'Held'
                $decision.Entry.HoldReason | Should -Be 'QuestionsRequired'
            }

            It 'returns nothing without a hold or without state' {
                Mock Get-PackageStateHold { }

                Get-PrecheckHeldDecision -Package (New-TestPackage) -Version '1.0' -StatePath 'state' | Should -BeNullOrEmpty
                Get-PrecheckHeldDecision -Package (New-TestPackage) -Version '1.0' | Should -BeNullOrEmpty
                Should -Invoke Get-PackageStateHold -Times 1 -Exactly
            }
        }

        Context 'Get-PrecheckOpenPrDecision' {
            BeforeEach {
                Mock Set-PackageStateOpenPr { }
                Mock Test-PackageStateOpenPrFresh { $false }
                $searches = [PSCustomObject]@{ Remaining = 1 }
                $common = @{ Candidate = [PSCustomObject]@{ Package = New-TestPackage; Version = '1.0' }; StatePath = 'state'; TtlHours = 24; Searches = $searches; WarningAction = 'SilentlyContinue' }
            }

            It 'skips and remembers an open pull request' {
                $decision = Get-PrecheckOpenPrDecision @common -OpenPrTester { param($Id, $Version) "$Id $Version" -eq 'Test.App 1.0' }

                $decision.Entry.Reason | Should -Be 'OpenPrExists'
                $searches.Remaining | Should -Be 0
                Should -Invoke Set-PackageStateOpenPr -Times 1 -Exactly -ParameterFilter { $Version -eq '1.0' }
            }

            It 'includes a new version and clears the old marker' {
                (Get-PrecheckOpenPrDecision @common -OpenPrTester { $false }).Entry.Reason | Should -Be 'NewVersion'
                Should -Invoke Set-PackageStateOpenPr -Times 1 -Exactly -ParameterFilter { $Clear }
            }

            It 'includes the package when the search fails' {
                (Get-PrecheckOpenPrDecision @common -OpenPrTester { throw 'offline' }).Entry.Reason | Should -Be 'NewVersion'
                Should -Invoke Set-PackageStateOpenPr -Times 0
            }

            It 'does not search with a fresh marker or without searches left' {
                $searches.Remaining = 0
                (Get-PrecheckOpenPrDecision @common -OpenPrTester { throw 'searched' } -WarningVariable warnings).Entry.Reason | Should -Be 'NewVersion'

                Mock Test-PackageStateOpenPrFresh { $true }
                $searches.Remaining = 1
                (Get-PrecheckOpenPrDecision @common -OpenPrTester { throw 'searched' } -WarningVariable +warnings).Entry.Reason | Should -Be 'OpenPrExists'
                $searches.Remaining | Should -Be 1
            }
        }
    }
}
