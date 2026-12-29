$WebsiteUrl = "https://docs.konnekt.io/changelog"

$versionParts = $wingetPackage.Split('.')
$PackageName = $versionParts[1]
$ProductName = ($PackageName).Trim().ToLower()
$URLFilter = "$($ProductName)-(X86|X64|Arm64)-(\d+\.\d+\.\d+\.\d+).Msi"

# Download the webpage
$website = Invoke-WebRequest -Uri $WebsiteURL -UseBasicParsing

Add-Type -Path (Join-Path $PSScriptRoot '../../libraries/HtmlAgilityPack/HtmlAgilityPack.dll')
$htmlDocument = New-Object HtmlAgilityPack.HtmlDocument
$htmlDocument.LoadHtml($website.Content)

# Every version has its own h3, for example "2.11 (Published 2025-05-19)" or
# "3.0.0 Public beta (Published 2026-11-30)".
$versionHeadings = @{}
$prereleaseVersions = @()
foreach ($heading in $htmlDocument.DocumentNode.SelectNodes('//h3')) {
    if ($heading.InnerText -notmatch '^\s*(\d+\.\d+)(\.\d+)?') { continue }
    $headingVersion = $Matches[1] + ($Matches[2] ?? '.0')
    $versionHeadings[$headingVersion] = $heading
    if ($heading.InnerText -match '\b(alpha|beta|preview|rc\d*|release candidate)\b') {
        $prereleaseVersions += $headingVersion
    }
}

$installers = @($website.Links | Where-Object { $_.href -match $URLFilter } | ForEach-Object {
        [PSCustomObject]@{ Version = $_.href -replace '.*-(\d+\.\d+\.\d+).*', '$1'; Url = $_.href }
    })
$stableInstallers = @($installers | Where-Object { $_.Version -notin $prereleaseVersions })

if ($installers.Count -gt 0 -and $stableInstallers.Count -eq 0) {
    Write-Host "The changelog only links prereleases: $($prereleaseVersions -join ', ')"
    return [PSCustomObject]@{ SilentFail = $true }
}

$latestVersion = $stableInstallers.Version | Get-STNumericalSorted -Descending | Select-Object -First 1
$latestVersionUrl = ($stableInstallers | Where-Object { $_.Version -eq $latestVersion }).Url

$releaseNotes = ""
if ($latestVersion -and $versionHeadings.ContainsKey($latestVersion)) {
    # A section is a label, such as "Add:" or "Breaking changes:", and a list.
    $content = ""
    $element = $versionHeadings[$latestVersion].NextSibling
    while ($null -ne $element -and $element.Name -ne "h3" -and $element.InnerText -notmatch '^\s*Downloads') {
        $list = $element.NextSibling
        if ($element.Name -ne "ul" -and $null -ne $list -and $list.Name -eq "ul") {
            $content += "* " + $element.InnerText.Trim() + "`n"
            foreach ($listItem in $list.ChildNodes) {
                $content += "  - " + $listItem.InnerText.Trim() + "`n"
            }
        }
        $element = $element.NextSibling
    }

    # Plain text: Update-WingetPackage builds the YAML.
    $releaseNotes = [System.Net.WebUtility]::HtmlDecode($content).Trim()
}
else {
    Write-Host "Version not found in the content."
}

return [PSCustomObject]@{
    Version = $latestVersion
    URLs = $latestVersionUrl
    ReleaseNotes = $releaseNotes
  }
