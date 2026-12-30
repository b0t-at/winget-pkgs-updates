# Rules that compare a manifest set with the versions in winget-pkgs. Each one
# returns its messages, or nothing when the manifest is fine.

$script:InstallerManifestStickyProperties = @(
    'MinimumOSVersion', 'Platform', 'InstallerSwitches', 'InstallModes', 'UpgradeBehavior',
    'Commands', 'Protocols', 'FileExtensions', 'Dependencies', 'Capabilities',
    'RestrictedCapabilities', 'AppsAndFeaturesEntries', 'Scope', 'ElevationRequirement',
    'ExpectedReturnCodes', 'UnsupportedOSArchitectures', 'Markets', 'NestedInstallerType',
    'NestedInstallerFiles', 'PackageFamilyName', 'ArchiveBinariesDependOnPath',
    'DisplayInstallWarnings', 'InstallationMetadata'
)

$script:InstallerEntryStickyProperties = @(
    'MinimumOSVersion', 'Platform', 'InstallerSwitches', 'InstallModes', 'UpgradeBehavior',
    'Commands', 'Protocols', 'FileExtensions', 'Dependencies', 'Capabilities',
    'RestrictedCapabilities', 'AppsAndFeaturesEntries', 'Scope', 'ElevationRequirement',
    'ExpectedReturnCodes', 'UnsupportedOSArchitectures', 'Markets', 'NestedInstallerType',
    'NestedInstallerFiles', 'PackageFamilyName', 'ArchiveBinariesDependOnPath',
    'DisplayInstallWarnings'
)

# Nested installer metadata is only meaningful for archive installers. Carrying it over to a
# non-archive installer produces manifests that winget itself rejects.
$script:NestedInstallerStickyProperties = @(
    'NestedInstallerType', 'NestedInstallerFiles', 'ArchiveBinariesDependOnPath'
)

function Test-VersionNotPublished {
    param(
        [Parameter(Mandatory = $true)] [pscustomobject] $CurrentManifestSet,
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]] $PublishedManifestSets
    )

    $version = $CurrentManifestSet.PackageVersion
    $publishedVersions = @($PublishedManifestSets | ForEach-Object { $_.PackageVersion })
    if (@($publishedVersions | Where-Object { $_ -eq $version }).Count -gt 0) {
        "Package version $version is already published in winget-pkgs."
    }

    $versionAlias = Get-WingetNumericVersionAlias -Version $version
    if (-not (Test-HasValue $versionAlias)) {
        return
    }

    foreach ($publishedVersion in $publishedVersions) {
        if ($publishedVersion -ne $version -and (Get-WingetNumericVersionAlias -Version $publishedVersion) -eq $versionAlias) {
            "Package version $version normalizes to the same numeric alias as published version $publishedVersion."
        }
    }
}

function Get-InstallerHashRecords {
    param([Parameter(Mandatory = $true)] [pscustomobject] $ManifestSet)

    $records = @()
    foreach ($installer in @($ManifestSet.InstallerEntries)) {
        $hash = [string](Get-PropertyValue -Object $installer -Name 'InstallerSha256')
        if (-not (Test-HasValue $hash)) {
            continue
        }

        $records += [PSCustomObject]@{
            Hash           = $hash.ToLowerInvariant()
            Architecture   = [string](Get-PropertyValue -Object $installer -Name 'Architecture')
            InstallerType  = [string](Get-PropertyValue -Object $installer -Name 'InstallerType')
            InstallerUrl   = [string](Get-PropertyValue -Object $installer -Name 'InstallerUrl')
            PackageVersion = $ManifestSet.PackageVersion
            Source         = $ManifestSet.Source
        }
    }

    return $records
}

function Test-InstallerHashNotPublished {
    param(
        [Parameter(Mandatory = $true)] [pscustomobject] $CurrentManifestSet,
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]] $PublishedManifestSets
    )

    $publishedRecords = @(
        $PublishedManifestSets |
            Where-Object { $_.PackageVersion -ne $CurrentManifestSet.PackageVersion } |
            ForEach-Object { Get-InstallerHashRecords -ManifestSet $_ }
    )

    foreach ($record in @(Get-InstallerHashRecords -ManifestSet $CurrentManifestSet)) {
        foreach ($duplicate in @($publishedRecords | Where-Object { $_.Hash -eq $record.Hash })) {
            $architectureSuffix = if (Test-HasValue $duplicate.Architecture) { " ($($duplicate.Architecture))" } else { '' }
            "Installer SHA256 $($record.Hash.ToUpperInvariant()) already exists in published version $($duplicate.PackageVersion)$architectureSuffix."
        }
    }
}

function Get-BaselineManifestSet {
    # The newest other published version. The new manifest is compared with it.
    param(
        [Parameter(Mandatory = $true)] [pscustomobject] $CurrentManifestSet,
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]] $PublishedManifestSets
    )

    return $PublishedManifestSets |
        Where-Object { $_.PackageVersion -ne $CurrentManifestSet.PackageVersion } |
        Sort-Object { Get-WingetSortableVersionKey -Version $_.PackageVersion } -Descending |
        Select-Object -First 1
}

function Get-MatchingInstallerEntry {
    param(
        [Parameter(Mandatory = $true)] [object[]] $CurrentEntries,
        [Parameter(Mandatory = $true)] [object] $ReferenceEntry
    )

    $candidates = @($CurrentEntries)
    if ($candidates.Count -eq 0) {
        return $null
    }

    $referenceArchitecture = [string](Get-PropertyValue -Object $ReferenceEntry -Name 'Architecture')
    if (Test-HasValue $referenceArchitecture) {
        $architectureMatches = @($candidates | Where-Object {
                [string](Get-PropertyValue -Object $_ -Name 'Architecture') -ieq $referenceArchitecture
            })
        if ($architectureMatches.Count -gt 0) {
            $candidates = $architectureMatches
        }
    }

    $referenceInstallerType = [string](Get-PropertyValue -Object $ReferenceEntry -Name 'InstallerType')
    if ((Test-HasValue $referenceInstallerType) -and $candidates.Count -gt 1) {
        $installerTypeMatches = @($candidates | Where-Object {
                [string](Get-PropertyValue -Object $_ -Name 'InstallerType') -ieq $referenceInstallerType
            })
        if ($installerTypeMatches.Count -gt 0) {
            $candidates = $installerTypeMatches
        }
    }

    # One installer can be listed once per scope, each entry with its own metadata.
    $referenceScope = [string](Get-PropertyValue -Object $ReferenceEntry -Name 'Scope')
    if ((Test-HasValue $referenceScope) -and $candidates.Count -gt 1) {
        $scopeMatches = @($candidates | Where-Object {
                [string](Get-PropertyValue -Object $_ -Name 'Scope') -ieq $referenceScope
            })
        if ($scopeMatches.Count -gt 0) {
            $candidates = $scopeMatches
        }
    }

    return $candidates | Select-Object -First 1
}

function Test-SupportsNestedInstallerMetadata {
    param(
        [Parameter(Mandatory = $true)] [AllowNull()] [object] $Installer,
        [Parameter(Mandatory = $true)] [object] $InstallerDocument
    )

    $installerType = if ($null -eq $Installer) {
        [string](Get-PropertyValue -Object $InstallerDocument -Name 'InstallerType')
    }
    else {
        [string](Get-EffectiveInstallerProperty -Installer $Installer -InstallerDocument $InstallerDocument -Name 'InstallerType')
    }

    return $installerType -ieq 'zip'
}

function Test-InstallerMetadataConsistency {
    param(
        [Parameter(Mandatory = $true)] [pscustomobject] $CurrentManifestSet,
        [Parameter(Mandatory = $true)] [pscustomobject] $PreviousManifestSet
    )

    $consistencyErrors = [System.Collections.Generic.List[string]]::new()
    $currentInstallerDocument = $CurrentManifestSet.InstallerDocument
    $previousInstallerDocument = $PreviousManifestSet.InstallerDocument

    if ($null -eq $currentInstallerDocument -or $null -eq $previousInstallerDocument) {
        return @()
    }

    $currentInstallers = @($CurrentManifestSet.InstallerEntries)
    foreach ($propertyName in $script:InstallerManifestStickyProperties) {
        if ($script:NestedInstallerStickyProperties -contains $propertyName) {
            $supportsNested = $false
            if ($currentInstallers.Count -eq 0) {
                $supportsNested = Test-SupportsNestedInstallerMetadata -Installer $null -InstallerDocument $currentInstallerDocument
            }
            else {
                foreach ($currentInstaller in $currentInstallers) {
                    if (Test-SupportsNestedInstallerMetadata -Installer $currentInstaller -InstallerDocument $currentInstallerDocument) {
                        $supportsNested = $true
                        break
                    }
                }
            }

            if (-not $supportsNested) {
                continue
            }
        }

        $previousValue = Get-PropertyValue -Object $previousInstallerDocument -Name $propertyName
        $currentValue = Get-PropertyValue -Object $currentInstallerDocument -Name $propertyName

        $allCurrentEntriesHaveValue = $currentInstallers.Count -gt 0
        foreach ($currentInstaller in $currentInstallers) {
            $effectiveValue = Get-EffectiveInstallerProperty -Installer $currentInstaller -InstallerDocument $currentInstallerDocument -Name $propertyName
            if (-not (Test-HasValue $effectiveValue)) {
                $allCurrentEntriesHaveValue = $false
                break
            }
        }

        if ((Test-HasValue $previousValue) -and -not (Test-HasValue $currentValue) -and -not $allCurrentEntriesHaveValue) {
            $consistencyErrors.Add("Missing property $propertyName compared to published version $($PreviousManifestSet.PackageVersion)")
        }
    }

    foreach ($previousInstaller in @($PreviousManifestSet.InstallerEntries)) {
        $matchingInstaller = Get-MatchingInstallerEntry -CurrentEntries $currentInstallers -ReferenceEntry $previousInstaller
        if ($null -eq $matchingInstaller) {
            continue
        }

        $architecture = [string](Get-PropertyValue -Object $previousInstaller -Name 'Architecture')
        $architectureSuffix = if (Test-HasValue $architecture) { " for architecture '$architecture'" } else { '' }

        foreach ($propertyName in $script:InstallerEntryStickyProperties) {
            if (($script:NestedInstallerStickyProperties -contains $propertyName) -and
                -not (Test-SupportsNestedInstallerMetadata -Installer $matchingInstaller -InstallerDocument $currentInstallerDocument)) {
                continue
            }

            $previousValue = Get-EffectiveInstallerProperty -Installer $previousInstaller -InstallerDocument $previousInstallerDocument -Name $propertyName
            $currentValue = Get-EffectiveInstallerProperty -Installer $matchingInstaller -InstallerDocument $currentInstallerDocument -Name $propertyName

            if ((Test-HasValue $previousValue) -and -not (Test-HasValue $currentValue)) {
                $consistencyErrors.Add("Missing installer property $propertyName$architectureSuffix compared to published version $($PreviousManifestSet.PackageVersion)")
            }
        }
    }

    return $consistencyErrors.ToArray()
}

function Get-InstallerUrlHost {
    param([AllowNull()] [string] $InstallerUrl)

    if (-not (Test-HasValue $InstallerUrl)) {
        return $null
    }

    try {
        return ([Uri]$InstallerUrl).Host
    }
    catch {
        return $null
    }
}

function Test-UpstreamDomainChange {
    param(
        [Parameter(Mandatory = $true)] [pscustomobject] $CurrentManifestSet,
        [Parameter(Mandatory = $true)] [pscustomobject] $PreviousManifestSet
    )

    $currentHosts = @(
        $CurrentManifestSet.InstallerEntries |
            ForEach-Object { Get-InstallerUrlHost -InstallerUrl ([string](Get-PropertyValue -Object $_ -Name 'InstallerUrl')) } |
            Where-Object { Test-HasValue $_ } |
            Sort-Object -Unique
    )
    $previousHosts = @(
        $PreviousManifestSet.InstallerEntries |
            ForEach-Object { Get-InstallerUrlHost -InstallerUrl ([string](Get-PropertyValue -Object $_ -Name 'InstallerUrl')) } |
            Where-Object { Test-HasValue $_ } |
            Sort-Object -Unique
    )

    if ($currentHosts.Count -eq 0 -or $previousHosts.Count -eq 0) {
        return @()
    }

    $newHosts = @($currentHosts | Where-Object { $_ -notin $previousHosts })
    if ($newHosts.Count -gt 0) {
        return "Installer download host changed from '$($previousHosts -join ', ')' to include '$($newHosts -join ', ')'. Review source legitimacy before submit."
    }
}
