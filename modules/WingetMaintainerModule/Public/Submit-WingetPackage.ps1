function Submit-WingetPackage {
    <#
    .SYNOPSIS
        Opens a winget-pkgs pull request for a validated manifest.

    .DESCRIPTION
        Repeats the checks that can change between generation and submission,
        then commits the manifest to a new branch in the fork named by
        WINGET_PKGS_FORK_REPO and opens the pull request. It never writes to
        microsoft/winget-pkgs or to the fork's default branch.

    .PARAMETER ManifestPath
        Path to the manifest folder containing the YAML files to submit.

    .PARAMETER PackageId
        The package identifier (e.g., "Microsoft.VSCode").

    .PARAMETER Version
        The package version being submitted.

    .PARAMETER PrTitle
        Pull request title. Defaults to "Update version: <PackageId> version <Version>".

    .PARAMETER Resolves
        GitHub issue number that this PR resolves.

    .PARAMETER Repository
        Pull request target: microsoft/winget-pkgs, or the configured fork for a test.

    .PARAMETER Token
        GitHub token. Defaults to GITHUB_TOKEN, then WINGET_PAT.

    .OUTPUTS
        Hashtable with Success, Error, PrUrl and PrNumber.
    #>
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

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string] $PackageId,

        [Parameter(Mandatory = $true)]
        [ValidateNotNullOrEmpty()]
        [string] $Version,

        [Parameter(Mandatory = $false)]
        [string] $PrTitle = "Update version: $PackageId version $Version",

        [Parameter(Mandatory = $false)]
        [ValidatePattern('^\d+$')]
        [string] $Resolves,

        [Parameter(Mandatory = $false)]
        [string] $Token,

        [Parameter(Mandatory = $false)]
        [ValidatePattern('^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$')]
        [string] $Repository = 'microsoft/winget-pkgs'
    )

    function New-SubmissionFailure {
        param([string] $Message)
        @{ Success = $false; Error = $Message; PrUrl = $null; PrNumber = $null }
    }

    function New-SubmissionSuccess {
        param([string] $PrUrl)
        $number = if ($PrUrl -match '/pull/(?<Number>\d+)$') { $Matches['Number'] }
        @{ Success = $true; Error = $null; PrUrl = $PrUrl; PrNumber = $number }
    }

    if ([string]::IsNullOrWhiteSpace($Token)) {
        $Token = if ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } else { $env:WINGET_PAT }
    }
    if ([string]::IsNullOrWhiteSpace($Token)) {
        return New-SubmissionFailure 'No GitHub token provided. Set GITHUB_TOKEN or WINGET_PAT environment variable.'
    }

    $fullManifestPath = (Resolve-Path -Path $ManifestPath).Path
    Write-Host "Submitting $PackageId $Version from $fullManifestPath to $Repository"

    try {
        # Reject an invalid configuration before contacting GitHub.
        $forkRepository = "$env:WINGET_PKGS_FORK_REPO".Trim()
        if (-not $forkRepository) {
            return New-SubmissionFailure 'WINGET_PKGS_FORK_REPO is required for submissions.'
        }
        Assert-SafeWingetPkgsForkRepository -ForkRepository $forkRepository
        if ($Repository -ine 'microsoft/winget-pkgs' -and $Repository -ine $forkRepository) {
            return New-SubmissionFailure "Submissions can only target microsoft/winget-pkgs or the configured fork '$forkRepository'."
        }

        # The workflow only serializes its own jobs; this check covers everyone else.
        if (Test-ExistingPRs -PackageIdentifier $PackageId -Version $Version -OnlyOpen -Repository $Repository) {
            Write-Host "A matching open PR already exists in $Repository; skipping submission." -ForegroundColor Yellow
            return New-SubmissionSuccess (Get-WingetPkgsPrUrl -PackageId $PackageId -Version $Version -Repository $Repository)
        }

        # Generators can emit mixed line endings, so normalize and check once more.
        Normalize-WingetManifestLineEndings -ManifestPath $fullManifestPath
        $finalValidation = Test-WingetManifestContent -ManifestPath $fullManifestPath -SkipPublishedComparison
        if (-not $finalValidation.Valid) {
            return New-SubmissionFailure "Final submit validation failed after line-ending normalization. $($finalValidation.Errors -join ' ')"
        }
        $submitReadySnapshot = Get-SubmittedManifestSnapshot -ManifestPath $fullManifestPath

        # Publishers occasionally delete or re-cut release assets between
        # generation and submission; a dead InstallerUrl would produce an
        # upstream URL-Validation-Error PR that only a human can clean up.
        # Only definitive HTTP 404/410 block the submission (fail-open otherwise).
        $urlPreflight = Test-WingetInstallerUrlsAlive -ManifestPath $fullManifestPath
        foreach ($urlWarning in $urlPreflight.Warnings) {
            Write-Warning $urlWarning
        }
        if (-not $urlPreflight.Valid) {
            return New-SubmissionFailure "Installer URL preflight failed; the following installer URL(s) no longer exist (HTTP 404/410): $($urlPreflight.DeadUrls -join ', '). The release asset was likely removed after manifest generation."
        }

        $duplicateIdentifier = Find-WingetDuplicateIdentifierByInstallerHash `
            -PackageIdentifier $PackageId `
            -Version $Version `
            -ManifestPath $fullManifestPath
        foreach ($duplicateWarning in @($duplicateIdentifier.Warnings)) {
            Write-Warning $duplicateWarning
        }
        if ($duplicateIdentifier.Duplicate) {
            $source = if ($duplicateIdentifier.MatchingUrl) { " ($($duplicateIdentifier.MatchingUrl))" }
            return New-SubmissionFailure "DuplicateOfOtherIdentifier: Generated installer hash $($duplicateIdentifier.MatchingHash) already appears under $($duplicateIdentifier.MatchingIdentifier) $Version$source. Retire or remap $PackageId instead of submitting a duplicate manifest."
        }

        $submission = Invoke-ForkBranchSubmission `
            -ManifestPath $fullManifestPath `
            -PackageId $PackageId `
            -Version $Version `
            -PrTitle $PrTitle `
            -Token $Token `
            -ForkRepository $forkRepository `
            -TargetRepository $Repository `
            -Resolves $Resolves

        $postSubmitSnapshot = Get-SubmittedManifestSnapshot -ManifestPath $fullManifestPath
        if (($submitReadySnapshot | ConvertTo-Json -Compress -Depth 5) -ne ($postSubmitSnapshot | ConvertTo-Json -Compress -Depth 5)) {
            return New-SubmissionFailure 'Manifest artifacts changed during submission. Treating the submit result as unsafe; inspect the local manifest directory before retrying.'
        }

        if (-not $submission.Created -and -not $submission.DuplicateDetected) {
            return New-SubmissionFailure $submission.Error
        }
        if ($submission.PullRequest) {
            return New-SubmissionSuccess "$($submission.PullRequest.html_url)".Trim()
        }
        return New-SubmissionSuccess (Get-WingetPkgsPrUrl -PackageId $PackageId -Version $Version -Repository $Repository)
    }
    catch {
        Write-Host "ERROR: $($_.Exception.Message)" -ForegroundColor Red
        return New-SubmissionFailure $_.Exception.Message
    }
}
