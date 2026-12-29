function Get-PackageEntryHash {
    <#
    .SYNOPSIS
        Returns a short fingerprint of a package list entry.
    .DESCRIPTION
        Any changed, added or removed key gives a new fingerprint. The order of
        the keys does not matter.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)] [object] $Package)

    $fields = [System.Collections.Generic.SortedDictionary[string, object]]::new([System.StringComparer]::Ordinal)
    if ($Package -is [System.Collections.IDictionary]) {
        foreach ($key in $Package.Keys) { $fields[$key] = $Package[$key] }
    }
    else {
        foreach ($property in $Package.PSObject.Properties) { $fields[$property.Name] = $property.Value }
    }
    $json = ConvertTo-Json -InputObject $fields -Depth 10 -Compress
    $hash = [System.Security.Cryptography.SHA256]::HashData([System.Text.Encoding]::UTF8.GetBytes($json))
    return [System.Convert]::ToHexString($hash).Substring(0, 16)
}
