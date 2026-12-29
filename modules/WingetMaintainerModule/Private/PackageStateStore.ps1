# File layout of the `state` branch: one JSON file per package, so that two runs
# only ever touch the same file when they process the same package.

function Get-PackageStateFile {
    <#
    .SYNOPSIS
        Returns the path of a package's state file.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)] [string] $StatePath,
        [Parameter(Mandatory)] [string] $PackageIdentifier
    )

    # The identifier becomes a file name, so it must not reach another folder.
    if ($PackageIdentifier -notmatch '^[^\\/:*?"<>|\s]+$') {
        throw "Invalid package identifier '$PackageIdentifier'."
    }
    Join-Path $StatePath 'packages' "$PackageIdentifier.json"
}

function ConvertFrom-StateJson {
    <#
    .SYNOPSIS
        Parses a state file. Timestamps stay strings, so saving does not reformat them.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Json,
        [Parameter(Mandatory)] [string] $Source
    )

    try {
        $entry = $Json | ConvertFrom-Json -AsHashtable -DateKind String -ErrorAction Stop
    }
    catch {
        throw "State file '$Source' is not valid JSON: $($_.Exception.Message)"
    }
    if ($entry -isnot [System.Collections.IDictionary]) {
        throw "State file '$Source' must contain a JSON object."
    }
    return $entry
}

function Write-StateFile {
    <#
    .SYNOPSIS
        Writes a state file. An empty entry deletes the file.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $Path,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.IDictionary] $Entry
    )

    if ($Entry.Count -eq 0) {
        Remove-Item -LiteralPath $Path -Force -ErrorAction Ignore
        return
    }
    New-Item -ItemType Directory -Path (Split-Path -Parent $Path) -Force | Out-Null
    $Entry | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $Path -Encoding utf8
}

function Merge-StateEntry {
    <#
    .SYNOPSIS
        Applies the fields that changed between Base and Local to Remote.
    .DESCRIPTION
        Different jobs own different fields (validation result, openPr,
        configHealth), so merging by field keeps both changes. When both sides
        changed the same field, the local value wins because it is newer.
    #>
    [CmdletBinding()]
    [OutputType([System.Collections.IDictionary])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.IDictionary] $Base,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.IDictionary] $Local,
        [Parameter(Mandatory)] [AllowEmptyCollection()] [System.Collections.IDictionary] $Remote
    )

    $merged = [ordered]@{}
    foreach ($field in @($Remote.Keys) + @($Local.Keys) | Select-Object -Unique) {
        $before = ConvertTo-Json -InputObject $Base[$field] -Depth 10 -Compress
        $after = ConvertTo-Json -InputObject $Local[$field] -Depth 10 -Compress
        $source = if ($before -cne $after) { $Local } else { $Remote }
        if ($source.Contains($field)) {
            $merged[$field] = $source[$field]
        }
    }
    return $merged
}
