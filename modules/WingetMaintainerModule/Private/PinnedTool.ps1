<#
.SYNOPSIS
    Installs external tools from the versions and SHA-256 hashes in PinnedTools.json.

.DESCRIPTION
    These tools run with GitHub credentials, so a download is only used when it
    matches the committed hash. Update the pins with scripts/Update-PinnedTools.ps1.
#>

function Get-PinnedToolAsset {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Name,

        # Runtime identifier, e.g. win-x64 or linux-arm64.
        [Parameter(Mandatory = $true)]
        [string] $Runtime
    )

    $pinsPath = Join-Path (Split-Path -Parent $PSScriptRoot) 'PinnedTools.json'
    $tool = (Get-Content -LiteralPath $pinsPath -Raw | ConvertFrom-Json -AsHashtable)[$Name]
    if ($null -eq $tool) {
        throw "No pinned version of '$Name' is configured."
    }

    $asset = $tool.assets[$Runtime]
    if ($null -eq $asset) {
        throw "$Name $($tool.version) has no pinned download for $Runtime."
    }

    return [pscustomobject]@{
        Version  = $tool.version
        Url      = $asset.url
        Sha256   = $asset.sha256
        FileName = if ($Runtime -like 'win-*') { "$Name.exe" } else { $Name }
    }
}

function Install-PinnedTool {
    <#
    .SYNOPSIS
        Downloads a pinned tool into the current directory and aliases it globally.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $Name,

        [Parameter(Mandatory = $false)]
        [string] $Runtime = 'win-x64'
    )

    if (Get-Command $Name -ErrorAction SilentlyContinue) {
        Write-Host "$Name is already installed"
        return
    }

    $asset = Get-PinnedToolAsset -Name $Name -Runtime $Runtime
    $localPath = Join-Path (Get-Location) $asset.FileName

    if (-not (Test-Path -LiteralPath $localPath)) {
        Write-Host "Downloading $Name $($asset.Version) from $($asset.Url)"
        Invoke-WebRequest -Uri $asset.Url -OutFile $localPath
    }

    $actualHash = (Get-FileHash -LiteralPath $localPath -Algorithm SHA256).Hash
    if ($actualHash -ne $asset.Sha256) {
        Remove-Item -LiteralPath $localPath -Force
        throw "$Name $($asset.Version) does not match its pinned SHA-256 hash (expected '$($asset.Sha256)', got '$actualHash')."
    }

    if ($Runtime -notlike 'win-*') {
        & chmod +x $localPath
        if ($LASTEXITCODE -ne 0) {
            throw "Failed to mark $Name executable: $localPath"
        }
    }

    New-Alias -Name $Name -Value $localPath -Scope Global
    Write-Host "$Name $($asset.Version) successfully installed"
}
