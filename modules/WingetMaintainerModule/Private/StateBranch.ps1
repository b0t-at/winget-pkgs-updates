function Invoke-StateGit {
    <#
    .SYNOPSIS
        Runs git in the state checkout and throws when it fails.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $StatePath,
        [Parameter(Mandatory)] [string[]] $Arguments,
        [switch] $AllowFailure
    )

    $output = @(& git -C $StatePath @Arguments 2>&1 | ForEach-Object { "$_" }) -join "`n"
    $exitCode = $LASTEXITCODE
    # The runner's step epilogue would report an accepted failure as a failed step.
    $global:LASTEXITCODE = 0
    if ($exitCode -ne 0 -and -not $AllowFailure) {
        throw "git $($Arguments -join ' ') failed with exit code ${exitCode}: $output"
    }
    [PSCustomObject]@{ ExitCode = $exitCode; Output = $output }
}

function Push-StateBranch {
    <#
    .SYNOPSIS
        Commits a change on top of the newest `state` branch and pushes it.
    .DESCRIPTION
        Every attempt starts from the current remote branch and runs Change
        again, so a push that lost a race is repeated without a git merge.
    .PARAMETER Change
        Script block that writes the change into the checkout.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $StatePath,
        [Parameter(Mandatory)] [string] $Message,
        [Parameter(Mandatory)] [scriptblock] $Change,
        [ValidateRange(1, 10)] [int] $MaxPushAttempts = 5
    )

    # This function discards local changes, so it must never run on a code checkout.
    $branch = (Invoke-StateGit $StatePath @('rev-parse', '--abbrev-ref', 'HEAD')).Output.Trim()
    if ($branch -cne 'state') {
        throw "'$StatePath' must be a checkout of the state branch, but it is on '$branch'."
    }

    for ($attempt = 1; $attempt -le $MaxPushAttempts; $attempt++) {
        Invoke-StateGit $StatePath @('fetch', '--no-tags', 'origin', '+refs/heads/state:refs/remotes/origin/state') | Out-Null
        Invoke-StateGit $StatePath @('reset', '--hard', 'origin/state') | Out-Null
        Invoke-StateGit $StatePath @('clean', '-fdq') | Out-Null
        & $Change

        Invoke-StateGit $StatePath @('add', '--all') | Out-Null
        if (-not (Invoke-StateGit $StatePath @('status', '--porcelain')).Output) {
            Write-Host 'The state branch is already up to date.'
            return
        }
        Invoke-StateGit $StatePath @(
            '-c', 'user.name=github-actions[bot]'
            '-c', 'user.email=41898282+github-actions[bot]@users.noreply.github.com'
            'commit', '--quiet', '-m', $Message
        ) | Out-Null

        $push = Invoke-StateGit $StatePath @('push', 'origin', 'HEAD:refs/heads/state') -AllowFailure
        if ($push.ExitCode -eq 0) {
            Write-Host "Pushed to the state branch: $Message"
            return
        }
        if ($push.Output -notmatch 'non-fast-forward|fetch first|\[rejected\]|cannot lock ref') {
            throw "Could not push to the state branch: $($push.Output)"
        }
        Write-Warning "Another run updated the state branch first (attempt $attempt of $MaxPushAttempts)."
        Start-Sleep -Seconds $attempt
    }
    throw "Could not push to the state branch after $MaxPushAttempts attempts: $($push.Output)"
}
