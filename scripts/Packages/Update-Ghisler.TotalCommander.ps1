$WebsiteURL = "https://www.ghisler.com/download.htm"
$website = Invoke-WebRequest -Uri $WebsiteURL

# parse version from text "Download version 11.58.1 of Total Commander" (two or three parts)
if (($website.Content -replace '\s+', ' ') -notmatch 'Download version (\d+(?:\.\d+)+) of Total Commander') {
    throw "Could not find the Total Commander version on $WebsiteURL"
}
$latestVersion = $matches[1]

$latestVersionUrls = $website.Links.href | Where-Object { $_ -like "*x64.exe" -or $_ -like "*x32.exe" }

return [PSCustomObject]@{
    Version = $latestVersion
    URLs = $latestVersionUrls
}