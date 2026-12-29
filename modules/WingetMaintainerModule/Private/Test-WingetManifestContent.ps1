function Write-ValidationResult {
    param(
        [bool] $Valid,
        [string[]] $Errors,
        [string[]] $Warnings
    )

    [PSCustomObject]@{
        Valid    = $Valid
        Errors   = $Errors
        Warnings = $Warnings
    }
}

function Test-WingetManifestContent {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateScript({
            if (-not (Test-Path -Path $_ -PathType Container)) {
                throw "Manifest path '$_' does not exist or is not a directory."
            }
            return $true
        })]
        [string] $ManifestPath,

        [Parameter(Mandatory = $false)]
        [string] $PublishedPackageRoot,

        [Parameter(Mandatory = $false)]
        [switch] $AllowStructuralRewrite,

        [Parameter(Mandatory = $false)]
        [switch] $SkipPublishedComparison
    )

    Write-Host "=== Winget Manifest Content Validation ===" -ForegroundColor Cyan
    Write-Host "Manifest Path: $ManifestPath" -ForegroundColor Gray
    Write-Host ""

    $errors = @((Test-SubmittedManifestArtifacts -ManifestPath $ManifestPath).Errors)
    $warnings = @()

    if (-not (Get-Module -Name powershell-yaml -ListAvailable)) {
        Write-Host "Installing powershell-yaml module..." -ForegroundColor Yellow
        Install-Module -Name powershell-yaml -Scope CurrentUser -Force -ErrorAction Stop
    }
    Import-Module -Name powershell-yaml -ErrorAction Stop

    Write-Host "--> Locating manifest files..." -ForegroundColor White
    $manifestFiles = @(Get-ChildItem -Path $ManifestPath -Filter '*.yaml' -File | Sort-Object Name)

    if ($manifestFiles.Count -eq 0) {
        $errors += "No YAML files found in manifest folder: $ManifestPath"
        Write-Host "ERROR: No YAML files found" -ForegroundColor Red
        return Write-ValidationResult -Valid $false -Errors $errors -Warnings $warnings
    }

    Write-Host "  Found $($manifestFiles.Count) manifest file(s):" -ForegroundColor Gray
    foreach ($file in $manifestFiles) {
        Write-Host "    - $($file.Name)" -ForegroundColor Gray
    }

    Write-Host ""
    Write-Host "--> Validating YAML syntax..." -ForegroundColor White

    $parsedDocuments = @()
    foreach ($file in $manifestFiles) {
        $content = Get-Content -Path $file.FullName -Raw -ErrorAction Stop
        $parseResult = Test-YamlParseable -Content $content -SourceName $file.FullName

        if ($parseResult.Success) {
            Write-Host "  [OK] $($file.Name)" -ForegroundColor Green
            $parsedDocuments += [PSCustomObject]@{
                Name = $file.Name
                Path = $file.FullName
                Data = $parseResult.Data
            }
        }
        else {
            $errors += "Failed to parse $($file.Name): $($parseResult.Error)"
            Write-Host "  [FAIL] $($file.Name): $($parseResult.Error)" -ForegroundColor Red
        }
    }

    Write-Host ""
    Write-Host "--> Running content validation checks..." -ForegroundColor White

    if ($errors.Count -eq 0) {
        $localManifestSet = ConvertTo-ManifestSet -Documents $parsedDocuments -Source $ManifestPath

        $errors += @(Test-ManifestFileSet -ManifestSet $localManifestSet -Documents $parsedDocuments)
        $errors += @(Test-ManifestCollisions -ManifestSet $localManifestSet)
        $errors += @(Test-ManifestTypeAndLocalePolicy -ManifestSet $localManifestSet)
        $errors += @(Test-InstallerTypeMatchesUrl -ManifestSet $localManifestSet)
        $errors += @(Test-ManifestIdentity -ManifestSet $localManifestSet)
        $errors += @(Test-InstallerEntries -ManifestSet $localManifestSet)

        $warnings += @(Test-OptionalManifests -ManifestSet $localManifestSet)

        if (-not $SkipPublishedComparison -and $errors.Count -eq 0 -and (Test-HasValue $localManifestSet.PackageIdentifier) -and (Test-HasValue $localManifestSet.PackageVersion)) {
            try {
                Write-Host "  Checking published manifest history for $($localManifestSet.PackageIdentifier)..." -ForegroundColor Gray
                $publishedVersionSources = @(Get-PublishedVersionSources -PackageIdentifier $localManifestSet.PackageIdentifier -PublishedPackageRootPath $PublishedPackageRoot)

                if ($publishedVersionSources.Count -eq 0) {
                    $warnings += "Published package path for $($localManifestSet.PackageIdentifier) was not found. Skipping published manifest comparison."
                }
                else {
                    Write-Host "  Found $($publishedVersionSources.Count) published version folder(s) to compare against." -ForegroundColor Gray

                    $publishedManifestSets = @(Read-PublishedManifestSets `
                            -VersionSources $publishedVersionSources `
                            -PackageIdentifier $localManifestSet.PackageIdentifier)

                    $errors += @(Test-VersionNotPublished -CurrentManifestSet $localManifestSet -PublishedManifestSets $publishedManifestSets)
                    $errors += @(Test-InstallerHashNotPublished -CurrentManifestSet $localManifestSet -PublishedManifestSets $publishedManifestSets)

                    $baselinePublishedManifest = Get-BaselineManifestSet -CurrentManifestSet $localManifestSet -PublishedManifestSets $publishedManifestSets
                    if ($baselinePublishedManifest) {
                        if ($AllowStructuralRewrite) {
                            $warnings += "Skipping installer metadata consistency comparison against published version $($baselinePublishedManifest.PackageVersion) because structural rewrite approval was explicitly provided."
                        }
                        else {
                            $errors += @(Test-InstallerMetadataConsistency -CurrentManifestSet $localManifestSet -PreviousManifestSet $baselinePublishedManifest)
                        }

                        $warnings += @(Test-UpstreamDomainChange -CurrentManifestSet $localManifestSet -PreviousManifestSet $baselinePublishedManifest)
                    }
                }
            }
            catch {
                $errors += "Failed to compare against published winget manifests: $($_.Exception.Message)"
            }
        }
    }

    Write-Host ""
    Write-Host "=== Validation Summary ===" -ForegroundColor Cyan

    if ($warnings.Count -gt 0) {
        Write-Host "Warnings ($($warnings.Count)):" -ForegroundColor Yellow
        foreach ($warning in $warnings) {
            Write-Host "  - $warning" -ForegroundColor Yellow
        }
    }

    if ($errors.Count -gt 0) {
        Write-Host "Errors ($($errors.Count)):" -ForegroundColor Red
        foreach ($err in $errors) {
            Write-Host "  - $err" -ForegroundColor Red
        }
        Write-Host ""
        Write-Host "RESULT: FAILED" -ForegroundColor Red
        return Write-ValidationResult -Valid $false -Errors $errors -Warnings $warnings
    }

    Write-Host ""
    Write-Host "RESULT: PASSED" -ForegroundColor Green
    return Write-ValidationResult -Valid $true -Errors $errors -Warnings $warnings
}
