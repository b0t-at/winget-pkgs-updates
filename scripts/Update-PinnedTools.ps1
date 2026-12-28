<#
.SYNOPSIS
    Checks or updates the tool versions pinned in PinnedTools.json.

.DESCRIPTION
    Without parameters, downloads every pinned asset and compares it with the
    committed SHA-256 hash.

    With -Tool, pins the given version (default: the latest release) of one tool
    and writes the hashes of its assets. Hashes are taken from the downloads and
    must match the checksum the publisher lists on the GitHub release.

.EXAMPLE
    ./scripts/Update-PinnedTools.ps1

.EXAMPLE
    ./scripts/Update-PinnedTools.ps1 -Tool winmatsch
#>
[CmdletBinding()]
param(
    [ValidateSet('winmatsch', 'komac', 'wingetcreate')]
    [string] $Tool,

    [string] $Version
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$pinsPath = Join-Path $PSScriptRoot '../modules/WingetMaintainerModule/PinnedTools.json'
$pins = Get-Content -LiteralPath $pinsPath -Raw | ConvertFrom-Json -AsHashtable
$repositories = @{
    winmatsch    = 'b0t-at/winmatsch'
    komac        = 'russellbanks/Komac'
    wingetcreate = 'microsoft/winget-create'
}

function Get-DownloadHash {
    param([string] $Url)

    $file = New-TemporaryFile
    try {
        Invoke-WebRequest -Uri $Url -OutFile $file.FullName
        return (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    }
    finally {
        Remove-Item -LiteralPath $file.FullName -Force
    }
}

if (-not $Tool) {
    $mismatches = 0
    foreach ($name in $pins.Keys) {
        foreach ($runtime in $pins[$name].assets.Keys) {
            $asset = $pins[$name].assets[$runtime]
            $actual = Get-DownloadHash -Url $asset.url
            if ($actual -eq $asset.sha256) {
                Write-Host "OK   $name $($pins[$name].version) $runtime"
            }
            else {
                $mismatches++
                Write-Host "FAIL $name $($pins[$name].version) ${runtime}: pinned '$($asset.sha256)', downloaded '$actual'"
            }
        }
    }
    if ($mismatches -gt 0) {
        throw "$mismatches pinned tool download(s) do not match."
    }
    return
}

$releasePath = if ($Version) { "tags/v$Version" } else { 'latest' }
$requestParameters = @{ Uri = "https://api.github.com/repos/$($repositories[$Tool])/releases/$releasePath" }
if ($env:GITHUB_TOKEN) {
    $requestParameters.Headers = @{ Authorization = "Bearer $env:GITHUB_TOKEN" }
}
$release = Invoke-RestMethod @requestParameters
$oldVersion = $pins[$Tool].version
$newVersion = $release.tag_name.TrimStart('v')

foreach ($runtime in $pins[$Tool].assets.Keys) {
    $asset = $pins[$Tool].assets[$runtime]
    $asset.url = $asset.url.Replace($oldVersion, $newVersion)
    $asset.sha256 = Get-DownloadHash -Url $asset.url

    $assetName = Split-Path -Leaf $asset.url
    $published = ($release.assets | Where-Object name -EQ $assetName).digest
    if ($published -ne "sha256:$($asset.sha256)") {
        throw "$assetName does not match the checksum on the GitHub release ('$published')."
    }
}

$pins[$Tool].version = $newVersion
$pins | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $pinsPath -Encoding utf8
Write-Host "Pinned $Tool $newVersion (was $oldVersion)."
