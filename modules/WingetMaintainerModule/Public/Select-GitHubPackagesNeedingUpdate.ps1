function Select-GitHubPackagesNeedingUpdate {
    <#
    .SYNOPSIS
        Determines which monitored GitHub packages actually need a manifest update.

    .DESCRIPTION
        Uses batched GraphQL queries (instead of one REST round-trip per package)
        to read every repository's latest release tag and every package's published
        winget-pkgs versions, then compares them. Packages whose version needs
        more than the latest tag (tagPattern, versionSource=ReleaseName,
        {ARPVERSION} URLs) are resolved from release metadata in an extra
        batched query. Packages whose latest release is
        already published are skipped; every ambiguous case is included so a
        precheck miss can never suppress a real update (fail-open).

        GraphQL failures are contained per batch: packages in a failed batch are
        included (Reason 'PrecheckBatchFailed') while other batches still produce
        normal skip decisions. Partial GraphQL errors (HTTP 200 with an errors
        array) are attributed per aliased field: an errored alias is a failed
        lookup — never evidence of a missing release or manifest folder — and
        unattributable errors or null data fail the whole batch. When the
        winget-pkgs published-versions query
        fails, the winget source index (a CDN copy of the catalog) supplies the
        published versions instead, so a transient GitHub error no longer forces
        the whole run open.

    .OUTPUTS
        PSCustomObject with Include and Skipped lists. Each entry carries the
        original Package object plus a Reason string. Version is the pending
        version, '' when there is no matching release, and missing when the
        precheck cannot tell.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]] $Packages,

        # Versions of packages that do not come from a GitHub release, by package
        # identifier (see Get-ScriptPackageVersion). An empty version means that
        # there is no usable release.
        [Parameter()]
        [System.Collections.IDictionary] $KnownVersions = @{},

        # Injectable for tests: receives the GraphQL query string, returns the parsed response.
        [Parameter()]
        [scriptblock] $GraphQlInvoker,

        [Parameter()]
        [ValidateRange(1, 200)]
        [int] $BatchSize = 100,

        # Optional path to the state checkout. When provided, packages whose new
        # version already has an open upstream PR are skipped, using a cached
        # marker in the state file (TTL-bound) to avoid repeated live searches.
        [Parameter()]
        [string] $StatePath,

        # Optional preloaded Config Health blocks. Supplying this lets callers
        # retain definitive URL blocks even when the GraphQL precheck fails open.
        [Parameter()]
        [System.Collections.IDictionary] $ConfigHealthBlocks,

        # Optional preloaded channel cooldown blocks (see
        # Get-PackageStateChannelCooldownBlocks). Computed from the state file
        # when omitted; an empty dictionary disables the throttle.
        [Parameter()]
        [System.Collections.IDictionary] $ChannelCooldownBlocks,

        # Minimum days between validation runs of a Nightly/Beta/Canary package.
        [Parameter()]
        [ValidateRange(0, 365)]
        [double] $ChannelCooldownDays = 3,

        [Parameter()]
        [ValidateRange(1, 8760)]
        [int] $OpenPrTtlHours = 24,

        # Injectable for tests: receives (PackageIdentifier, Version), returns
        # $true when an open upstream PR for that version exists.
        [Parameter()]
        [scriptblock] $OpenPrTester,

        # Cap on live PR searches per invocation; candidates beyond the cap are
        # included without a check (fail-open).
        [Parameter()]
        [ValidateRange(0, 1000)]
        [int] $MaxOpenPrChecks = 30,

        # Injectable for tests: returns winget source-index rows (objects with
        # PackageIdentifier and WingetVersion properties) used as the
        # published-versions fallback when a winget-pkgs batch query fails.
        # Defaults to Get-WingetSourceIndexPackage.
        [Parameter()]
        [scriptblock] $SourceIndexProvider
    )

    if ($null -eq $GraphQlInvoker) {
        $GraphQlInvoker = { param([string] $Query) Invoke-WingetPrecheckGraphQlRequest -Query $Query }
    }
    if ($null -eq $SourceIndexProvider) {
        $SourceIndexProvider = { Get-WingetSourceIndexPackage }
    }

    $hasState = -not [string]::IsNullOrWhiteSpace($StatePath)
    if ($null -eq $OpenPrTester) {
        $OpenPrTester = { param([string] $PackageIdentifier, [string] $Version) Test-ExistingPRs -Version $Version -PackageIdentifier $PackageIdentifier -OnlyOpen }
    }
    if ($null -eq $ConfigHealthBlocks) {
        $ConfigHealthBlocks = if ($hasState) { Get-PackageStateConfigHealthBlocks -StatePath $StatePath } else { @{} }
    }
    if ($null -eq $ChannelCooldownBlocks) {
        $ChannelCooldownBlocks = if ($hasState) { Get-PackageStateChannelCooldownBlocks -StatePath $StatePath -CooldownDays $ChannelCooldownDays } else { @{} }
    }

    $entries = @{}
    foreach ($route in 'Include', 'Skipped', 'LatestTag', 'ReleaseMetadata', 'Candidate') {
        $entries[$route] = [System.Collections.Generic.List[object]]::new()
    }

    foreach ($package in $Packages) {
        $decision = Get-PrecheckRoute -Package $package -ConfigHealthBlocks $ConfigHealthBlocks -ChannelCooldownBlocks $ChannelCooldownBlocks -KnownVersions $KnownVersions
        $entries[$decision.Route].Add($decision.Entry)
    }

    $lookup = @{ GraphQlInvoker = $GraphQlInvoker; BatchSize = $BatchSize }
    Resolve-PrecheckLatestTag -Packages @($entries.LatestTag | ForEach-Object Package) -StatePath $StatePath @lookup |
        ForEach-Object { $entries[$_.Route].Add($_.Entry) }
    Resolve-PrecheckReleaseMetadata -Packages @($entries.ReleaseMetadata | ForEach-Object Package) -StatePath $StatePath @lookup |
        ForEach-Object { $entries[$_.Route].Add($_.Entry) }

    $published = Get-PrecheckPublishedVersions -Candidates $entries.Candidate -SourceIndexProvider $SourceIndexProvider @lookup
    $searches = [PSCustomObject]@{ Remaining = $MaxOpenPrChecks }
    foreach ($candidate in $entries.Candidate) {
        $packageId = Get-WingetPrecheckPackageField -Package $candidate.Package -Name 'id'
        $decision = Get-PrecheckPublishedDecision -Candidate $candidate -Published $published[$packageId] -SkipOlder $KnownVersions.Contains($packageId) -StatePath $StatePath
        if (-not $decision) {
            $decision = if ($hasState) {
                Get-PrecheckOpenPrDecision -Candidate $candidate -StatePath $StatePath -TtlHours $OpenPrTtlHours -OpenPrTester $OpenPrTester -Searches $searches
            }
            else {
                New-PrecheckDecision -Route Include -Package $candidate.Package -Properties ([ordered]@{ Reason = 'NewVersion'; Version = [string]$candidate.Version })
            }
        }
        $entries[$decision.Route].Add($decision.Entry)
    }

    return [PSCustomObject]@{ Include = @($entries.Include); Skipped = @($entries.Skipped) }
}
