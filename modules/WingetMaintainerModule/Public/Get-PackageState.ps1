function Get-PackageState {
    <#
    .SYNOPSIS
        Reads the stored state of one package, or of all packages.
    .PARAMETER StatePath
        Path of the checked-out state branch.
    .PARAMETER PackageIdentifier
        Returns only this package's entry, or $null when it has none.
    .OUTPUTS
        One entry, or a dictionary from package identifier to entry.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $StatePath,
        [string] $PackageIdentifier
    )

    if ($PackageIdentifier) {
        $file = Get-PackageStateFile $StatePath $PackageIdentifier
        if (-not (Test-Path -LiteralPath $file -PathType Leaf)) { return $null }
        return ConvertFrom-StateJson (Get-Content -LiteralPath $file -Raw) $file
    }

    $state = @{}
    foreach ($file in Get-ChildItem -Path (Join-Path $StatePath 'packages') -Filter '*.json' -File -ErrorAction Ignore) {
        $state[$file.BaseName] = ConvertFrom-StateJson (Get-Content -LiteralPath $file.FullName -Raw) $file.Name
    }
    return $state
}
