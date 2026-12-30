function Get-WingetPackageRelativePath {
    param(
        [Parameter(Mandatory = $true)] [string] $PackageIdentifier
    )

    if ([string]::IsNullOrWhiteSpace($PackageIdentifier)) {
        throw 'PackageIdentifier is required.'
    }

    $firstChar = $PackageIdentifier.Substring(0, 1).ToLowerInvariant()
    $packagePath = $PackageIdentifier.Replace('.', '/')
    return "manifests/$firstChar/$packagePath"
}

function Get-WingetGitHubHeaders {
    $headers = @{
        'Accept'     = 'application/vnd.github+json'
        'User-Agent' = 'winget-pkgs-updates'
    }

    if (-not [string]::IsNullOrWhiteSpace($env:WINGET_PKGS_GITHUB_TOKEN)) {
        $headers['Authorization'] = "Bearer $($env:WINGET_PKGS_GITHUB_TOKEN)"
    }
    elseif (-not [string]::IsNullOrWhiteSpace($env:GITHUB_TOKEN)) {
        $headers['Authorization'] = "Bearer $($env:GITHUB_TOKEN)"
    }

    return $headers
}

function Get-WingetGitHubToken {
    if (-not [string]::IsNullOrWhiteSpace($env:WINGET_UPSTREAM_READ_TOKEN)) {
        return $env:WINGET_UPSTREAM_READ_TOKEN
    }

    $authorization = [string](Get-WingetGitHubHeaders)['Authorization']
    if (-not [string]::IsNullOrWhiteSpace($authorization)) {
        return $authorization.Substring('Bearer '.Length)
    }

    return $null
}

function Get-WingetPublishedVersionsFromGitHub {
    param(
        [Parameter(Mandatory = $true)] [string] $PackageIdentifier,
        [Parameter(Mandatory = $false)]
        [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')]
        [string] $Repository = 'microsoft/winget-pkgs'
    )

    $packageRelativePath = Get-WingetPackageRelativePath -PackageIdentifier $PackageIdentifier
    $uri = "https://api.github.com/repos/$Repository/contents/$packageRelativePath`?ref=master"
    try {
        $entries = @(Invoke-GitHubApiRequest `
                -Uri $uri `
                -Token (Get-WingetGitHubToken) `
                -MaxAttempts 6 `
                -MaxTotalWaitSeconds 300)
    }
    catch {
        $details = Get-GitHubApiErrorDetails -ErrorRecord $_
        if ($details.StatusCode -eq 404) {
            return [PSCustomObject]@{
                PackageExists = $false
                Versions      = @()
            }
        }

        throw
    }

    $versions = @($entries | Where-Object { $_.type -eq 'dir' } | ForEach-Object { [string]$_.name } | Sort-Object -Unique)

    return [PSCustomObject]@{
        PackageExists = $true
        Versions      = $versions
    }
}

function Get-WingetSortableVersionKey {
    <#
    .SYNOPSIS
        Turns a version into a text key that sorts in release order.

    .DESCRIPTION
        A prerelease sorts below its release: 1.2.0-rc1 < 1.2.0 < 1.2.0.1.
        Only the words listed here count as a prerelease. Any other suffix is a
        later build of the same version: 3.9 < 3.9a, 8.1.4 < 8.1.4-1. That
        includes a bare a1 or b2, which can mean either.
        A leading v has no meaning: v0.7.1 < 0.8.0.

        Each part of the key starts with a digit for its kind, because the
        order of punctuation depends on the culture:
        0 prerelease, 1 end, 2 other separator, 3 dot, 4 number, then letters.
    #>
    param([AllowNull()] [string] $Version)

    if ([string]::IsNullOrWhiteSpace($Version)) {
        return ''
    }

    # The .0 segments before a prerelease are dropped, so that 1.2.0-rc1 also
    # sorts below 1.2.
    $pattern = '(?:(?<=[0-9])(?:\.0+)+)?[^0-9a-z]*(?<![a-z])' +
        '(?<prerelease>alpha|beta|canary|dev|eap?|insiders?|nightly|pre-?release|preview|pre|rc|snapshot|unstable)' +
        '(?![a-z])[^0-9a-z]*' +
        '|(?<number>[0-9]+)|(?<dot>\.)|(?<separator>[^0-9a-z.]+)'

    $key = [regex]::Replace(($Version.Trim() -replace '^v(?=\d)'), $pattern, {
            param($Match)
            if ($Match.Groups['prerelease'].Success) { return '0' + $Match.Groups['prerelease'].Value.Replace('-', '') }
            if ($Match.Groups['number'].Success) { return '4' + $Match.Value.PadLeft(20, '0') }
            if ($Match.Groups['dot'].Success) { return '3' }
            return '2'
        }, [System.Text.RegularExpressions.RegexOptions]'IgnoreCase, CultureInvariant')

    return $key + '1'
}

function Get-WingetNewestVersion {
    <#
    .SYNOPSIS
        Returns the newest of the version folders of a package.
    .DESCRIPTION
        Folders without a leading digit belong to other packages:
        SublimeHQ/SublimeMerge also holds Dev and Portable. They only count when
        there is nothing else.
    #>
    [OutputType([string])]
    param([AllowNull()] [AllowEmptyCollection()] [string[]] $Versions)

    $numbered = @($Versions -match '^v?\d')
    $(if ($numbered) { $numbered } else { $Versions }) |
        Sort-Object { Get-WingetSortableVersionKey -Version $_ } -Descending |
        Select-Object -First 1
}

function Test-WingetVersionOlder {
    <#
    .SYNOPSIS
        Tells whether a version is older than a published one.
    #>
    [OutputType([bool])]
    param(
        [Parameter(Mandatory)] [string] $Version,
        [AllowNull()] [AllowEmptyString()] [string] $PublishedVersion
    )

    if (-not $PublishedVersion) { return $false }
    return (Get-WingetSortableVersionKey -Version $Version) -lt (Get-WingetSortableVersionKey -Version $PublishedVersion)
}

function Get-WingetNumericVersionAlias {
    param([AllowNull()] [string] $Version)

    # winget-pkgs has versions such as v0.7.1 from other submitters.
    if ([string]::IsNullOrWhiteSpace($Version) -or $Version -notmatch '^v?(?<Number>\d+(\.\d+)*)$') {
        return $null
    }

    $segments = [System.Collections.Generic.List[string]]::new()
    foreach ($segment in $Matches['Number'].Split('.')) {
        $normalizedSegment = $segment.TrimStart('0')
        if ([string]::IsNullOrWhiteSpace($normalizedSegment)) {
            $normalizedSegment = '0'
        }
        $segments.Add($normalizedSegment)
    }

    while ($segments.Count -gt 1 -and $segments[$segments.Count - 1] -eq '0') {
        $segments.RemoveAt($segments.Count - 1)
    }

    return ($segments.ToArray() -join '.')
}

function Find-WingetPublishedVersionMatch {
    param(
        [Parameter(Mandatory = $true)] [string] $Version,
        [Parameter(Mandatory = $false)] [string[]] $PublishedVersions = @()
    )

    $exactMatch = @($PublishedVersions | Where-Object { $_ -eq $Version } | Select-Object -First 1)
    if ($exactMatch.Count -gt 0) {
        return [PSCustomObject]@{
            Version   = $exactMatch[0]
            MatchType = 'Exact'
        }
    }

    $versionAlias = Get-WingetNumericVersionAlias -Version $Version
    if ([string]::IsNullOrWhiteSpace($versionAlias)) {
        return $null
    }

    $aliasMatches = @($PublishedVersions |
        Where-Object { $_ -ne $Version -and (Get-WingetNumericVersionAlias -Version $_) -eq $versionAlias } |
        Sort-Object { Get-WingetSortableVersionKey -Version $_ } -Descending)

    if ($aliasMatches.Count -gt 0) {
        return [PSCustomObject]@{
            Version   = $aliasMatches[0]
            MatchType = 'NumericAlias'
        }
    }

    return $null
}

function ConvertTo-WingetVersionStyle {
    param(
        [Parameter(Mandatory = $true)] [string] $Version,
        [Parameter(Mandatory = $false)] [string[]] $PublishedVersions = @()
    )

    if ([string]::IsNullOrWhiteSpace($Version) -or $Version -notmatch '^\d+(\.\d+)*$') {
        return $Version
    }

    $requestedSegments = $Version.Split('.')
    $styleCandidates = @($PublishedVersions |
        Where-Object { $_ -match '^\d+(\.\d+)*$' -and $_.Split('.').Count -eq $requestedSegments.Count } |
        Sort-Object { Get-WingetSortableVersionKey -Version $_ } -Descending)

    if ($styleCandidates.Count -eq 0) {
        return $Version
    }

    $styleSegments = $styleCandidates[0].Split('.')
    $alignedSegments = [System.Collections.Generic.List[string]]::new()

    for ($index = 0; $index -lt $requestedSegments.Count; $index++) {
        $requestedSegment = $requestedSegments[$index]
        $styleSegment = $styleSegments[$index]
        $normalizedSegment = $requestedSegment.TrimStart('0')
        if ([string]::IsNullOrWhiteSpace($normalizedSegment)) {
            $normalizedSegment = '0'
        }

        if ($styleSegment -match '^0+\d+$') {
            $alignedSegments.Add($normalizedSegment.PadLeft($styleSegment.Length, '0'))
        }
        else {
            # Preserve the upstream notation (including leading zeros, e.g. qaac 3.05);
            # only a zero-padded published style may reshape a segment.
            $alignedSegments.Add($requestedSegment)
        }
    }

    return ($alignedSegments.ToArray() -join '.')
}