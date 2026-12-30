function New-WingetReleaseNotesYamlBlock {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string] $ReleaseNotes
    )

    $lines = @($ReleaseNotes -split "`r`n|`r|`n")
    if ($lines.Count -eq 0) { $lines = @('') }
    $indented = ($lines | ForEach-Object { "  $_" }) -join "`n"
    return "ReleaseNotes: |-`n$indented"
}

function Set-WingetLocaleManifestReleaseNotes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $Path,
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $ReleaseNotes
    )

    $existing = Get-Content -LiteralPath $Path -Raw -ErrorAction Stop
    $cleaned = [regex]::Replace($existing, '(?ms)^ReleaseNotes:\s*\|[-+]?.*?(?=^\S|\z)', '')
    $cleaned = [regex]::Replace($cleaned, '(?m)^ReleaseNotes:\s*.*(?:\r?\n)?', '')
    $block = New-WingetReleaseNotesYamlBlock -ReleaseNotes $ReleaseNotes

    $manifestTypeIndex = $cleaned.IndexOf("ManifestType:", [System.StringComparison]::Ordinal)
    if ($manifestTypeIndex -ge 0) {
        $updated = $cleaned.Insert($manifestTypeIndex, "$block`n")
    }
    else {
        if (-not $cleaned.EndsWith("`n")) { $cleaned += "`n" }
        $updated = $cleaned + $block + "`n"
    }

    Set-Content -LiteralPath $Path -Value $updated -NoNewline
}

function Set-WingetGeneratedReleaseNotes {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)] [string] $ManifestOutPath,
        [Parameter(Mandatory = $true)] [AllowEmptyString()] [string] $ReleaseNotes,
        [Parameter(Mandatory = $true)] [string] $Generator
    )

    $localFiles = @(Get-ChildItem -Recurse -Path $ManifestOutPath -Filter '*.locale.*.yaml' -File)
    if ($localFiles.Count -eq 0) { return }

    if ($Generator -eq 'WinMatsch') {
        $defaultLocaleFiles = @($localFiles | Where-Object {
                (Get-Content -LiteralPath $_.FullName -Raw -ErrorAction Stop) -match '(?m)^ManifestType:\s*defaultLocale\s*$'
            })
        $target = @($defaultLocaleFiles | Select-Object -First 1)
        if ($target.Count -eq 0) { return }

        $defaultContent = Get-Content -LiteralPath $target[0].FullName -Raw -ErrorAction Stop
        if ($defaultContent -match '(?m)^ReleaseNotes\s*:') {
            Write-Host 'WinMatsch already produced ReleaseNotes in the default locale; leaving locale manifests unchanged.'
            return
        }

        Set-WingetLocaleManifestReleaseNotes -Path $target[0].FullName -ReleaseNotes $ReleaseNotes
        return
    }

    foreach ($file in $localFiles) {
        Set-WingetLocaleManifestReleaseNotes -Path $file.FullName -ReleaseNotes $ReleaseNotes
    }
}

function Update-WingetPackage {
    <#
    .SYNOPSIS
        Generates a winget package manifest for a new version.

    .DESCRIPTION
        Fetches the latest version information and generates the manifest files locally.
        Use Submit-WingetPackage after validation to create the PR.

    .OUTPUTS
        PSCustomObject with properties:
        - Generated: Boolean indicating if manifest was generated
        - ManifestPath: Full path to the generated manifest folder
        - PackageId: The package identifier
        - Version: The package version
        - PrTitle: Suggested PR title
        - Reason: Reason if manifest was not generated (e.g., "VersionExists", "PRExists")
    #>
    param(
        [Parameter(Mandatory = $false)] [string] $WebsiteURL,
        [Parameter(Mandatory = $true)] [string] $WingetPackage,
        [Parameter(Mandatory = $false)][ValidateSet("WinMatsch", "Komac", "WinGetCreate")] [string] $With = "WinMatsch",
        [Parameter(Mandatory = $false)] [string] $latestVersion,
        [Parameter(Mandatory = $false)] [string] $latestVersionURL,
        [Parameter(Mandatory = $false)] [string] $releaseNotes,
        [Parameter(Mandatory = $false)] [string] $GHRepo,
        [Parameter(Mandatory = $false)] [string] $GHURLs,
        [Parameter(Mandatory = $false)] [string] $GHTagPattern,
        [Parameter(Mandatory = $false)][ValidateSet('Tag', 'ReleaseName')] [string] $GHVersionSource = 'Tag',
        [Parameter(Mandatory = $false)] [bool] $GHPreRelease = $false,
        [Parameter(Mandatory = $false)] [string] $WinMatschOverridePack,
        [Parameter(Mandatory = $false)] [bool] $AllowStructuralRewrite = $false,
        [Parameter(Mandatory = $false)] [bool] $AllowArchitectureMigration = $false,
        [Parameter(Mandatory = $false)] [bool] $IgnoreUpstreamVerdict = $false,
        # Added to the installer switches of the generated manifest.
        [Parameter(Mandatory = $false)] [string] $CustomSwitch,
        # Minimum age of the GitHub release (newest asset upload) before it is
        # submitted; blank resolves via WINGET_MIN_RELEASE_AGE_HOURS, else 0 (off).
        [Parameter(Mandatory = $false)] [string] $GHMinReleaseAgeHours,
        [Parameter(Mandatory = $false)]
        [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')]
        [string] $Repository = 'microsoft/winget-pkgs'
    )

    # Initialize result object
    $result = [PSCustomObject]@{
        Generated    = $false
        ManifestPath = $null
        PackageId    = $WingetPackage
        Version      = $null
        PrTitle      = $null
        Reason       = $null
    }

    $generator = $With
    $manifestOutPath = './'

    # Every terminating error below - own throws as well as ones bubbling out of
    # helper functions such as Test-GeneratedInstallerArchitecture - must surface a
    # structured failure payload first, otherwise the workflow's generate-failure
    # marker steps have no details to render. The GeneratorFailed branch writes a
    # richer payload itself and sets $failurePayloadWritten so this trap skips it.
    $failurePayloadWritten = $false
    trap {
        if (-not $failurePayloadWritten) {
            Write-StepOutput ([ordered]@{
                generated = 'false'
                reason    = if ($_.Exception.Data['StepReason']) { $_.Exception.Data['StepReason'] } else { 'UnhandledError' }
                version   = if ($result.Version) { $result.Version } else { $latestVersion }
                generator = $generator
                error     = "$_"
            })
        }
        # Rethrow the original error so the step still fails.
        break
    }

    $gitToken = Test-GitHubToken

    $release = Resolve-PackageRelease `
        -WingetPackage $WingetPackage `
        -Version $latestVersion `
        -VersionUrl $latestVersionURL `
        -ReleaseNotes $releaseNotes `
        -GHRepo $GHRepo `
        -GHURLs $GHURLs `
        -GHTagPattern $GHTagPattern `
        -GHVersionSource $GHVersionSource `
        -GHPreRelease $GHPreRelease `
        -WebsiteURL $WebsiteURL
    if ($null -eq $release) {
        Write-Host 'No version info found'
        $result.Reason = 'NoVersionInfo'
        return $result
    }
    if ($release.GHTag) {
        # A tagPattern that is too loose (e.g. '^v4') would still let a pinned
        # stream pick a foreign line; the resolved version itself is the last check.
        $latestVersion = $release.Version
        Assert-WingetNumericStreamVersion -PackageId $WingetPackage -Version $release.Version -Tag $release.GHTag
    }
    Write-Host $release.Version
    Write-Host $release.URLs
    Write-Host $release.ReleaseNotes

    $installerEntries = @(Get-InstallerUrlEntries -InstallerValues @($release.URLs))
    $installerUrls = @($installerEntries | Select-Object -ExpandProperty InstallerUrl)
    $installerValues = @($installerEntries | Select-Object -ExpandProperty OriginalValue)

    $generator = Select-ManifestGenerator -Requested $With -InstallerEntries $installerEntries
    Assert-ManifestGeneratorOptions -Generator $generator -AllowStructuralRewrite $AllowStructuralRewrite -OverridePack $WinMatschOverridePack
    $overridePackPath = Resolve-WinMatschOverridePack -Path $WinMatschOverridePack

    $result.Version = $release.Version
    $publishedInfo = Test-PackageAndVersionInGithub -wingetPackage $WingetPackage -latestVersion $release.Version -Repository $Repository
    $resolvedVersion = Resolve-ManifestVersion -DetectedVersion $release.Version -PublishedInfo $publishedInfo
    $version = $resolvedVersion.Version
    $result.Version = $resolvedVersion.ReportedVersion
    $result.PrTitle = "Update version: $WingetPackage version $version"

    if (-not $publishedInfo.PackageExists) {
        Write-Host "Package $WingetPackage not yet in winget-pkgs. Skipping manifest generation."
        $result.Reason = 'PackageMissing'
        Write-StepOutput ([ordered]@{ generated = 'false'; reason = $result.Reason })
        return $result
    }

    if (-not $publishedInfo.ShouldGenerate) {
        $notation = if ($result.Version -ne $version) { " as $($result.Version)" }
        Write-Host "Version $version already exists in winget for $WingetPackage$notation"
        $result.Reason = 'VersionExists'
        Write-StepOutput ([ordered]@{ generated = 'false'; reason = $result.Reason })
        return $result
    }

    # A website can show an old version again. GitHub packages are left out,
    # because a repository can still publish releases for an older line.
    $versionFromScript = -not $release.GHTag -and -not ($latestVersion -and $latestVersionURL)
    if ($versionFromScript -and (Test-WingetVersionOlder -Version $version -PublishedVersion $publishedInfo.LatestPublishedVersion)) {
        $detail = "The package script found $version, but $($publishedInfo.LatestPublishedVersion) is already published."
        Write-Host "::warning::Not generating ${WingetPackage}: $detail"
        $result.Reason = 'OlderThanPublished'
        Write-StepOutput ([ordered]@{
            generated = 'false'
            reason    = $result.Reason
            version   = $version
            detail    = $detail
        })
        return $result
    }

    if (Test-ExistingPRs -PackageIdentifier $WingetPackage -Version $version -Repository $Repository) {
        Write-Host "PR already exists for $WingetPackage version $version"
        $result.Reason = 'PRExists'
        Write-StepOutput ([ordered]@{ generated = 'false'; reason = $result.Reason })
        return $result
    }

    $policyHold = Get-WingetPreSubmissionHold `
        -PackageId $WingetPackage `
        -Version $version `
        -InstallerUrls $installerUrls `
        -Repository $Repository `
        -GHRepo $GHRepo `
        -GHTag $release.GHTag `
        -MinReleaseAgeHours $GHMinReleaseAgeHours
    if ($null -ne $policyHold) {
        Write-Host "::notice::Not generating $WingetPackage $version [$($policyHold.Reason)]: $($policyHold.Detail)"
        $result.Reason = $policyHold.Reason
        Write-StepOutput ([ordered]@{
            generated = 'false'
            reason    = $policyHold.Reason
            version   = $version
            detail    = $policyHold.Detail
        })
        return $result
    }

    Write-Host "Downloading $generator and generate manifest for $WingetPackage Version $version"
    $run = switch ($generator) {
        'WinMatsch' {
            $winmatschArgs = Get-WinMatschUpdateArguments `
                -PackageId $WingetPackage `
                -Version $version `
                -InstallerEntries $installerEntries `
                -OutputPath $manifestOutPath `
                -AllowStructuralRewrite $AllowStructuralRewrite `
                -IgnoreUpstreamVerdict $IgnoreUpstreamVerdict `
                -OverridePack $overridePackPath
            Invoke-WinMatschUpdate -Arguments $winmatschArgs
        }
        'Komac' {
            Invoke-KomacUpdate -PackageId $WingetPackage -Version $version -InstallerUrls $installerUrls -OutputPath $manifestOutPath
        }
        'WinGetCreate' {
            if ($release.GHTag -and -not $release.ReleaseNotes) {
                $release.ReleaseNotes = Get-GHReleaseNotes -Repo $GHRepo -Version $release.GHTag
            }
            Invoke-WingetCreateUpdate `
                -PackageId $WingetPackage `
                -Version $version `
                -InstallerValues $installerValues `
                -PrTitle $result.PrTitle `
                -OutputPath $manifestOutPath `
                -Token $gitToken
        }
    }

    if ($run.ExitCode -ne 0) {
        $failure = Resolve-GeneratorFailure -Generator $generator -Run $run
        $result.Reason = $failure.Reason

        # The workflow renders these details in the run summary.
        Write-StepOutput ([ordered]@{
            generated             = 'false'
            reason                = $failure.Reason
            version               = $version
            generator             = $generator
            'generator-exit-code' = $run.ExitCode
            'error-code'          = $failure.ErrorCode
            error                 = $failure.Message
        })

        switch ($failure.Reason) {
            'BlockedByUpstreamVerdict' {
                Write-Warning "$generator blocked $WingetPackage $version on stored upstream verdict feedback: $($failure.Message)"
            }
            'QuestionsRequired' {
                Write-Warning "$generator stopped at a safety question for $WingetPackage ${version}: $($failure.Message) Review the package's matrix entry (URL architecture hints, overridePack, allowStructuralRewrite)."
            }
            default {
                $failurePayloadWritten = $true
                throw "$generator update failed for $WingetPackage $version with exit code $($run.ExitCode). $($failure.Message)"
            }
        }

        # The GitHub runner ends a pwsh step with `exit $LASTEXITCODE`, so the
        # generator's exit code would fail the step although this is a normal stop.
        $global:LASTEXITCODE = 0
        return $result
    }

    Test-GeneratedInstallerArchitecture `
        -PackageIdentifier $WingetPackage `
        -CurrentVersion $version `
        -ManifestOutPath $manifestOutPath `
        -RequestedInstallerValues $installerValues `
        -PreviousVersion $publishedInfo.LatestPublishedVersion `
        -AllowArchitectureMigration $AllowArchitectureMigration

    # If release notes are provided, add them to the manifest without
    # bypassing WinMatsch's own default-locale output.
    if ($release.ReleaseNotes) {
        Write-Host "Adding release notes to the manifest in $manifestOutPath"
        Set-WingetGeneratedReleaseNotes -ManifestOutPath $manifestOutPath -ReleaseNotes $release.ReleaseNotes -Generator $generator
    }

    $fullManifestPath = Get-GeneratedManifestPath -OutputPath $manifestOutPath -PackageId $WingetPackage -Version $version
    if (-not (Test-Path -Path $fullManifestPath)) {
        Write-Warning "Manifest folder not found at expected path: $fullManifestPath"
        $result.Reason = 'ManifestNotGenerated'
        return $result
    }
    if ($CustomSwitch) {
        Set-GeneratedCustomSwitch -ManifestPath $fullManifestPath -CustomSwitch $CustomSwitch
    }

    $result.Generated = $true
    $result.ManifestPath = (Resolve-Path -Path $fullManifestPath).Path
    Write-Host "Manifest generated successfully at: $($result.ManifestPath)" -ForegroundColor Green
    Write-StepOutput ([ordered]@{
        generated       = 'true'
        'manifest-path' = $result.ManifestPath
        version         = $version
    })

    return $result
}
