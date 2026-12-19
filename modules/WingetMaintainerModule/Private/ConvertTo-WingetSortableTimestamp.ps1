function ConvertTo-WingetSortableTimestamp {
    <#
    .SYNOPSIS
        Converts a GraphQL timestamp to a sortable DateTimeOffset.

    .DESCRIPTION
        ConvertFrom-Json turns ISO-8601 strings into DateTime values; sorting on
        their string form uses MM/dd/yyyy and breaks across year boundaries.
        Missing or unparsable values sort last.
    #>
    param([Parameter()] $Value)

    if ($Value -is [DateTimeOffset]) { return $Value }
    if ($Value -is [DateTime]) {
        # Treat offset-less values as UTC, like the string branch below.
        if ($Value.Kind -eq [DateTimeKind]::Unspecified) {
            $Value = [DateTime]::SpecifyKind($Value, [DateTimeKind]::Utc)
        }
        return [DateTimeOffset]$Value.ToUniversalTime()
    }

    $parsed = [DateTimeOffset]::MinValue
    $styles = [System.Globalization.DateTimeStyles]::AssumeUniversal
    if ([DateTimeOffset]::TryParse("$Value", [cultureinfo]::InvariantCulture, $styles, [ref] $parsed)) {
        return $parsed
    }
    return [DateTimeOffset]::MinValue
}
