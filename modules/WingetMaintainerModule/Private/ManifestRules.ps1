# Rules for a manifest set on its own. Each one returns its messages, or
# nothing when the manifest is fine.

function Get-ExpectedManifestFileNames {
    param([Parameter(Mandatory = $true)] [pscustomobject] $ManifestSet)

    $packageIdentifier = [string]$ManifestSet.PackageIdentifier
    if (-not (Test-HasValue $packageIdentifier)) {
        return @()
    }

    $singletonDocument = $ManifestSet.Documents | Where-Object {
        [string](Get-PropertyValue -Object $_.Data -Name 'ManifestType') -ieq 'singleton'
    } | Select-Object -First 1
    if ($null -ne $singletonDocument) {
        return @("$packageIdentifier.yaml")
    }

    $expected = [System.Collections.Generic.List[string]]::new()
    $expected.Add("$packageIdentifier.yaml")

    if ($null -ne $ManifestSet.InstallerDocument) {
        $expected.Add("$packageIdentifier.installer.yaml")
    }

    if ($null -ne $ManifestSet.DefaultLocaleDocument) {
        $defaultLocale = [string](Get-PropertyValue -Object $ManifestSet.DefaultLocaleDocument -Name 'PackageLocale')
        if (-not (Test-HasValue $defaultLocale)) {
            $defaultLocale = [string](Get-PropertyValue -Object $ManifestSet.DefaultLocaleDocument -Name 'DefaultLocale')
        }
        if (Test-HasValue $defaultLocale) {
            $expected.Add("$packageIdentifier.locale.$defaultLocale.yaml")
        }
    }

    foreach ($localeDocument in @($ManifestSet.LocaleDocuments)) {
        $packageLocale = [string](Get-PropertyValue -Object $localeDocument -Name 'PackageLocale')
        if (Test-HasValue $packageLocale) {
            $expected.Add("$packageIdentifier.locale.$packageLocale.yaml")
        }
    }

    return @($expected | Sort-Object -Unique)
}

function Test-ManifestFileSet {
    param(
        [Parameter(Mandatory = $true)] [pscustomobject] $ManifestSet,
        [Parameter(Mandatory = $true)] [object[]] $Documents
    )

    $errors = [System.Collections.Generic.List[string]]::new()

    if ($null -eq $ManifestSet.InstallerDocument) {
        $errors.Add('Installer manifest data not found in local manifest set.')
    }

    $actualNames = @($Documents | ForEach-Object { $_.Name } | Sort-Object -Unique)
    $expectedNames = @(Get-ExpectedManifestFileNames -ManifestSet $ManifestSet)

    foreach ($actualName in $actualNames) {
        if ($actualName -notin $expectedNames) {
            $errors.Add("Unexpected manifest file '$actualName' for the submitted manifest set.")
        }
    }

    foreach ($expectedName in $expectedNames) {
        if ($expectedName -notin $actualNames) {
            $errors.Add("Expected manifest file '$expectedName' is missing from the submitted manifest set.")
        }
    }

    return @($errors)
}

function Test-ManifestCollisions {
    param([Parameter(Mandatory = $true)] [pscustomobject] $ManifestSet)

    $errors = [System.Collections.Generic.List[string]]::new()

    $localeKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($localeDocument in @($ManifestSet.LocaleDocuments)) {
        $packageLocale = [string](Get-PropertyValue -Object $localeDocument -Name 'PackageLocale')
        if (-not (Test-HasValue $packageLocale)) {
            continue
        }
        if (-not $localeKeys.Add($packageLocale)) {
            $errors.Add("Duplicate locale manifest detected for PackageLocale '$packageLocale'.")
        }
    }

    $installerKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $installerUrlKeys = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($installer in @($ManifestSet.InstallerEntries)) {
        $architecture = [string](Get-PropertyValue -Object $installer -Name 'Architecture')
        $scope = [string](Get-EffectiveInstallerProperty -Installer $installer -InstallerDocument $ManifestSet.InstallerDocument -Name 'Scope')
        $installerType = [string](Get-EffectiveInstallerProperty -Installer $installer -InstallerDocument $ManifestSet.InstallerDocument -Name 'InstallerType')
        $installerLocale = [string](Get-EffectiveInstallerProperty -Installer $installer -InstallerDocument $ManifestSet.InstallerDocument -Name 'InstallerLocale')
        $installerUrl = [string](Get-PropertyValue -Object $installer -Name 'InstallerUrl')
        $key = "$architecture|$scope|$installerType|$installerLocale"
        if (-not $installerKeys.Add($key)) {
            $errors.Add("Duplicate installer entry detected for Architecture='$architecture', Scope='$scope', InstallerType='$installerType', InstallerLocale='$installerLocale'.")
        }
        if (Test-HasValue $installerUrl) {
            $urlKey = "$installerUrl|$architecture|$scope"
            if (-not $installerUrlKeys.Add($urlKey)) {
                $errors.Add("Duplicate InstallerUrl detected for Architecture='$architecture' and Scope='$scope': $installerUrl")
            }
        }
    }

    return @($errors)
}

function Test-ManifestTypeAndLocalePolicy {
    param([Parameter(Mandatory = $true)] [pscustomobject] $ManifestSet)

    $errors = [System.Collections.Generic.List[string]]::new()

    if ($null -ne $ManifestSet.DefaultLocaleDocument) {
        $defaultLocale = [string](Get-PropertyValue -Object $ManifestSet.DefaultLocaleDocument -Name 'PackageLocale')
        if (-not (Test-HasValue $defaultLocale)) {
            $defaultLocale = [string](Get-PropertyValue -Object $ManifestSet.DefaultLocaleDocument -Name 'DefaultLocale')
        }

        if (Test-HasValue $defaultLocale) {
            foreach ($localeDocument in @($ManifestSet.LocaleDocuments)) {
                $packageLocale = [string](Get-PropertyValue -Object $localeDocument -Name 'PackageLocale')
                if ($packageLocale -ieq $defaultLocale) {
                    $errors.Add("Locale manifest duplicates the default locale '$defaultLocale'; keep that locale only in the defaultLocale manifest.")
                }
            }
        }
    }

    foreach ($document in @($ManifestSet.Documents)) {
        $manifestType = [string](Get-PropertyValue -Object $document.Data -Name 'ManifestType')
        $normalizedManifestType = if (Test-HasValue $manifestType) { $manifestType.ToLowerInvariant() } else { '' }

        switch ($normalizedManifestType) {
            'installer' {
                $expectedName = "$($ManifestSet.PackageIdentifier).installer.yaml"
                if ($document.Name -ine $expectedName) {
                    $errors.Add("Installer manifest must be named '$expectedName', got '$($document.Name)'.")
                }
            }
            'defaultlocale' {
                $packageLocale = [string](Get-PropertyValue -Object $document.Data -Name 'PackageLocale')
                if (-not (Test-HasValue $packageLocale)) {
                    $packageLocale = [string](Get-PropertyValue -Object $document.Data -Name 'DefaultLocale')
                }
                if (Test-HasValue $packageLocale) {
                    $expectedName = "$($ManifestSet.PackageIdentifier).locale.$packageLocale.yaml"
                    if ($document.Name -ine $expectedName) {
                        $errors.Add("DefaultLocale manifest must be named '$expectedName', got '$($document.Name)'.")
                    }
                }
            }
            'locale' {
                $packageLocale = [string](Get-PropertyValue -Object $document.Data -Name 'PackageLocale')
                if (Test-HasValue $packageLocale) {
                    $expectedName = "$($ManifestSet.PackageIdentifier).locale.$packageLocale.yaml"
                    if ($document.Name -ine $expectedName) {
                        $errors.Add("Locale manifest must be named '$expectedName', got '$($document.Name)'.")
                    }
                }
            }
            'singleton' {
                $expectedName = "$($ManifestSet.PackageIdentifier).yaml"
                if ($document.Name -ine $expectedName) {
                    $errors.Add("Singleton manifest must be named '$expectedName', got '$($document.Name)'.")
                }
            }
        }
    }

    return @($errors)
}

function Test-InstallerTypeMatchesUrl {
    param([Parameter(Mandatory = $true)] [pscustomobject] $ManifestSet)

    $errors = [System.Collections.Generic.List[string]]::new()
    $installerDocument = $ManifestSet.InstallerDocument

    foreach ($installer in @($ManifestSet.InstallerEntries)) {
        $installerUrl = [string](Get-PropertyValue -Object $installer -Name 'InstallerUrl')
        $installerType = [string](Get-EffectiveInstallerProperty -Installer $installer -InstallerDocument $installerDocument -Name 'InstallerType')
        $nestedInstallerType = [string](Get-EffectiveInstallerProperty -Installer $installer -InstallerDocument $installerDocument -Name 'NestedInstallerType')
        $nestedInstallerFiles = @(ConvertTo-Array (Get-EffectiveInstallerProperty -Installer $installer -InstallerDocument $installerDocument -Name 'NestedInstallerFiles'))

        if (-not (Test-HasValue $installerUrl) -or -not (Test-HasValue $installerType)) {
            continue
        }

        try {
            $path = ([Uri]$installerUrl).AbsolutePath.ToLowerInvariant()
        }
        catch {
            continue
        }

        switch ($installerType.ToLowerInvariant()) {
            'msi' {
                if (-not $path.EndsWith('.msi')) {
                    $errors.Add("InstallerType 'msi' should use an .msi URL, got '$installerUrl'.")
                }
            }
            'msix' {
                if (-not ($path.EndsWith('.msix') -or $path.EndsWith('.msixbundle'))) {
                    $errors.Add("InstallerType 'msix' should use an .msix or .msixbundle URL, got '$installerUrl'.")
                }
            }
            'appx' {
                if (-not ($path.EndsWith('.appx') -or $path.EndsWith('.appxbundle'))) {
                    $errors.Add("InstallerType 'appx' should use an .appx or .appxbundle URL, got '$installerUrl'.")
                }
            }
            'zip' {
                if (-not $path.EndsWith('.zip')) {
                    $errors.Add("InstallerType 'zip' should use a .zip URL, got '$installerUrl'.")
                }
            }
            'portable' {
                if ($path.EndsWith('.msi') -or $path.EndsWith('.msix') -or $path.EndsWith('.msixbundle')) {
                    $errors.Add("InstallerType 'portable' should not point to MSI/MSIX payloads, got '$installerUrl'.")
                }
            }
        }

        if ((Test-HasValue $nestedInstallerType) -and -not ($path.EndsWith('.zip') -or $path.EndsWith('.exe'))) {
            $errors.Add("NestedInstallerType '$nestedInstallerType' requires an archive-like installer URL, got '$installerUrl'.")
        }
        if ((Test-HasValue $nestedInstallerType) -xor ($nestedInstallerFiles.Count -gt 0)) {
            $errors.Add("Nested installer metadata must provide both NestedInstallerType and NestedInstallerFiles together for '$installerUrl'.")
        }
    }

    return @($errors)
}

function Test-ManifestIdentity {
    param([Parameter(Mandatory = $true)] [pscustomobject] $ManifestSet)

    foreach ($propertyName in 'PackageIdentifier', 'PackageVersion') {
        $values = @($ManifestSet."${propertyName}Values")
        if ($values.Count -eq 0) {
            "$propertyName is missing from the manifest set."
        }
        elseif ($values.Count -gt 1) {
            "$propertyName is inconsistent across manifest files: $($values -join ', ')"
        }
    }
}

function Test-OptionalManifests {
    # Returns warnings, because these files may be missing.
    param([Parameter(Mandatory = $true)] [pscustomobject] $ManifestSet)

    if ($null -eq $ManifestSet.VersionDocument) {
        'Version manifest not found (single-file manifests are allowed).'
    }

    if ($null -eq $ManifestSet.DefaultLocaleDocument -and $ManifestSet.LocaleDocuments.Count -eq 0) {
        'No locale manifest was found (single-file manifests are allowed).'
    }
}

function Test-InstallerEntries {
    param([Parameter(Mandatory = $true)] [pscustomobject] $ManifestSet)

    if ($ManifestSet.InstallerEntries.Count -eq 0) {
        return 'No Installers entries were found in the manifest set.'
    }

    foreach ($installer in $ManifestSet.InstallerEntries) {
        $installerHash = [string](Get-PropertyValue -Object $installer -Name 'InstallerSha256')
        $architecture = [string](Get-PropertyValue -Object $installer -Name 'Architecture')
        $label = if (Test-HasValue $architecture) { $architecture } else { 'unknown architecture' }

        if (-not (Test-HasValue (Get-PropertyValue -Object $installer -Name 'InstallerUrl'))) {
            "InstallerUrl is missing for $label."
        }

        if (-not (Test-HasValue $installerHash)) {
            "InstallerSha256 is missing for $label."
        }
        elseif ($installerHash -notmatch '^[A-Fa-f0-9]{64}$') {
            "InstallerSha256 '$installerHash' for $label is not a valid 64-character SHA256 hash."
        }
    }
}
