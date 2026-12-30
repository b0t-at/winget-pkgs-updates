# The steps of Update-WingetPackage. They return what they found and leave the
# result object and the step outputs to it.

function Split-InstallerUrlList {
    param([Parameter(Mandatory = $true)] [string] $Value)

    return $Value.Split(',').Trim().Split(' ')
}

function Resolve-PackageRelease {
    # Returns Version, URLs and, where known, ReleaseNotes and GHTag. Returns
    # nothing when a package script asked to skip the run.
    param(
        [Parameter(Mandatory = $true)] [string] $WingetPackage,
        [string] $Version,
        [string] $VersionUrl,
        [string] $ReleaseNotes,
        [string] $GHRepo,
        [string] $GHURLs,
        [string] $GHTagPattern,
        [string] $GHVersionSource,
        [bool] $GHPreRelease,
        [string] $WebsiteURL
    )

    if ($Version -and $VersionUrl) {
        return @{
            Version      = $Version
            URLs         = Split-InstallerUrlList -Value $VersionUrl
            ReleaseNotes = $ReleaseNotes
        }
    }

    if ($GHRepo -and $GHURLs) {
        $tag = Get-LatestGHVersionTag -Repo $GHRepo -TagPattern $GHTagPattern -PackageId $WingetPackage -AllowPrerelease:$GHPreRelease
        [string] $releaseVersion = Get-LatestARPVersion -Repo $GHRepo -Tag $tag -GHURLs $GHURLs -VersionSource $GHVersionSource

        return @{
            Version = $releaseVersion
            URLs    = (Split-InstallerUrlList -Value $GHURLs).Replace('{ARPVERSION}', $releaseVersion).Replace('{TAG}', $tag).Replace('{VERSION}', $releaseVersion)
            GHTag   = $tag
        }
    }

    Write-Host "Getting latest version and URL for $WingetPackage from $WebsiteURL"
    return Get-VersionAndUrl -wingetPackage $WingetPackage -WebsiteURL $WebsiteURL
}

function Select-ManifestGenerator {
    param(
        [Parameter(Mandatory = $true)] [string] $Requested,
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]] $InstallerEntries
    )

    $hasArchitectureHints = @($InstallerEntries | Where-Object { $_.ArchitectureHint }).Count -gt 0
    if ($hasArchitectureHints -and $Requested -eq 'Komac') {
        Write-Warning 'Architecture suffixes detected in installer URLs. Switching from Komac to WinGetCreate so the hints are preserved.'
        return 'WinGetCreate'
    }

    return $Requested
}

function Assert-ManifestGeneratorOptions {
    param(
        [Parameter(Mandatory = $true)] [string] $Generator,
        [bool] $AllowStructuralRewrite,
        [string] $OverridePack
    )

    if ($Generator -eq 'WinMatsch') {
        return
    }
    if ($AllowStructuralRewrite) {
        throw 'AllowStructuralRewrite can only be used with the WinMatsch generator.'
    }
    if (-not [string]::IsNullOrWhiteSpace($OverridePack)) {
        throw 'WinMatschOverridePack can only be used with the WinMatsch generator.'
    }
}

function Resolve-WinMatschOverridePack {
    # Returns the full path, or nothing when no override pack is configured.
    param([string] $Path)

    if ([string]::IsNullOrWhiteSpace($Path)) {
        return
    }
    if ([IO.Path]::IsPathRooted($Path)) {
        throw 'WinMatschOverridePack must be a repository-relative path.'
    }

    $workspaceRoot = if ([string]::IsNullOrWhiteSpace($env:GITHUB_WORKSPACE)) { (Get-Location).Path } else { $env:GITHUB_WORKSPACE }
    $workspaceRoot = [IO.Path]::GetFullPath($workspaceRoot)
    $candidatePath = [IO.Path]::GetFullPath((Join-Path $workspaceRoot $Path))
    $relativePath = [IO.Path]::GetRelativePath($workspaceRoot, $candidatePath)
    if ([IO.Path]::IsPathRooted($relativePath) -or
        $relativePath -eq '..' -or
        $relativePath.StartsWith("..$([IO.Path]::DirectorySeparatorChar)", [StringComparison]::Ordinal)) {
        throw 'WinMatschOverridePack must stay within the repository workspace.'
    }
    if (-not (Test-Path -LiteralPath $candidatePath -PathType Leaf)) {
        throw "WinMatsch override pack not found: $Path"
    }

    return (Resolve-Path -LiteralPath $candidatePath).Path
}

function Resolve-ManifestVersion {
    # Version is the one to generate. ReportedVersion differs from it when
    # winget-pkgs already has the version under another notation.
    param(
        [Parameter(Mandatory = $true)] [string] $DetectedVersion,
        [Parameter(Mandatory = $true)] [pscustomobject] $PublishedInfo
    )

    if ($PublishedInfo.VersionExists -and -not [string]::IsNullOrWhiteSpace($PublishedInfo.PublishedVersion)) {
        return [pscustomobject]@{ Version = $DetectedVersion; ReportedVersion = $PublishedInfo.PublishedVersion }
    }

    $version = $DetectedVersion
    $canonicalVersion = $PublishedInfo.CanonicalVersion
    if (-not [string]::IsNullOrWhiteSpace($canonicalVersion) -and $canonicalVersion -ne $DetectedVersion) {
        Write-Host "Using PackageVersion $canonicalVersion to match winget-pkgs version notation (detected $DetectedVersion)."
        $version = $canonicalVersion
    }

    return [pscustomobject]@{ Version = $version; ReportedVersion = $version }
}

function Get-WinMatschUpdateArguments {
    param(
        [Parameter(Mandatory = $true)] [string] $PackageId,
        [Parameter(Mandatory = $true)] [string] $Version,
        [Parameter(Mandatory = $true)] [AllowEmptyCollection()] [object[]] $InstallerEntries,
        [Parameter(Mandatory = $true)] [string] $OutputPath,
        [bool] $AllowStructuralRewrite,
        [bool] $IgnoreUpstreamVerdict,
        [string] $OverridePack
    )

    # Without --submit, winmatsch stops after writing validated manifests locally (no --dry-run needed)
    'update', $PackageId, '--version', $Version
    Get-WinMatschInstallerUrlArguments -InstallerEntries $InstallerEntries
    if ($AllowStructuralRewrite) { '--allow-structural-rewrite' }
    if ($IgnoreUpstreamVerdict) { '--ignore-upstream-verdict' }
    if ($OverridePack) { '--override-pack', $OverridePack }
    '--output', $OutputPath
}

function Invoke-WinMatschUpdate {
    param([Parameter(Mandatory = $true)] [string[]] $Arguments)

    Install-WinMatsch | Out-Host

    # Only newer builds understand --result-json; older ones reject the flag outright.
    $resultJsonPath = $null
    if (Test-WinMatschSupportsResultJson -Command 'update') {
        $resultJsonPath = New-WinMatschResultJsonPath -Label 'update'
        $Arguments += '--result-json', $resultJsonPath
    }

    # The token is read from GITHUB_TOKEN; arguments are visible to other processes.
    Write-Host "Running: winmatsch $($Arguments -join ' ')"
    & winmatsch @Arguments 2>&1 | Tee-Object -Variable generatorOutput | Out-Host
    $exitCode = $LASTEXITCODE

    $structuredResult = Read-WinMatschResult -Path $resultJsonPath
    if ($resultJsonPath) {
        Remove-Item -LiteralPath $resultJsonPath -Force -ErrorAction SilentlyContinue
    }

    return [pscustomobject]@{ ExitCode = $exitCode; Output = $generatorOutput; Result = $structuredResult }
}

function Invoke-KomacUpdate {
    param(
        [Parameter(Mandatory = $true)] [string] $PackageId,
        [Parameter(Mandatory = $true)] [string] $Version,
        [Parameter(Mandatory = $true)] [string[]] $InstallerUrls,
        [Parameter(Mandatory = $true)] [string] $OutputPath
    )

    Install-Komac | Out-Host

    # --exit writes the manifests to --output and stops before submitting.
    # --dry-run only prints them. --exit needs --skip-pr-check, or Komac asks
    # about an existing pull request; the pipeline checks that itself.
    $komacArgs = @('update', $PackageId, '--version', $Version, '--urls') + $InstallerUrls + @('--exit', '--skip-pr-check', '--output', $OutputPath)
    Write-Host "Running: komac $($komacArgs -join ' ')"
    & komac @komacArgs 2>&1 | Tee-Object -Variable generatorOutput | Out-Host

    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $generatorOutput; Result = $null }
}

function Invoke-WingetCreateUpdate {
    param(
        [Parameter(Mandatory = $true)] [string] $PackageId,
        [Parameter(Mandatory = $true)] [string] $Version,
        [Parameter(Mandatory = $true)] [string[]] $InstallerValues,
        [Parameter(Mandatory = $true)] [string] $PrTitle,
        [Parameter(Mandatory = $true)] [string] $OutputPath,
        [string] $Token
    )

    Install-WingetCreate | Out-Host

    # Always generate locally (no -s flag)
    $env:WINGET_CREATE_GITHUB_TOKEN = $Token
    wingetcreate update $PackageId -v $Version -u $InstallerValues --prtitle $PrTitle -o $OutputPath 2>&1 |
        Tee-Object -Variable generatorOutput | Out-Host

    return [pscustomobject]@{ ExitCode = $LASTEXITCODE; Output = $generatorOutput; Result = $null }
}

function Resolve-GeneratorFailure {
    # Turns a failed generator run into a reason. Only GeneratorFailed is an
    # error; the others are WinMatsch working as designed.
    param(
        [Parameter(Mandatory = $true)] [string] $Generator,
        [Parameter(Mandatory = $true)] [pscustomobject] $Run
    )

    # Prefer the structured result; fall back to scraping the console output.
    $errorCode = $null
    $message = Get-WinMatschResultError -Result $Run.Result
    if ($message) {
        $errorCode = "$($Run.Result.error.code)".Trim()
    }
    else {
        $message = Get-GeneratorFailureMessage -GeneratorOutput $Run.Output
        if ($message -match '^\s*(?<Code>WF_UPSTREAM_VERDICT)\b') {
            $errorCode = $Matches['Code']
        }
    }

    $reason = 'GeneratorFailed'
    if ($Generator -eq 'WinMatsch') {
        if ($errorCode -eq 'WF_UPSTREAM_VERDICT') {
            $reason = 'BlockedByUpstreamVerdict'
        }
        elseif ($Run.ExitCode -eq 4) {
            # WinMatsch stopped at a fail-closed safety question (ARCH_CONFLICT,
            # MAP_REMOVED, ...). A human has to review the package entry, so the
            # workflow lists it in its needs-decision summary.
            $reason = 'QuestionsRequired'
        }
    }

    return [pscustomobject]@{ Reason = $reason; ErrorCode = $errorCode; Message = $message }
}

function Set-GeneratedCustomSwitch {
    # Sets InstallerSwitches.Custom, which winget adds to every installation.
    # Generators copy the switches of the published version, so they cannot add
    # one that a new installer needs.
    param(
        [Parameter(Mandatory = $true)] [string] $ManifestPath,
        [Parameter(Mandatory = $true)] [string] $CustomSwitch
    )

    $file = Get-ChildItem -LiteralPath $ManifestPath -Filter '*.installer.yaml' -File | Select-Object -First 1
    if (-not $file) { throw "No installer manifest found in $ManifestPath." }
    $content = Get-Content -LiteralPath $file.FullName -Raw
    if ($content -match '(?m)^[ -]+InstallerSwitches:') {
        throw 'customSwitch needs switches that are the same for all installers, but the generated manifest has them per installer.'
    }

    $newLine = if ($content.Contains("`r`n")) { "`r`n" } else { "`n" }
    $line = "  Custom: '$($CustomSwitch.Replace("'", "''"))'$newLine"
    $block = [regex]::Match($content, '(?m)^InstallerSwitches:\r?\n(?:  .*\r?\n)+')
    if ($block.Success) {
        $others = $block.Value -replace '(?m)^  Custom:.*\r?\n'
        $content = $content.Remove($block.Index, $block.Length).Insert($block.Index, $others + $line)
    }
    else {
        $installers = [regex]::Match($content, '(?m)^Installers:')
        if (-not $installers.Success) { throw "$($file.Name) has no Installers." }
        $content = $content.Insert($installers.Index, "InstallerSwitches:$newLine$line")
    }
    Set-Content -LiteralPath $file.FullName -Value $content -NoNewline
}

function Get-GeneratedManifestPath {
    param(
        [Parameter(Mandatory = $true)] [string] $OutputPath,
        [Parameter(Mandatory = $true)] [string] $PackageId,
        [Parameter(Mandatory = $true)] [string] $Version
    )

    return Join-Path $OutputPath "$(Get-WingetPackageRelativePath -PackageIdentifier $PackageId)/$Version"
}
