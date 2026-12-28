<#
.SYNOPSIS
    Checks or updates the tool versions pinned in PinnedTools.json.

.DESCRIPTION
    Without parameters, downloads every pinned asset and compares it with the
    committed SHA-256 hash and the checksum on the publisher's GitHub release.

    With -Tool, pins the given version (default: the latest release) of one tool
    and writes the hashes of its assets, after the same release checksum check.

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

function Get-Release {
    param([string] $Name, [string] $Path)

    $parameters = @{ Uri = "https://api.github.com/repos/$($repositories[$Name])/releases/$Path" }
    if ($env:GITHUB_TOKEN) {
        $parameters.Headers = @{ Authorization = "Bearer $env:GITHUB_TOKEN" }
    }
    return Invoke-RestMethod @parameters
}

function Get-PublishedHash {
    param($Release, [string] $Url)

    $assetName = Split-Path -Leaf $Url
    return "$(($Release.assets | Where-Object name -EQ $assetName).digest)" -replace '^sha256:', ''
}

if (-not $Tool) {
    $mismatches = 0
    foreach ($name in $pins.Keys) {
        $release = Get-Release -Name $name -Path "tags/v$($pins[$name].version)"
        foreach ($runtime in $pins[$name].assets.Keys) {
            $asset = $pins[$name].assets[$runtime]
            $actual = Get-DownloadHash -Url $asset.url
            $published = Get-PublishedHash -Release $release -Url $asset.url
            if ($actual -eq $asset.sha256 -and $actual -eq $published) {
                Write-Host "OK   $name $($pins[$name].version) $runtime"
            }
            else {
                $mismatches++
                Write-Host "FAIL $name $($pins[$name].version) ${runtime}: pinned '$($asset.sha256)', downloaded '$actual', published '$published'"
            }
        }
    }
    if ($mismatches -gt 0) {
        throw "$mismatches pinned tool download(s) do not match."
    }
    return
}

$releasePath = if ($Version) { "tags/v$Version" } else { 'latest' }
$release = Get-Release -Name $Tool -Path $releasePath
$oldVersion = $pins[$Tool].version
$newVersion = $release.tag_name.TrimStart('v')

foreach ($runtime in $pins[$Tool].assets.Keys) {
    $asset = $pins[$Tool].assets[$runtime]
    $asset.url = $asset.url.Replace($oldVersion, $newVersion)
    $asset.sha256 = Get-DownloadHash -Url $asset.url

    $published = Get-PublishedHash -Release $release -Url $asset.url
    if ($published -ne $asset.sha256) {
        throw "$($asset.url) does not match the checksum on the GitHub release ('$published')."
    }
}

$pins[$Tool].version = $newVersion
$pins | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $pinsPath -Encoding utf8
Write-Host "Pinned $Tool $newVersion (was $oldVersion)."
