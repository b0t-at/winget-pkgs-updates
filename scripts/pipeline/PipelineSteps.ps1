# The decisions of the update workflow. Pure functions, no API calls.

function Get-ManifestIndex {
    <#
    .SYNOPSIS
        Maps each package identifier to the folder that holds its manifest.
    .DESCRIPTION
        Reads the identifier from the manifests, because download-artifact
        creates a folder per artifact only when it downloads more than one.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path)

    $index = @{}
    foreach ($file in Get-ChildItem -LiteralPath $Path -Filter '*.yaml' -File -Recurse -ErrorAction Ignore) {
        if ((Get-Content -LiteralPath $file.FullName -Raw) -match '(?m)^PackageIdentifier:\s*[''"]?(?<Id>[^\s''"]+)') {
            $index[$Matches['Id']] = $file.DirectoryName
        }
    }
    return $index
}

function Get-GeneratedPackage {
    <#
    .SYNOPSIS
        Lists the packages whose manifest was uploaded in this run.
    .PARAMETER Artifacts
        The run's artifacts from the GitHub API.
    .PARAMETER Selected
        The entries of the generation matrix.
    .PARAMETER ManifestIndex
        Result of Get-ManifestIndex.
    .OUTPUTS
        Entries of the validation matrix. artifactId names the exact upload, so
        nothing that a later job uploads can replace it.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Artifacts,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Selected,
        [Parameter(Mandatory)] [System.Collections.IDictionary] $ManifestIndex
    )

    foreach ($artifact in $Artifacts) {
        if ($artifact.name -notmatch '^manifest__(?<Id>.+)__(?<Version>.+)$') { continue }
        $id = $Matches['Id']
        $version = $Matches['Version']
        if (-not $ManifestIndex.Contains($id)) {
            throw "The manifest of $id was uploaded but could not be read."
        }
        $entry = $Selected | Where-Object id -CEQ $id | Select-Object -First 1
        $hash = Get-ManifestHash -ManifestPath $ManifestIndex[$id]
        [PSCustomObject]@{
            PackageName            = $id
            version                = $version
            artifactId             = $artifact.id
            allowStructuralRewrite = $entry.allowStructuralRewrite -eq $true
            manifestHash           = $hash.ManifestHash
            installerHashes        = @($hash.InstallerHashes)
        }
    }
}

function Select-ValidatedPackage {
    <#
    .SYNOPSIS
        Returns the generated packages that passed validation.
    .PARAMETER Generated
        Entries of the validation matrix, built before the self-hosted jobs ran.
        Those jobs only decide whether an entry passed, not what is submitted.
    .PARAMETER ArtifactNames
        Names of the run's artifacts, with a validated__ marker per passed package.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Generated,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [string[]] $ArtifactNames
    )

    $Generated | Where-Object { "validated__$($_.PackageName)__$($_.version)" -cin $ArtifactNames }
}

function Get-GenerationHold {
    <#
    .SYNOPSIS
        Lists the packages that would stop for the same reason in the next run.
    .PARAMETER Outcomes
        The files written by Write-GenerationOutcome.ps1.
    .PARAMETER Selected
        The entries of the generation matrix. Entries without `precheck` are left
        out: the update check does not know their pending version, so a hold
        could suppress a new one.
    .OUTPUTS
        Parameters for Set-PackageStateHold.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Outcomes,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Selected
    )

    # Other stops, such as a crash or a release that is too fresh, can end at any time.
    $lastingReasons = 'QuestionsRequired', 'BlockedByUpstreamVerdict', 'BlockedByUpstreamValidation', 'NoReleaseFound', 'PRExists', 'VersionExists'
    foreach ($outcome in $Outcomes) {
        $precheck = ($Selected | Where-Object id -CEQ $outcome.package | Select-Object -First 1).precheck
        if ($outcome.reason -cnotin $lastingReasons -or -not $precheck) { continue }
        @{
            PackageIdentifier = $outcome.package
            Version           = $precheck.version
            EntryHash         = $precheck.entryHash
            Reason            = $outcome.reason
            Detail            = "$($outcome.error)"
        }
    }
}

function ConvertTo-MatrixJson {
    <#
    .SYNOPSIS
        Renders packages as the JSON of a job matrix.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Packages)

    ConvertTo-Json -InputObject @{ include = $Packages } -Depth 5 -Compress
}

function ConvertTo-MarkdownCell {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()] [object] $Value)

    $text = ("$Value" -replace '\s*[\r\n]+\s*', ' ').Trim()
    if ($text) { $text.Replace('|', '\|') } else { '-' }
}

function Format-GenerationSummary {
    <#
    .SYNOPSIS
        Renders the packages that produced no manifest, grouped by what to do about them.
    .PARAMETER Outcomes
        The files written by Write-GenerationOutcome.ps1.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Outcomes)

    $groups = [ordered]@{
        QuestionsRequired        = ':warning: Packages waiting on a safety-question decision', 'WinMatsch stopped at a safety question. Review the entry in the package list: URL architecture hints, `overridePack`, `allowStructuralRewrite`.'
        BlockedByUpstreamVerdict = ':no_entry: Packages blocked by stored upstream verdicts', 'The update would repeat a rejected winget-pkgs submission. Verdicts expire on their own; set `ignoreUpstreamVerdict: true` only after a review.'
        NoReleaseFound           = ':ghost: Packages without a matching release', 'None of the newest releases matches the entry in the package list. Check `tagPattern`, or retire the entry if the stream has ended.'
        OlderThanPublished       = ':rewind: Packages with a version older than the published one', 'The package script found an older version than winget-pkgs has. Check the website and the script in `scripts/Packages`.'
        Failed                   = ':x: Failed generations', 'The generator or the package script failed. The job log has the details.'
    }
    $sections = foreach ($reason in $groups.Keys) {
        $rows = @($Outcomes | Where-Object reason -EQ $reason | Sort-Object package)
        if ($rows.Count -eq 0) { continue }
        $title, $help = $groups[$reason]
        "## $title ($($rows.Count))", '', $help, '', '| Package | Version | Code | Detail |', '| --- | --- | --- | --- |'
        foreach ($row in $rows) {
            $cells = $row.package, $row.version, $row.code, $row.error | ForEach-Object { ConvertTo-MarkdownCell $_ }
            "| $($cells -join ' | ') |"
        }
        ''
    }
    @($sections) -join "`n"
}
