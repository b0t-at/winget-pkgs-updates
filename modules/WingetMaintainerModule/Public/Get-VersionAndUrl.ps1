Function Get-VersionAndUrl {
    param(
        [Parameter(Mandatory = $true)] [string] $wingetPackage,
        [Parameter(Mandatory = $false)] [string] $WebsiteURL
    )

    $scriptPath = ".\scripts\Packages\Update-$($wingetPackage).ps1"

    if (-not (Test-Path -Path $scriptPath)) {
        throw "The script '$scriptPath' does not exist. Run from the repository root and check the package identifier."
    }
    Write-Host "Running $scriptPath"
    $Latest = & $scriptPath -WebsiteURL $WebsiteURL -wingetPackage $wingetPackage

    if($Latest.SilentFail -eq $true) {
        Write-Host "The script for $wingetPackage found no usable version and asked to skip this run."
        return $null
    }

    $Latest = Test-LatestMembers -latestObject $Latest

    Write-Host "Found latest version: $($Latest.Version) with URLs: $($Latest.URLs -join ',')"
    return $Latest
}