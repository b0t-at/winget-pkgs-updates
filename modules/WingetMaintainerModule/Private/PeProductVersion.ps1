function Get-PeProductVersion {
    <#
    .SYNOPSIS
        Reads the product version from the resources of an .exe file.
    .DESCRIPTION
        For Linux, where .NET returns no version info for native files.
    .OUTPUTS
        An object with the properties of a file's VersionInfo on Windows:
        ProductVersion is the text and ProductVersionRaw the number. Nothing,
        when the file has no version resource.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)] [string] $Path)

    $stream = [System.IO.File]::OpenRead((Resolve-Path -LiteralPath $Path).ProviderPath)
    try {
        $reader = [System.Reflection.PortableExecutable.PEReader]::new($stream)
        $directory = $reader.PEHeaders.PEHeader.ResourceTableDirectory
        if ($directory.Size -eq 0) { return }
        $resources = $reader.GetSectionData($directory.RelativeVirtualAddress).GetContent()
        $bytes = [byte[]]::new([Math]::Min($directory.Size, $resources.Length))
        $resources.CopyTo(0, $bytes, 0, $bytes.Length)
    }
    finally {
        $stream.Dispose()
    }

    # https://learn.microsoft.com/windows/win32/menurc/vs-versioninfo
    # Latin-1 maps each byte to one character, so text positions are byte positions.
    $latin1 = [System.Text.Encoding]::Latin1
    $unicode = [System.Text.Encoding]::Unicode
    $text = $latin1.GetString($bytes)
    $start = $text.IndexOf($latin1.GetString($unicode.GetBytes("VS_VERSION_INFO`0")), [StringComparison]::Ordinal)
    if ($start -lt 2) { return }
    # The block starts with its length, value length and type, two bytes each.
    $end = [Math]::Min($start - 6 + [BitConverter]::ToUInt16($bytes, $start - 6), $bytes.Length)
    $block = $text.Substring($start, $end - $start)

    $raw = $null
    $fixed = $block.IndexOf($latin1.GetString([byte[]](0xBD, 0x04, 0xEF, 0xFE)), [StringComparison]::Ordinal)
    if ($fixed -ge 0) {
        $parts = foreach ($offset in 18, 16, 22, 20) { [BitConverter]::ToUInt16($bytes, $start + $fixed + $offset) }
        $raw = [version]::new($parts[0], $parts[1], $parts[2], $parts[3])
    }

    $version = $null
    $name = $latin1.GetString($unicode.GetBytes("ProductVersion`0"))
    $position = $block.IndexOf($name, [StringComparison]::Ordinal)
    if ($position -ge 0) {
        $value = $unicode.GetString($latin1.GetBytes($block.Substring($position + $name.Length)))
        # Zeros align the value, and one ends it.
        $version = ($value.TrimStart("`0") -split "`0")[0]
    }

    [PSCustomObject]@{ ProductVersion = $version; ProductVersionRaw = $raw }
}
