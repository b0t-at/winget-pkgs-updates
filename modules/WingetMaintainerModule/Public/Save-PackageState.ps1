function Save-PackageState {
    <#
    .SYNOPSIS
        Commits and pushes the package state changes in a checkout of the `state` branch.
    .DESCRIPTION
        Other runs may have pushed since the checkout. Their changes are kept:
        every changed file is merged field by field with the newest version.
    .PARAMETER StatePath
        Path of the checked-out state branch.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $StatePath,
        [ValidateRange(1, 10)] [int] $MaxPushAttempts = 5
    )

    $status = (Invoke-StateGit $StatePath @('-c', 'core.quotePath=false', 'status', '--porcelain', '--no-renames', '--untracked-files=all')).Output
    $changes = @(foreach ($line in $status -split '\r?\n') {
        if ($line -notmatch '^.. (?<Path>.+\.json)$') { continue }
        $path = $Matches['Path']
        $file = Join-Path $StatePath $path
        $committed = Invoke-StateGit $StatePath @('show', "HEAD:$path") -AllowFailure
        [PSCustomObject]@{
            File  = $file
            Base  = if ($committed.ExitCode -eq 0) { ConvertFrom-StateJson $committed.Output $path } else { @{} }
            Local = if (Test-Path -LiteralPath $file) { ConvertFrom-StateJson (Get-Content -LiteralPath $file -Raw) $path } else { @{} }
        }
    })
    if ($changes.Count -eq 0) {
        Write-Host 'No package state changes to save.'
        return
    }

    Push-StateBranch -StatePath $StatePath -Message "Update package state ($($changes.Count) files)" -MaxPushAttempts $MaxPushAttempts -Change {
        foreach ($change in $changes) {
            $remote = if (Test-Path -LiteralPath $change.File) {
                ConvertFrom-StateJson (Get-Content -LiteralPath $change.File -Raw) $change.File
            }
            else { @{} }
            Write-StateFile -Path $change.File -Entry (Merge-StateEntry -Base $change.Base -Local $change.Local -Remote $remote)
        }
    }
}
