# GraphQL access of the update precheck and of Config Health.

function Get-WingetGraphQlFieldValue {
    param(
        [Parameter()] $InputObject,
        [Parameter(Mandatory = $true)] [string] $Name
    )

    if ($null -eq $InputObject) {
        return $null
    }

    if ($InputObject -is [System.Collections.IDictionary]) {
        if ($InputObject.Contains($Name)) {
            return $InputObject[$Name]
        }
        return $null
    }

    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -ne $property) {
        return $property.Value
    }

    return $null
}

function ConvertTo-WingetGraphQlStringLiteral {
    param([Parameter(Mandatory = $true)] [string] $Value)

    return '"' + $Value.Replace('\', '\\').Replace('"', '\"') + '"'
}

function Invoke-WingetPrecheckGraphQlRequest {
    param([Parameter(Mandatory = $true)] [string] $Query)

    $token = Get-WingetGitHubToken
    if ([string]::IsNullOrWhiteSpace($token)) {
        throw 'A GitHub token is required for the update precheck GraphQL queries.'
    }

    $headers = @{
        ('Author' + 'ization') = ('Bearer' + [char]32 + $token)
        'Accept'               = 'application/vnd.github+json'
        'User-Agent'           = 'winget-pkgs-updates'
    }
    $body = @{ query = $Query } | ConvertTo-Json -Depth 4 -Compress

    return Invoke-WithGitHubRateLimitRetry `
        -OperationName 'GitHub GraphQL update precheck' `
        -MaxAttempts 5 `
        -MaxTotalWaitSeconds 240 `
        -RetryTransientServerErrors `
        -ScriptBlock {
            $response = Invoke-RestMethod `
                -Method Post `
                -Uri 'https://api.github.com/graphql' `
                -Headers $headers `
                -Body $body `
                -ContentType 'application/json'

            $graphQlErrors = @()
            $errorsValue = Get-WingetGraphQlFieldValue -InputObject $response -Name 'errors'
            if ($null -ne $errorsValue) {
                $graphQlErrors = @($errorsValue)
            }

            # GraphQL rate limits arrive as HTTP 200 with an errors payload; tag them
            # so the retry helper treats them like REST 429 responses.
            $rateLimitedErrors = @($graphQlErrors | Where-Object { "$(Get-WingetGraphQlFieldValue -InputObject $_ -Name 'type')" -eq 'RATE_LIMITED' })
            if ($rateLimitedErrors.Count -gt 0) {
                $rateLimitMessage = [string](Get-WingetGraphQlFieldValue -InputObject $rateLimitedErrors[0] -Name 'message')
                $rateLimitException = [System.Exception]::new("GitHub GraphQL request failed: $rateLimitMessage")
                $rateLimitException.Data['StatusCode'] = 429
                throw $rateLimitException
            }

            if ($null -eq (Get-WingetGraphQlFieldValue -InputObject $response -Name 'data') -and $graphQlErrors.Count -gt 0) {
                $firstMessage = [string](Get-WingetGraphQlFieldValue -InputObject $graphQlErrors[0] -Name 'message')
                throw "GitHub GraphQL request failed: $firstMessage"
            }

            return $response
        }
}

function Get-WingetPrecheckPackageField {
    param(
        [Parameter(Mandatory = $true)] $Package,
        [Parameter(Mandatory = $true)] [string] $Name
    )

    $value = Get-WingetGraphQlFieldValue -InputObject $Package -Name $Name
    if ($null -eq $value) {
        return ''
    }

    return [string]$value
}

function Get-WingetPrecheckErroredAlias {
    <#
    .SYNOPSIS
        Attributes GraphQL partial errors to the aliased fields of a batch query.

    .DESCRIPTION
        A GraphQL response can be HTTP 200 with an errors array and partially
        null data: per-alias errors carry the failed field's response path
        (e.g. ["p3"] or ["repository", "p3"]). A null aliased object WITH a
        corresponding error entry is a failed lookup, not evidence of absence,
        so callers must not treat it as a skip decision. Returns the batch
        aliases the errors attribute to, plus WholeBatchFailed when the
        response cannot be trusted at all: data is null/absent, or an error
        exists whose path matches none of the expected aliases (fail-open,
        identical handling to a thrown batch).
    #>
    param(
        [Parameter()] $Response,
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [string[]] $ExpectedAliases
    )

    $aliasSet = [System.Collections.Generic.HashSet[string]]::new([string[]]$ExpectedAliases, [System.StringComparer]::Ordinal)
    $errorsValue = Get-WingetGraphQlFieldValue -InputObject $Response -Name 'errors'
    $graphQlErrors = if ($null -eq $errorsValue) { @() } else { @($errorsValue) }

    $erroredAliases = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::Ordinal)
    $hasUnattributableErrors = $false
    foreach ($graphQlError in $graphQlErrors) {
        $pathValue = Get-WingetGraphQlFieldValue -InputObject $graphQlError -Name 'path'
        $pathEntries = if ($null -eq $pathValue) { @() } else { @($pathValue) }
        $matched = $false
        foreach ($pathEntry in $pathEntries) {
            if ($aliasSet.Contains("$pathEntry")) {
                $null = $erroredAliases.Add("$pathEntry")
                $matched = $true
            }
        }
        if (-not $matched) {
            $hasUnattributableErrors = $true
        }
    }

    $data = Get-WingetGraphQlFieldValue -InputObject $Response -Name 'data'

    return [PSCustomObject]@{
        ErroredAliases   = $erroredAliases
        WholeBatchFailed = ($null -eq $data) -or ($graphQlErrors.Count -gt 0 -and $hasUnattributableErrors)
    }
}
