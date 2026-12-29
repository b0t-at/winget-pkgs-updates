function Set-PackageState {
    <#
    .SYNOPSIS
        Creates or updates a package validation state entry in the state file.

    .DESCRIPTION
        If the same version and manifestHash already exist, increments validationCount and updates state/timestamp.
        If version or manifestHash differ, resets the entry entirely (new manifest supersedes old state).

    .PARAMETER StatePath
        Path of the checked-out state branch.

    .PARAMETER PackageIdentifier
        The winget package identifier (e.g., "MongoDB.Server").

    .PARAMETER Version
        The package version string.

    .PARAMETER ManifestHash
        SHA256 hash of the combined manifest YAML files (the decision fingerprint).

    .PARAMETER InstallerHashes
        Array of all InstallerSha256 values from the installer manifest.

    .PARAMETER State
        Validation state: "VALIDATION_PASSED" or "VALIDATION_FAILED".
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StatePath,

        [Parameter(Mandatory = $true)]
        [string] $PackageIdentifier,

        [Parameter(Mandatory = $true)]
        [string] $Version,

        [Parameter(Mandatory = $true)]
        [string] $ManifestHash,

        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [string[]] $InstallerHashes,

        [Parameter(Mandatory = $true)]
        [ValidateSet('VALIDATION_PASSED', 'VALIDATION_FAILED')]
        [string] $State
    )

    $now = [datetime]::UtcNow.ToString('o')
    $entry = Get-PackageState -StatePath $StatePath -PackageIdentifier $PackageIdentifier
    if ($null -eq $entry) { $entry = [ordered]@{} }

    $isSameManifest = $entry['version'] -eq $Version -and $entry['manifestHash'] -eq $ManifestHash
    if (-not $isSameManifest) {
        # Anything recorded for the previous manifest is outdated.
        $entry = [ordered]@{ version = $Version; manifestHash = $ManifestHash; validationCount = 0 }
    }
    $entry['installerHashes'] = @($InstallerHashes)
    $entry['state'] = $State
    $entry['validationCount'] = [int] $entry['validationCount'] + 1
    $entry['lastUpdated'] = $now

    Write-StateFile -Path (Get-PackageStateFile $StatePath $PackageIdentifier) -Entry $entry
}
