function Set-PackageStateHold {
    <#
    .SYNOPSIS
        Records that a package stopped for a reason that a retry does not change.
    .PARAMETER Version
        The pending version as the update check resolved it. Empty when the
        package has no matching release.
    .PARAMETER EntryHash
        Result of Get-PackageEntryHash for the package list entry that was used.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $StatePath,
        [Parameter(Mandatory)] [string] $PackageIdentifier,
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Version,
        [Parameter(Mandatory)] [string] $EntryHash,
        [Parameter(Mandatory)] [string] $Reason,
        [AllowEmptyString()] [string] $Detail,
        [datetime] $HeldAt = [datetime]::UtcNow
    )

    $entry = Get-PackageState -StatePath $StatePath -PackageIdentifier $PackageIdentifier
    if ($null -eq $entry) { $entry = [ordered]@{} }
    $entry['hold'] = [ordered]@{
        reason    = $Reason
        version   = $Version
        detail    = $Detail
        entryHash = $EntryHash
        heldAt    = $HeldAt.ToUniversalTime().ToString('o')
    }
    Write-StateFile -Path (Get-PackageStateFile $StatePath $PackageIdentifier) -Entry $entry
}
