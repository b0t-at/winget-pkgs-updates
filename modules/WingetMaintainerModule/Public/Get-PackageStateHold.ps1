function Get-PackageStateHold {
    <#
    .SYNOPSIS
        Returns the hold that still applies to a package, or nothing.
    .DESCRIPTION
        A hold ends when the pending version or the package list entry changes,
        and after RetryAfterDays, because the cause can also disappear elsewhere:
        in WinMatsch, or through a decision in winget-pkgs.
    .PARAMETER Package
        The package list entry.
    .PARAMETER Version
        The pending version. Empty when the package has no matching release.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.IDictionary])]
    param(
        [Parameter(Mandatory)] [string] $StatePath,
        [Parameter(Mandatory)] [object] $Package,
        [Parameter(Mandatory)] [AllowEmptyString()] [string] $Version,
        [int] $RetryAfterDays = 7
    )

    $entry = Get-PackageState -StatePath $StatePath -PackageIdentifier $Package.id
    if ($null -eq $entry -or $entry['hold'] -isnot [System.Collections.IDictionary]) { return }

    $hold = $entry['hold']
    if ($hold['version'] -cne $Version -or $hold['entryHash'] -ne (Get-PackageEntryHash $Package)) { return }

    $heldAt = [datetime]::MinValue
    $dateStyles = [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal
    if (-not [datetime]::TryParse([string] $hold['heldAt'], [cultureinfo]::InvariantCulture, $dateStyles, [ref] $heldAt)) { return }
    if ($heldAt -le [datetime]::UtcNow.AddDays(-$RetryAfterDays)) { return }
    return $hold
}
