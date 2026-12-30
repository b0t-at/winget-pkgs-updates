# The steps of Select-GitHubPackagesNeedingUpdate. Each one returns decisions,
# see New-PrecheckDecision.

function Get-WingetPrecheckRelease {
    <#
    .SYNOPSIS
        Picks the release a package follows from its GraphQL response, or $null
        when the repository has no matching stable release.
    #>
    param(
        [Parameter(Mandatory = $true)] $Package,
        [Parameter()] $Repository
    )

    $tagPattern = Get-WingetPrecheckPackageField -Package $Package -Name 'tagPattern'
    if ([string]::IsNullOrWhiteSpace($tagPattern)) {
        # latestRelease already excludes drafts and prereleases, matching the
        # full job's isLatest selection.
        return Get-WingetGraphQlFieldValue -InputObject $Repository -Name 'latestRelease'
    }

    $releasesValue = Get-WingetGraphQlFieldValue -InputObject (Get-WingetGraphQlFieldValue -InputObject $Repository -Name 'releases') -Name 'nodes'
    $releaseNodes = if ($null -eq $releasesValue) { @() } else { @($releasesValue) }
    # Same selection as Get-LatestGHVersionTag: stable releases whose tag
    # matches the pattern, newest publish date first.
    return $releaseNodes |
        Where-Object {
            $null -ne $_ -and
            -not [bool](Get-WingetGraphQlFieldValue -InputObject $_ -Name 'isDraft') -and
            -not [bool](Get-WingetGraphQlFieldValue -InputObject $_ -Name 'isPrerelease') -and
            "$(Get-WingetGraphQlFieldValue -InputObject $_ -Name 'tagName')" -match $tagPattern
        } |
        Sort-Object -Property @{ Expression = { ConvertTo-WingetSortableTimestamp (Get-WingetGraphQlFieldValue -InputObject $_ -Name 'publishedAt') } } -Descending |
        Select-Object -First 1
}

function Resolve-WingetPrecheckReleaseVersion {
    <#
    .SYNOPSIS
        Resolves a package's pending version from release metadata.

    .DESCRIPTION
        Mirrors the full update job's version resolution (Get-LatestGHVersionTag
        + Get-LatestARPVersion) using a single package-scoped GraphQL response:
        tagPattern packages pick the newest stable release whose tag matches,
        versionSource=ReleaseName uses the release name, {ARPVERSION} URLs derive
        the version from asset download URLs, everything else strips known tag
        prefixes. Returns $null whenever resolution is not possible so callers
        can fail open and include the package.
    #>
    param(
        [Parameter(Mandatory = $true)] $Package,
        [Parameter()] $Repository
    )

    $url = Get-WingetPrecheckPackageField -Package $Package -Name 'url'
    $versionSource = Get-WingetPrecheckPackageField -Package $Package -Name 'versionSource'

    $release = Get-WingetPrecheckRelease -Package $Package -Repository $Repository
    if ($null -eq $release) {
        return $null
    }

    $tag = [string](Get-WingetGraphQlFieldValue -InputObject $release -Name 'tagName')
    if ([string]::IsNullOrWhiteSpace($tag)) {
        return $null
    }

    if ($versionSource -eq 'ReleaseName') {
        $releaseName = [string](Get-WingetGraphQlFieldValue -InputObject $release -Name 'name')
        if ([string]::IsNullOrWhiteSpace($releaseName)) {
            return $null
        }
        return $releaseName.Trim()
    }

    if ($url -match '\{ARPVERSION\}') {
        $assetsValue = Get-WingetGraphQlFieldValue -InputObject (Get-WingetGraphQlFieldValue -InputObject $release -Name 'releaseAssets') -Name 'nodes'
        $assetNodes = if ($null -eq $assetsValue) { @() } else { @($assetsValue) }
        # A full first page could mean truncated results; fail open then.
        if ($assetNodes.Count -eq 0 -or $assetNodes.Count -ge 100) {
            return $null
        }
        # Same URL-derived regexes as Get-LatestARPVersion.
        $assetRegexes = @($url.Split(' ') -replace '{ARPVERSION}', '(.+?)' -replace '{TAG}', [Regex]::Escape($tag))
        foreach ($assetNode in $assetNodes) {
            $downloadUrl = [string](Get-WingetGraphQlFieldValue -InputObject $assetNode -Name 'downloadUrl')
            foreach ($assetRegex in $assetRegexes) {
                if ($downloadUrl -match $assetRegex) {
                    return $matches[1]
                }
            }
        }
        return $null
    }

    return Remove-GHTagPrefixes -Tag $tag
}

function New-PrecheckDecision {
    # Route says where the entry goes next: Include and Skipped are final,
    # LatestTag and ReleaseMetadata need a lookup, and a Candidate has a version
    # that is still to be compared with winget-pkgs.
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('Include', 'Skipped', 'LatestTag', 'ReleaseMetadata', 'Candidate')]
        [string] $Route,
        [Parameter(Mandatory = $true)] $Package,
        [System.Collections.IDictionary] $Properties = @{}
    )

    $entry = [ordered]@{ Package = $Package }
    foreach ($name in $Properties.Keys) { $entry[$name] = $Properties[$name] }
    return [PSCustomObject]@{ Route = $Route; Entry = [PSCustomObject]$entry }
}

function Get-PrecheckRoute {
    # Decides from the list entry and the stored state alone, without a lookup.
    param(
        [Parameter(Mandatory = $true)] $Package,
        [Parameter(Mandatory = $true)] [System.Collections.IDictionary] $ConfigHealthBlocks,
        [Parameter(Mandatory = $true)] [System.Collections.IDictionary] $ChannelCooldownBlocks,
        [Parameter(Mandatory = $true)] [System.Collections.IDictionary] $KnownVersions
    )

    $packageId = Get-WingetPrecheckPackageField -Package $Package -Name 'id'
    $repo = Get-WingetPrecheckPackageField -Package $Package -Name 'repo'
    $url = Get-WingetPrecheckPackageField -Package $Package -Name 'url'
    $tagPattern = Get-WingetPrecheckPackageField -Package $Package -Name 'tagPattern'
    $versionSource = Get-WingetPrecheckPackageField -Package $Package -Name 'versionSource'
    $overridePack = Get-WingetPrecheckPackageField -Package $Package -Name 'overridePack'

    if ($ConfigHealthBlocks.Contains($packageId)) {
        $health = $ConfigHealthBlocks[$packageId]
        return New-PrecheckDecision -Route Skipped -Package $Package -Properties ([ordered]@{
                Reason       = 'ConfigHealthBlocked'
                HealthStatus = [string]$health['status']
                Detail       = [string]$health['detail']
                CheckedAt    = [string]$health['checkedAt']
            })
    }

    if ($ChannelCooldownBlocks.Contains($packageId)) {
        # Nightly/Beta/Canary throttle: one validation run per cooldown
        # window, independent of whether the last one passed or failed.
        $cooldown = $ChannelCooldownBlocks[$packageId]
        return New-PrecheckDecision -Route Skipped -Package $Package -Properties ([ordered]@{
                Reason      = 'ChannelCooldown'
                LastUpdated = [string]$cooldown['lastUpdated']
                LastVersion = [string]$cooldown['lastVersion']
                Detail      = "last validation run $([string]$cooldown['ageDays']) day(s) ago ($([string]$cooldown['lastVersion']) $([string]$cooldown['lastState'])); channel packages wait $([string]$cooldown['cooldownDays']) day(s) between submissions"
            })
    }

    if ($KnownVersions.Contains($packageId)) {
        if ($KnownVersions[$packageId]) {
            return New-PrecheckDecision -Route Candidate -Package $Package -Properties @{ Version = $KnownVersions[$packageId] }
        }
        return New-PrecheckDecision -Route Skipped -Package $Package -Properties @{ Reason = 'NoUsableRelease' }
    }

    if ([string]::IsNullOrWhiteSpace($packageId) -or [string]::IsNullOrWhiteSpace($repo)) {
        return New-PrecheckDecision -Route Include -Package $Package -Properties @{ Reason = 'IncompleteConfiguration' }
    }

    if (Test-WingetPreReleaseOptIn -Value (Get-WingetGraphQlFieldValue -InputObject $Package -Name 'pre-release')) {
        # Prerelease-channel packages cannot be resolved from latestRelease
        # (GraphQL latestRelease and isLatest never point at prereleases) and
        # the precheck's release matching is stable-only, so a stable-derived
        # comparison could wrongly skip them. Always run the full job (fail-open).
        return New-PrecheckDecision -Route Include -Package $Package -Properties @{ Reason = 'PrereleaseChannel' }
    }

    $hasTagPattern = -not [string]::IsNullOrWhiteSpace($tagPattern)
    $hasOverridePack = -not [string]::IsNullOrWhiteSpace($overridePack)
    $usesTag = [string]::IsNullOrWhiteSpace($versionSource) -or $versionSource -eq 'Tag'
    $needsAssetVersion = $url -match '\{ARPVERSION\}'
    $isValidRepo = $repo -match '^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$'

    if ($hasTagPattern -or $hasOverridePack -or $needsAssetVersion -or -not $usesTag) {
        # Version determination goes beyond "latest release tag". Most such
        # cases can still be resolved here from release metadata (release
        # name, asset URLs, tag pattern); the rest always run the full job.
        $isResolvable = $isValidRepo -and -not $hasOverridePack -and
            ($usesTag -or $versionSource -eq 'ReleaseName') -and
            -not ($hasTagPattern -and $needsAssetVersion)
        if ($isResolvable) {
            return New-PrecheckDecision -Route ReleaseMetadata -Package $Package
        }
        return New-PrecheckDecision -Route Include -Package $Package -Properties @{ Reason = 'UnpredictableVersionSource' }
    }

    if (-not $isValidRepo) {
        return New-PrecheckDecision -Route Include -Package $Package -Properties @{ Reason = 'InvalidRepoFormat' }
    }
    return New-PrecheckDecision -Route LatestTag -Package $Package
}

function Invoke-PrecheckBatchQuery {
    <#
    .SYNOPSIS
        Looks up many items with few GraphQL queries.

    .DESCRIPTION
        Returns one object per item with Item, Failed and Value. A failed batch
        only fails its own items. An error for one alias is a failed lookup,
        never evidence that the object does not exist.
    #>
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]] $Items,
        # Receives an item, returns its GraphQL field.
        [Parameter(Mandatory = $true)] [scriptblock] $FieldBuilder,
        [Parameter(Mandatory = $true)] [string] $AliasPrefix,
        # Used in warnings, e.g. "release".
        [Parameter(Mandatory = $true)] [string] $Description,
        [Parameter(Mandatory = $true)] [scriptblock] $GraphQlInvoker,
        [Parameter(Mandatory = $true)] [int] $BatchSize,
        # The fields are read from microsoft/winget-pkgs instead of the query root.
        [switch] $InWingetPkgs
    )

    for ($offset = 0; $offset -lt $Items.Count; $offset += $BatchSize) {
        $slice = @($Items[$offset..([Math]::Min($offset + $BatchSize, $Items.Count) - 1)])
        $aliases = @(for ($i = 0; $i -lt $slice.Count; $i++) { "$AliasPrefix$i" })
        $fields = for ($i = 0; $i -lt $slice.Count; $i++) { "$($aliases[$i]): $(& $FieldBuilder $slice[$i])" }
        $query = if ($InWingetPkgs) {
            "query {`n  repository(owner: `"microsoft`", name: `"winget-pkgs`") {`n    " + ($fields -join "`n    ") + "`n  }`n}"
        }
        else {
            "query {`n  " + ($fields -join "`n  ") + "`n}"
        }

        $data = $null
        $errorInfo = $null
        $batchFailure = $null
        try {
            $response = & $GraphQlInvoker $query
            $errorInfo = Get-WingetPrecheckErroredAlias -Response $response -ExpectedAliases $aliases
            if ($errorInfo.WholeBatchFailed) {
                throw 'GraphQL returned no data or unattributable errors.'
            }
            $data = Get-WingetGraphQlFieldValue -InputObject $response -Name 'data'
            if ($InWingetPkgs) {
                $data = Get-WingetGraphQlFieldValue -InputObject $data -Name 'repository'
                if ($null -eq $data) {
                    throw 'GraphQL could not read microsoft/winget-pkgs.'
                }
            }
        }
        catch {
            $batchFailure = $_.Exception.Message
            Write-Warning "Update precheck $Description query failed for a batch of $($slice.Count): $batchFailure"
        }

        if ($null -eq $batchFailure -and $errorInfo.ErroredAliases.Count -gt 0) {
            $failedNames = for ($i = 0; $i -lt $slice.Count; $i++) {
                if (-not $errorInfo.ErroredAliases.Contains($aliases[$i])) { continue }
                if ($slice[$i] -is [string]) { $slice[$i] }
                else { Get-WingetPrecheckPackageField -Package $slice[$i] -Name 'id' }
            }
            Write-Warning "Update precheck $Description query returned errors for: $($failedNames -join ', ')."
        }

        for ($i = 0; $i -lt $slice.Count; $i++) {
            $failed = $null -ne $batchFailure -or $errorInfo.ErroredAliases.Contains($aliases[$i])
            [PSCustomObject]@{
                Item   = $slice[$i]
                Failed = $failed
                Value  = if (-not $failed) { Get-WingetGraphQlFieldValue -InputObject $data -Name $aliases[$i] }
            }
        }
    }
}

function Get-PrecheckRepositoryField {
    param(
        [Parameter(Mandatory = $true)] [string] $Repo,
        [Parameter(Mandatory = $true)] [string] $Selection
    )

    $owner, $name = $Repo.Split('/', 2)
    return "repository(owner: $(ConvertTo-WingetGraphQlStringLiteral -Value $owner), name: $(ConvertTo-WingetGraphQlStringLiteral -Value $name)) { $Selection }"
}

function Get-PrecheckHeldDecision {
    # Returns a skip when the last attempt stopped for a known reason that still
    # applies, or nothing when the package may run.
    param(
        [Parameter(Mandatory = $true)] $Package,
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $Version,
        [AllowEmptyString()] [string] $StatePath
    )

    if ([string]::IsNullOrWhiteSpace($StatePath)) { return }
    $hold = Get-PackageStateHold -StatePath $StatePath -Package $Package -Version $Version
    if ($null -eq $hold) { return }
    return New-PrecheckDecision -Route Skipped -Package $Package -Properties ([ordered]@{
            Reason     = 'Held'
            Version    = $Version
            HoldReason = [string]$hold['reason']
            Detail     = [string]$hold['detail']
            HeldAt     = [string]$hold['heldAt']
        })
}

function Get-PrecheckNoReleaseDecision {
    param(
        [Parameter(Mandatory = $true)] $Package,
        [AllowEmptyString()] [string] $StatePath
    )

    $held = Get-PrecheckHeldDecision -Package $Package -Version '' -StatePath $StatePath
    if ($held) { return $held }
    return New-PrecheckDecision -Route Include -Package $Package -Properties ([ordered]@{ Reason = 'NoReleaseFound'; Version = '' })
}

function Resolve-PrecheckLatestTag {
    # Finds the version of packages that follow the latest release tag. Packages
    # of the same repository share one lookup.
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]] $Packages,
        [Parameter(Mandatory = $true)] [scriptblock] $GraphQlInvoker,
        [Parameter(Mandatory = $true)] [int] $BatchSize,
        [AllowEmptyString()] [string] $StatePath
    )

    $repos = @($Packages | ForEach-Object { Get-WingetPrecheckPackageField -Package $_ -Name 'repo' } | Sort-Object -Unique)
    $lookupByRepo = @{}
    Invoke-PrecheckBatchQuery -Items $repos -AliasPrefix 'r' -Description 'release' -GraphQlInvoker $GraphQlInvoker -BatchSize $BatchSize -FieldBuilder {
        param($Repo)
        Get-PrecheckRepositoryField -Repo $Repo -Selection 'latestRelease { tagName }'
    } | ForEach-Object { $lookupByRepo[$_.Item] = $_ }

    foreach ($package in $Packages) {
        $lookup = $lookupByRepo[(Get-WingetPrecheckPackageField -Package $package -Name 'repo')]
        if ($lookup.Failed) {
            New-PrecheckDecision -Route Include -Package $package -Properties @{ Reason = 'PrecheckBatchFailed' }
            continue
        }

        $latestRelease = Get-WingetGraphQlFieldValue -InputObject $lookup.Value -Name 'latestRelease'
        $tag = [string](Get-WingetGraphQlFieldValue -InputObject $latestRelease -Name 'tagName')
        if ([string]::IsNullOrWhiteSpace($tag)) {
            Get-PrecheckNoReleaseDecision -Package $package -StatePath $StatePath
            continue
        }

        $version = Remove-GHTagPrefixes -Tag $tag
        if ([string]::IsNullOrWhiteSpace($version)) {
            New-PrecheckDecision -Route Include -Package $package -Properties @{ Reason = 'NoReleaseFound' }
        }
        else {
            New-PrecheckDecision -Route Candidate -Package $package -Properties @{ Version = $version }
        }
    }
}

function Get-PrecheckReleaseSelection {
    # The release fields that Resolve-WingetPrecheckReleaseVersion needs.
    param([Parameter(Mandatory = $true)] $Package)

    if (-not [string]::IsNullOrWhiteSpace((Get-WingetPrecheckPackageField -Package $Package -Name 'tagPattern'))) {
        # Window shared with Get-LatestGHVersionTag so precheck and full
        # job scan the same set of recent releases.
        return "releases(first: $(Get-WingetReleaseLookbackWindow), orderBy: {field: CREATED_AT, direction: DESC}) { nodes { tagName name isDraft isPrerelease publishedAt } }"
    }

    $fields = 'tagName'
    if ((Get-WingetPrecheckPackageField -Package $Package -Name 'versionSource') -eq 'ReleaseName') { $fields += ' name' }
    if ((Get-WingetPrecheckPackageField -Package $Package -Name 'url') -match '\{ARPVERSION\}') { $fields += ' releaseAssets(first: 100) { nodes { downloadUrl } }' }
    return "latestRelease { $fields }"
}

function Resolve-PrecheckReleaseMetadata {
    # Finds the version of packages that need more than the latest tag
    # (tagPattern, ReleaseName, {ARPVERSION}). Whatever cannot be resolved is
    # included.
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]] $Packages,
        [Parameter(Mandatory = $true)] [scriptblock] $GraphQlInvoker,
        [Parameter(Mandatory = $true)] [int] $BatchSize,
        [AllowEmptyString()] [string] $StatePath
    )

    $lookups = Invoke-PrecheckBatchQuery -Items $Packages -AliasPrefix 'u' -Description 'release-metadata' -GraphQlInvoker $GraphQlInvoker -BatchSize $BatchSize -FieldBuilder {
        param($Package)
        Get-PrecheckRepositoryField -Repo (Get-WingetPrecheckPackageField -Package $Package -Name 'repo') -Selection (Get-PrecheckReleaseSelection -Package $Package)
    }

    foreach ($lookup in $lookups) {
        $package = $lookup.Item
        if ($lookup.Failed) {
            New-PrecheckDecision -Route Include -Package $package -Properties @{ Reason = 'PrecheckBatchFailed' }
            continue
        }
        if ($null -ne $lookup.Value -and $null -eq (Get-WingetPrecheckRelease -Package $package -Repository $lookup.Value)) {
            Get-PrecheckNoReleaseDecision -Package $package -StatePath $StatePath
            continue
        }

        $version = [string](Resolve-WingetPrecheckReleaseVersion -Package $package -Repository $lookup.Value)
        if ([string]::IsNullOrWhiteSpace($version)) {
            New-PrecheckDecision -Route Include -Package $package -Properties @{ Reason = 'UnpredictableVersionSource' }
        }
        else {
            New-PrecheckDecision -Route Candidate -Package $package -Properties @{ Version = $version }
        }
    }
}

function Get-PrecheckSourceIndexVersions {
    # Newest version by package identifier from the winget source index. Empty
    # when the index is not available.
    param([Parameter(Mandatory = $true)] [scriptblock] $SourceIndexProvider)

    $versions = [System.Collections.Generic.Dictionary[string, string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    try {
        foreach ($row in @(& $SourceIndexProvider)) {
            $id = [string](Get-WingetGraphQlFieldValue -InputObject $row -Name 'PackageIdentifier')
            $version = [string](Get-WingetGraphQlFieldValue -InputObject $row -Name 'WingetVersion')
            if (-not [string]::IsNullOrWhiteSpace($id) -and -not [string]::IsNullOrWhiteSpace($version)) {
                $versions[$id] = $version
            }
        }
    }
    catch {
        # Fail-open: without the index, the affected packages stay included.
        Write-Warning "Winget source index fallback unavailable: $($_.Exception.Message). Including the affected packages."
        $versions.Clear()
    }
    return $versions
}

function Get-PrecheckPublishedVersions {
    <#
    .SYNOPSIS
        Reads the published versions of the candidates from microsoft/winget-pkgs.

    .DESCRIPTION
        Returns a hashtable by package identifier with Status (Resolved, Missing
        or Failed) and Versions. When a lookup fails, the winget source index (a
        CDN copy of the catalog that lags master by a few hours) supplies the
        version instead. The lag can only cause an extra include, never a false
        skip.
    #>
    param(
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]] $Candidates,
        [Parameter(Mandatory = $true)] [scriptblock] $GraphQlInvoker,
        [Parameter(Mandatory = $true)] [int] $BatchSize,
        [Parameter(Mandatory = $true)] [scriptblock] $SourceIndexProvider
    )

    $ids = @($Candidates | ForEach-Object { Get-WingetPrecheckPackageField -Package $_.Package -Name 'id' })
    $lookups = @(Invoke-PrecheckBatchQuery -Items $ids -AliasPrefix 'p' -Description 'winget-pkgs' -InWingetPkgs -GraphQlInvoker $GraphQlInvoker -BatchSize $BatchSize -FieldBuilder {
            param($PackageId)
            $expression = 'master:' + (Get-WingetPackageRelativePath -PackageIdentifier $PackageId)
            "object(expression: $(ConvertTo-WingetGraphQlStringLiteral -Value $expression)) { ... on Tree { entries { name type } } }"
        })

    $indexVersions = $null
    if (@($lookups | Where-Object Failed).Count -gt 0) {
        Write-Warning 'Falling back to the winget source index for the failed winget-pkgs lookups.'
        $indexVersions = Get-PrecheckSourceIndexVersions -SourceIndexProvider $SourceIndexProvider
    }

    $published = @{}
    foreach ($lookup in $lookups) {
        $status = 'Resolved'
        $versions = @()
        if ($lookup.Failed) {
            # Not in the index means a brand-new package or no index. Neither
            # proves that the version is published.
            if ($indexVersions.ContainsKey($lookup.Item)) { $versions = @($indexVersions[$lookup.Item]) }
            else { $status = 'Failed' }
        }
        elseif ($null -eq $lookup.Value) {
            $status = 'Missing'
        }
        else {
            $versions = @(Get-WingetGraphQlFieldValue -InputObject $lookup.Value -Name 'entries' |
                    Where-Object { "$(Get-WingetGraphQlFieldValue -InputObject $_ -Name 'type')" -eq 'tree' } |
                    ForEach-Object { [string](Get-WingetGraphQlFieldValue -InputObject $_ -Name 'name') })
        }
        $published[$lookup.Item] = [PSCustomObject]@{ Status = $status; Versions = $versions }
    }
    return $published
}

function Get-PrecheckPublishedDecision {
    # Compares a candidate with its published versions. Returns nothing when the
    # version is new and nothing holds it.
    param(
        [Parameter(Mandatory = $true)] $Candidate,
        [Parameter(Mandatory = $true)] $Published,
        # Only for versions from package scripts: a website can show an old
        # version again, but a repository can still release for an older line.
        [bool] $SkipOlder,
        [AllowEmptyString()] [string] $StatePath
    )

    $package = $Candidate.Package
    $version = [string]$Candidate.Version
    if ($Published.Status -eq 'Failed') {
        return New-PrecheckDecision -Route Include -Package $package -Properties ([ordered]@{ Reason = 'PrecheckBatchFailed'; Version = $version })
    }
    if ($Published.Status -eq 'Missing') {
        Write-Warning "Package $(Get-WingetPrecheckPackageField -Package $package -Name 'id') was not found in microsoft/winget-pkgs. Skipping it in the update precheck."
        return New-PrecheckDecision -Route Skipped -Package $package -Properties @{ Reason = 'PackageMissing' }
    }

    if ($null -ne (Find-WingetPublishedVersionMatch -Version $version -PublishedVersions $Published.Versions)) {
        return New-PrecheckDecision -Route Skipped -Package $package -Properties ([ordered]@{ Reason = 'AlreadyPublished'; Version = $version })
    }

    if ($SkipOlder) {
        $newestVersion = Get-WingetNewestVersion -Versions $Published.Versions
        if (Test-WingetVersionOlder -Version $version -PublishedVersion $newestVersion) {
            return New-PrecheckDecision -Route Skipped -Package $package -Properties ([ordered]@{
                    Reason = 'OlderThanPublished'; Version = $version; PublishedVersion = $newestVersion
                })
        }
    }

    return Get-PrecheckHeldDecision -Package $package -Version $version -StatePath $StatePath
}

function Get-PrecheckOpenPrDecision {
    # Skips a new version that already has an open pull request. The state caches
    # what a search found. Searches is a counter with a Remaining property;
    # without any left, and after a failed search, the package is included.
    param(
        [Parameter(Mandatory = $true)] $Candidate,
        [Parameter(Mandatory = $true)] [string] $StatePath,
        [Parameter(Mandatory = $true)] [int] $TtlHours,
        [Parameter(Mandatory = $true)] [scriptblock] $OpenPrTester,
        [Parameter(Mandatory = $true)] $Searches
    )

    $package = $Candidate.Package
    $packageId = Get-WingetPrecheckPackageField -Package $package -Name 'id'
    $version = [string]$Candidate.Version
    $includeNew = New-PrecheckDecision -Route Include -Package $package -Properties ([ordered]@{ Reason = 'NewVersion'; Version = $version })
    $skipOpenPr = New-PrecheckDecision -Route Skipped -Package $package -Properties ([ordered]@{ Reason = 'OpenPrExists'; Version = $version })

    if (Test-PackageStateOpenPrFresh -StatePath $StatePath -PackageIdentifier $packageId -Version $version -TtlHours $TtlHours) {
        return $skipOpenPr
    }
    if ($Searches.Remaining -le 0) {
        return $includeNew
    }

    $Searches.Remaining--
    try {
        $hasOpenPr = [bool](& $OpenPrTester $packageId $version)
    }
    catch {
        Write-Warning "Open-PR check for $packageId $version failed: $($_.Exception.Message). Including the package."
        return $includeNew
    }

    try {
        if ($hasOpenPr) {
            Set-PackageStateOpenPr -StatePath $StatePath -PackageIdentifier $packageId -Version $version
        }
        else {
            # Drop any stale marker so future runs don't trust it.
            Set-PackageStateOpenPr -StatePath $StatePath -PackageIdentifier $packageId -Clear
        }
    }
    catch {
        Write-Warning "Could not update the open-PR marker for ${packageId}: $($_.Exception.Message)"
    }

    if ($hasOpenPr) { return $skipOpenPr }
    return $includeNew
}
