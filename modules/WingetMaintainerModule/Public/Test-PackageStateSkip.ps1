function Test-PackageStateSkip {
    <#
    .SYNOPSIS
        Determines whether a package should be skipped based on its validation history.

    .DESCRIPTION
        Returns $true if the package has the same version and manifestHash with state VALIDATION_FAILED
        and validationCount >= MaxFailures. Returns $false otherwise (new version, different manifest,
        previously passed, or fewer failures than threshold). The hold expires after RetryAfterDays, so
        that failures caused by the runner rather than the package do not block a version forever.

    .PARAMETER StateFilePath
        Path to the package-state.json file.

    .PARAMETER PackageIdentifier
        The winget package identifier.

    .PARAMETER Version
        The package version string.

    .PARAMETER ManifestHash
        SHA256 hash of the combined manifest YAML files.

    .PARAMETER MaxFailures
        Maximum number of failures before skipping. Default is 3.

    .PARAMETER RetryAfterDays
        Days after the last failure when the package is validated again. Default is 7.

    .OUTPUTS
        [bool] $true if the package should be skipped, $false otherwise.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StateFilePath,

        [Parameter(Mandatory = $true)]
        [string] $PackageIdentifier,

        [Parameter(Mandatory = $true)]
        [string] $Version,

        [Parameter(Mandatory = $true)]
        [string] $ManifestHash,

        [Parameter(Mandatory = $false)]
        [int] $MaxFailures = 3,

        [Parameter(Mandatory = $false)]
        [int] $RetryAfterDays = 7
    )

    $entry = Get-PackageState -StateFilePath $StateFilePath -PackageIdentifier $PackageIdentifier

    if ($null -eq $entry) {
        return $false
    }

    if ($entry.version -ne $Version) {
        return $false
    }

    if ($entry.manifestHash -ne $ManifestHash) {
        return $false
    }

    if ($entry.state -ne 'VALIDATION_FAILED') {
        return $false
    }

    if ([int]$entry.validationCount -lt $MaxFailures) {
        return $false
    }

    $lastFailure = [datetime]::MinValue
    $dateStyles = [System.Globalization.DateTimeStyles]::AdjustToUniversal -bor [System.Globalization.DateTimeStyles]::AssumeUniversal
    if (-not [datetime]::TryParse([string] $entry.lastUpdated, [cultureinfo]::InvariantCulture, $dateStyles, [ref] $lastFailure)) {
        return $true
    }

    return $lastFailure -gt [datetime]::UtcNow.AddDays(-$RetryAfterDays)
}
