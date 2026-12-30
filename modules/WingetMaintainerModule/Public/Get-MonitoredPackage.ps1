function Get-MonitoredPackage {
    <#
    .SYNOPSIS
        Reads a package list such as github-releases-monitored.yml.
    .DESCRIPTION
        Uses yq, which GitHub's Ubuntu runners include. To install it locally:
        winget install MikeFarah.yq

        A list of URLs is returned as one string, separated by spaces. The
        pipeline passes the entry on in this form, and its fingerprint
        (Get-PackageEntryHash) does not depend on how the file writes the URLs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path
    )

    if (-not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        throw "Package list '$Path' does not exist."
    }
    if (-not (Get-Command yq -ErrorAction Ignore)) {
        throw 'yq is required to read the package lists. Install it with: winget install MikeFarah.yq'
    }

    $json = & yq --input-format yaml --output-format json '.' $Path
    if ($LASTEXITCODE -ne 0) {
        throw "Package list '$Path' is not valid YAML."
    }
    $packages = @($json | ConvertFrom-Json)
    if ($packages.Count -eq 0) {
        throw "Package list '$Path' is empty."
    }
    foreach ($package in $packages | Where-Object { $_.url -is [array] }) {
        $package.url = $package.url -join ' '
    }
    return $packages
}
