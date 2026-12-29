# Reads manifest documents into one object that the rules in ManifestRules.ps1 and
# PublishedManifestRules.ps1 work on.

function Get-PropertyValue {
    param(
        [Parameter(Mandatory = $true)] [AllowNull()] [object] $Object,
        [Parameter(Mandatory = $true)] [string] $Name
    )

    if ($null -eq $Object) {
        return $null
    }

    if ($Object -is [System.Collections.IDictionary]) {
        if ($Object.Contains($Name)) {
            return $Object[$Name]
        }

        foreach ($key in $Object.Keys) {
            if ([string]::Equals([string]$key, $Name, [System.StringComparison]::OrdinalIgnoreCase)) {
                return $Object[$key]
            }
        }

        return $null
    }

    $property = $Object.PSObject.Properties | Where-Object { $_.Name -ieq $Name } | Select-Object -First 1
    if ($property) {
        return $property.Value
    }

    return $null
}

function Test-HasValue {
    param([AllowNull()] [object] $Value)

    if ($null -eq $Value) {
        return $false
    }

    if ($Value -is [string]) {
        return -not [string]::IsNullOrWhiteSpace($Value)
    }

    if ($Value -is [System.Collections.IDictionary]) {
        return $Value.Count -gt 0
    }

    if ($Value -is [System.Collections.IEnumerable] -and -not ($Value -is [string])) {
        return @($Value).Count -gt 0
    }

    return $true
}

function ConvertTo-Array {
    param([AllowNull()] [object] $Value)

    if ($null -eq $Value) {
        return @()
    }

    if ($Value -is [string]) {
        return @($Value)
    }

    return @($Value)
}

function Get-EffectiveInstallerProperty {
    param(
        [Parameter(Mandatory = $true)] [object] $Installer,
        [Parameter(Mandatory = $true)] [object] $InstallerDocument,
        [Parameter(Mandatory = $true)] [string] $Name
    )

    $entryValue = Get-PropertyValue -Object $Installer -Name $Name
    if (Test-HasValue $entryValue) {
        return $entryValue
    }

    return Get-PropertyValue -Object $InstallerDocument -Name $Name
}

function Test-YamlParseable {
    param(
        [Parameter(Mandatory = $true)] [string] $Content,
        [Parameter(Mandatory = $true)] [string] $SourceName
    )

    try {
        $parsed = $Content | ConvertFrom-Yaml -ErrorAction Stop
        return @{ Success = $true; Data = $parsed; Error = $null; Source = $SourceName }
    }
    catch {
        return @{ Success = $false; Data = $null; Error = $_.Exception.Message; Source = $SourceName }
    }
}

function ConvertTo-ManifestSet {
    param(
        [Parameter(Mandatory = $true)] [object[]] $Documents,
        [Parameter(Mandatory = $true)] [string] $Source
    )

    $packageIdentifiers = [System.Collections.Generic.List[string]]::new()
    $packageVersions = [System.Collections.Generic.List[string]]::new()
    $installerDocument = $null
    $versionDocument = $null
    $defaultLocaleDocument = $null
    $localeDocuments = @()

    foreach ($document in $Documents) {
        $data = $document.Data
        $packageIdentifier = [string](Get-PropertyValue -Object $data -Name 'PackageIdentifier')
        $packageVersion = [string](Get-PropertyValue -Object $data -Name 'PackageVersion')
        $manifestType = [string](Get-PropertyValue -Object $data -Name 'ManifestType')
        $normalizedManifestType = if (Test-HasValue $manifestType) { $manifestType.ToLowerInvariant() } else { '' }
        $hasInstallers = Test-HasValue (Get-PropertyValue -Object $data -Name 'Installers')

        if (Test-HasValue $packageIdentifier) { $packageIdentifiers.Add($packageIdentifier) }
        if (Test-HasValue $packageVersion) { $packageVersions.Add($packageVersion) }
        if ($hasInstallers -and -not $installerDocument) { $installerDocument = $document }

        switch ($normalizedManifestType) {
            'installer' {
                if (-not $installerDocument) { $installerDocument = $document }
            }
            'singleton' {
                if (-not $installerDocument -and $hasInstallers) { $installerDocument = $document }
                if (-not $versionDocument) { $versionDocument = $document }
                if (-not $defaultLocaleDocument) { $defaultLocaleDocument = $document }
            }
            'version' {
                if (-not $versionDocument) { $versionDocument = $document }
            }
            'defaultlocale' {
                if (-not $defaultLocaleDocument) { $defaultLocaleDocument = $document }
            }
            'locale' {
                $localeDocuments += $document
            }
        }
    }

    if (-not $installerDocument) {
        $installerDocument = $Documents | Where-Object {
            Test-HasValue (Get-PropertyValue -Object $_.Data -Name 'Installers')
        } | Select-Object -First 1
    }

    $installerEntries = @()
    if ($installerDocument) {
        $installerEntries = @(ConvertTo-Array (Get-PropertyValue -Object $installerDocument.Data -Name 'Installers'))
    }

    $uniquePackageIdentifiers = @($packageIdentifiers | Sort-Object -Unique)
    $uniquePackageVersions = @($packageVersions | Sort-Object -Unique)

    [PSCustomObject]@{
        Source                  = $Source
        PackageIdentifier       = $uniquePackageIdentifiers | Select-Object -First 1
        PackageIdentifierValues = $uniquePackageIdentifiers
        PackageVersion          = $uniquePackageVersions | Select-Object -First 1
        PackageVersionValues    = $uniquePackageVersions
        InstallerDocument       = if ($installerDocument) { $installerDocument.Data } else { $null }
        InstallerDocumentName   = if ($installerDocument) { $installerDocument.Name } else { $null }
        VersionDocument         = if ($versionDocument) { $versionDocument.Data } else { $null }
        DefaultLocaleDocument   = if ($defaultLocaleDocument) { $defaultLocaleDocument.Data } else { $null }
        LocaleDocuments         = @($localeDocuments | ForEach-Object { $_.Data })
        InstallerEntries        = $installerEntries
        Documents               = @($Documents)
    }
}
