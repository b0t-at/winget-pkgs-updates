<#
.SYNOPSIS
    Generates the manifest for one entry of the package lists.
.DESCRIPTION
    PACKAGE holds the entry as JSON. The keys are those of
    github-releases-monitored.yml and script-packages.yml.
#>
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '../modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force

$package = $env:PACKAGE | ConvertFrom-Json -AsHashtable
$parameters = @{ WingetPackage = $package['id'] }

$textKeys = @{
    websiteUrl         = 'WebsiteURL'
    with               = 'With'
    url                = 'GHURLs'
    repo               = 'GHRepo'
    tagPattern         = 'GHTagPattern'
    versionSource      = 'GHVersionSource'
    overridePack       = 'WinMatschOverridePack'
    minReleaseAgeHours = 'GHMinReleaseAgeHours'
    customSwitch       = 'CustomSwitch'
}
foreach ($key in $textKeys.Keys) {
    if ($package[$key]) { $parameters[$textKeys[$key]] = "$($package[$key])" }
}

$switchKeys = @{
    'pre-release'              = 'GHPreRelease'
    allowStructuralRewrite     = 'AllowStructuralRewrite'
    allowArchitectureMigration = 'AllowArchitectureMigration'
    ignoreUpstreamVerdict      = 'IgnoreUpstreamVerdict'
}
foreach ($key in $switchKeys.Keys) {
    # The lists contain both true and "true".
    if ("$($package[$key])" -eq 'true') { $parameters[$switchKeys[$key]] = $true }
}

if ($env:WINGET_PKGS_SUBMISSION_REPOSITORY) {
    $parameters['Repository'] = $env:WINGET_PKGS_SUBMISSION_REPOSITORY
}

$result = Update-WingetPackage @parameters | Select-Object -Last 1
if ($result.Generated) {
    Normalize-WingetManifestLineEndings -ManifestPath $result.ManifestPath
    Export-ManifestToJobSummary -ManifestPath $result.ManifestPath -PackageId $result.PackageId -Version $result.Version
}
