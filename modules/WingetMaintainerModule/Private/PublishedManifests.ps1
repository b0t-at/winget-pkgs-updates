# Reads the published versions of a package from winget-pkgs or a local folder.

function Get-HttpStatusCode {
    param([Parameter(Mandatory = $true)] [System.Management.Automation.ErrorRecord] $ErrorRecord)

    $response = $ErrorRecord.Exception.Response
    if ($null -eq $response) {
        return $null
    }

    if ($response.PSObject.Properties.Name -contains 'StatusCode') {
        return [int]$response.StatusCode
    }

    if ($response.PSObject.Properties.Name -contains 'Status') {
        return [int]$response.Status
    }

    return $null
}

function Invoke-GitHubApiJson {
    param(
        [Parameter(Mandatory = $true)] [string] $Uri,
        [switch] $AllowNotFound
    )

    try {
        return Invoke-WithGitHubRateLimitRetry -OperationName $Uri -RetryTransientServerErrors -ScriptBlock {
            Invoke-RestMethod -Uri $Uri -Headers (Get-WingetGitHubHeaders) -Method Get -ErrorAction Stop
        }
    }
    catch {
        $statusCode = Get-HttpStatusCode -ErrorRecord $_
        if ($AllowNotFound -and $statusCode -eq 404) {
            return $null
        }
        throw
    }
}

function Invoke-GitHubGraphQl {
    param([Parameter(Mandatory = $true)] [string] $Query)

    $headers = Get-WingetGitHubHeaders
    if (-not $headers.ContainsKey('Authorization')) {
        throw 'GitHub authentication is required to batch published manifest reads.'
    }

    $body = @{ query = $Query } | ConvertTo-Json -Compress
    return Invoke-WithGitHubRateLimitRetry -OperationName 'GitHub GraphQL manifest read' -RetryTransientServerErrors -ScriptBlock {
        $response = Invoke-RestMethod `
            -Uri 'https://api.github.com/graphql' `
            -Headers $headers `
            -Method Post `
            -ContentType 'application/json' `
            -Body $body `
            -ErrorAction Stop

        if ($null -ne $response.PSObject.Properties['errors'] -and @($response.errors).Count -gt 0) {
            $messages = @($response.errors | ForEach-Object { [string]$_.message })
            $isRateLimited = @($response.errors | Where-Object { "$($_.type)" -eq 'RATE_LIMITED' }).Count -gt 0
            $graphQlFailure = [System.Exception]::new("GitHub GraphQL request failed: $($messages -join '; ')")
            if ($isRateLimited) {
                # GraphQL rate limits arrive as HTTP 200 with an errors array;
                # tag the failure so the retry helper treats it as a 429.
                $graphQlFailure.Data['StatusCode'] = 429
            }
            throw $graphQlFailure
        }

        return $response.data
    }
}

function ConvertFrom-GitHubContentResponse {
    param(
        [Parameter(Mandatory = $true)] [pscustomobject] $Response,
        [Parameter(Mandatory = $true)] [string] $SourceName
    )

    if ([string]$Response.encoding -ne 'base64' -or [string]::IsNullOrWhiteSpace([string]$Response.content)) {
        throw "GitHub returned unsupported content for '$SourceName'."
    }

    $encodedContent = ([string]$Response.content) -replace '\s', ''
    return [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encodedContent))
}

function Get-PublishedVersionSources {
    param(
        [Parameter(Mandatory = $true)] [string] $PackageIdentifier,
        [AllowEmptyString()] [string] $PublishedPackageRootPath
    )

    if (-not [string]::IsNullOrWhiteSpace($PublishedPackageRootPath)) {
        return @(Get-ChildItem -Path $PublishedPackageRootPath -Directory | Sort-Object Name | ForEach-Object {
                [PSCustomObject]@{
                    Name = $_.Name
                    Kind = 'Local'
                    Path = $_.FullName
                }
            })
    }

    $packageRelativePath = Get-WingetPackageRelativePath -PackageIdentifier $PackageIdentifier
    $uri = "https://api.github.com/repos/microsoft/winget-pkgs/contents/$packageRelativePath"
    $response = Invoke-GitHubApiJson -Uri $uri -AllowNotFound

    if ($null -eq $response) {
        return @()
    }

    return @($response | Where-Object { $_.type -eq 'dir' } | ForEach-Object {
            [PSCustomObject]@{
                Name   = [string]$_.name
                Kind   = 'GitHub'
                Path   = [string]$_.path
                ApiUrl = [string]$_.url
                PackageIdentifier = $PackageIdentifier
            }
        })
}

function Read-GitHubPublishedManifestSets {
    param(
        [Parameter(Mandatory = $true)] [object[]] $VersionSources,
        [Parameter(Mandatory = $true)] [string] $PackageIdentifier
    )

    $manifestSets = [System.Collections.Generic.List[object]]::new()
    # With 50, GitHub kept answering HTTP 502 for a package with 213 versions.
    $batchSize = 20

    for ($offset = 0; $offset -lt $VersionSources.Count; $offset += $batchSize) {
        $batch = @($VersionSources | Select-Object -Skip $offset -First $batchSize)
        $queryFields = [System.Collections.Generic.List[string]]::new()
        $fieldMappings = [System.Collections.Generic.List[object]]::new()

        for ($batchIndex = 0; $batchIndex -lt $batch.Count; $batchIndex++) {
            $versionSource = $batch[$batchIndex]
            $globalIndex = $offset + $batchIndex
            $installerAlias = "installer$globalIndex"
            $baseAlias = "base$globalIndex"
            $installerPath = "$($versionSource.Path)/$PackageIdentifier.installer.yaml"
            $basePath = "$($versionSource.Path)/$PackageIdentifier.yaml"
            $installerExpression = ConvertTo-Json -InputObject "master:$installerPath" -Compress
            $baseExpression = ConvertTo-Json -InputObject "master:$basePath" -Compress

            $queryFields.Add("      ${installerAlias}: object(expression: $installerExpression) { ... on Blob { text } }")
            $queryFields.Add("      ${baseAlias}: object(expression: $baseExpression) { ... on Blob { text } }")
            $fieldMappings.Add([pscustomobject]@{
                    VersionSource = $versionSource
                    InstallerAlias = $installerAlias
                    InstallerPath = $installerPath
                    BaseAlias = $baseAlias
                    BasePath = $basePath
                })
        }

        $query = @"
query {
  repository(owner: "microsoft", name: "winget-pkgs") {
$($queryFields -join [Environment]::NewLine)
  }
}
"@
        $data = Invoke-GitHubGraphQl -Query $query
        $repositoryData = $data.repository
        if ($null -eq $repositoryData) {
            throw 'GitHub GraphQL did not return microsoft/winget-pkgs.'
        }

        foreach ($mapping in $fieldMappings) {
            $installerBlob = $repositoryData.PSObject.Properties[$mapping.InstallerAlias].Value
            $baseBlob = $repositoryData.PSObject.Properties[$mapping.BaseAlias].Value
            $content = $null
            $path = $null

            if ($null -ne $installerBlob -and -not [string]::IsNullOrWhiteSpace([string]$installerBlob.text)) {
                $content = [string]$installerBlob.text
                $path = $mapping.InstallerPath
            }
            elseif ($null -ne $baseBlob -and -not [string]::IsNullOrWhiteSpace([string]$baseBlob.text)) {
                $content = [string]$baseBlob.text
                $path = $mapping.BasePath
            }
            else {
                continue
            }

            $parseResult = Test-YamlParseable -Content $content -SourceName $path
            if (-not $parseResult.Success) {
                throw "Failed to parse published manifest '$path': $($parseResult.Error)"
            }

            $documents = @([pscustomobject]@{
                    Name = Split-Path -Leaf $path
                    Path = $path
                    Data = $parseResult.Data
                })
            $manifestSets.Add((ConvertTo-ManifestSet -Documents $documents -Source $mapping.VersionSource.Name))
        }
    }

    return $manifestSets.ToArray()
}

function Read-PublishedManifestSet {
    param([Parameter(Mandatory = $true)] [pscustomobject] $VersionSource)

    $documents = @()

    if ($VersionSource.Kind -eq 'Local') {
        $yamlFiles = @(Get-ChildItem -Path $VersionSource.Path -Filter '*.yaml' -File | Sort-Object Name)
        foreach ($yamlFile in $yamlFiles) {
            $content = Get-Content -Path $yamlFile.FullName -Raw -ErrorAction Stop
            $parseResult = Test-YamlParseable -Content $content -SourceName $yamlFile.FullName
            if (-not $parseResult.Success) {
                throw "Failed to parse published manifest '$($yamlFile.FullName)': $($parseResult.Error)"
            }

            $documents += [PSCustomObject]@{
                Name = $yamlFile.Name
                Path = $yamlFile.FullName
                Data = $parseResult.Data
            }
        }
    }
    else {
        $apiUrl = [string]$VersionSource.ApiUrl
        if ([string]::IsNullOrWhiteSpace($apiUrl)) {
            throw "ApiUrl is null or empty for published version source '$($VersionSource.Name)'."
        }
        $packageIdentifier = [string]$VersionSource.PackageIdentifier
        if ([string]::IsNullOrWhiteSpace($packageIdentifier)) {
            throw "PackageIdentifier is null or empty for published version source '$($VersionSource.Name)'."
        }
        $files = Invoke-GitHubApiJson -Uri $apiUrl
        $installerName = "$packageIdentifier.installer.yaml"
        $baseName = "$packageIdentifier.yaml"
        $yamlFiles = @($files | Where-Object { $_.type -eq 'file' -and $_.name -eq $installerName } | Select-Object -First 1)
        if ($yamlFiles.Count -eq 0) {
            $yamlFiles = @($files | Where-Object { $_.type -eq 'file' -and $_.name -eq $baseName } | Select-Object -First 1)
        }
        foreach ($yamlFile in $yamlFiles) {
            $contentUrl = [string]$yamlFile.url
            if ([string]::IsNullOrWhiteSpace($contentUrl)) {
                throw "API URL is null or empty for file '$($yamlFile.name)' in version '$($VersionSource.Name)'."
            }
            $contentResponse = Invoke-GitHubApiJson -Uri $contentUrl
            $content = ConvertFrom-GitHubContentResponse -Response $contentResponse -SourceName $yamlFile.path
            $parseResult = Test-YamlParseable -Content $content -SourceName $yamlFile.path
            if (-not $parseResult.Success) {
                throw "Failed to parse published manifest '$($yamlFile.path)': $($parseResult.Error)"
            }

            $documents += [PSCustomObject]@{
                Name = $yamlFile.name
                Path = $yamlFile.path
                Data = $parseResult.Data
            }
        }
    }

    if ($documents.Count -eq 0) {
        return $null
    }

    return ConvertTo-ManifestSet -Documents $documents -Source $VersionSource.Name
}

function Read-PublishedManifestSets {
    param(
        [Parameter(Mandatory = $true)] [object[]] $VersionSources,
        [Parameter(Mandatory = $true)] [string] $PackageIdentifier
    )

    # GraphQL reads many versions in one request, but needs a token.
    if ($VersionSources[0].Kind -eq 'GitHub' -and (Get-WingetGitHubHeaders).ContainsKey('Authorization')) {
        return Read-GitHubPublishedManifestSets -VersionSources $VersionSources -PackageIdentifier $PackageIdentifier
    }

    foreach ($versionSource in $VersionSources) {
        $manifestSet = Read-PublishedManifestSet -VersionSource $versionSource
        if ($null -ne $manifestSet) {
            $manifestSet
        }
    }
}
