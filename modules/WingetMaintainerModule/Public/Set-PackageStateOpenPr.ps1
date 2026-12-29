function Set-PackageStateOpenPr {
    <#
    .SYNOPSIS
        Records or clears the cached open-PR marker for a package in the state file.

    .DESCRIPTION
        Stores a nested "openPr" object ({ version, checkedAt }) on the package's state
        entry so the pre-matrix update check can skip packages that already have an open
        upstream PR for the pending version. Creates a minimal entry when the package has
        no state yet and preserves all other fields on existing entries.

        With -Clear, removes the openPr marker (and the entry itself when nothing else
        remains). Clearing is a no-op that leaves the file untouched when no marker exists.

    .PARAMETER StatePath
        Path of the checked-out state branch.

    .PARAMETER PackageIdentifier
        The winget package identifier (e.g., "MongoDB.Server").

    .PARAMETER Version
        The pending version an open upstream PR was found for.

    .PARAMETER CheckedAt
        UTC timestamp of the PR check. Defaults to now; injectable for tests.

    .PARAMETER Clear
        Removes the cached open-PR marker instead of setting it.
    #>
    [CmdletBinding(DefaultParameterSetName = 'Set')]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StatePath,

        [Parameter(Mandatory = $true)]
        [string] $PackageIdentifier,

        [Parameter(Mandatory = $true, ParameterSetName = 'Set')]
        [string] $Version,

        [Parameter(Mandatory = $false, ParameterSetName = 'Set')]
        [datetime] $CheckedAt = (Get-Date).ToUniversalTime(),

        [Parameter(Mandatory = $true, ParameterSetName = 'Clear')]
        [switch] $Clear
    )

    $entry = Get-PackageState -StatePath $StatePath -PackageIdentifier $PackageIdentifier
    if ($null -eq $entry) { $entry = [ordered]@{} }

    if ($Clear) {
        if (-not $entry.Contains('openPr')) { return }
        $entry.Remove('openPr')
    }
    else {
        $entry['openPr'] = [ordered]@{
            version   = $Version
            checkedAt = $CheckedAt.ToUniversalTime().ToString('o')
        }
    }
    Write-StateFile -Path (Get-PackageStateFile $StatePath $PackageIdentifier) -Entry $entry
}
