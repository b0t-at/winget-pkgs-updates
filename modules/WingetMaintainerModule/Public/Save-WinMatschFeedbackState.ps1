function Save-WinMatschFeedbackState {
    <#
    .SYNOPSIS
        Replaces the WinMatsch feedback store on the `state` branch and pushes it.
    .PARAMETER FeedbackSourcePath
        Artifact folder with the new feedback items. Without its
        artifact-ready.txt marker the stored feedback stays unchanged.
    .PARAMETER StatePath
        Path of the checked-out state branch.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [string] $FeedbackSourcePath,
        [Parameter(Mandatory)] [string] $StatePath,
        [ValidateRange(1, 10)] [int] $MaxPushAttempts = 5
    )

    if (-not (Test-Path -LiteralPath (Join-Path $FeedbackSourcePath 'artifact-ready.txt') -PathType Leaf)) {
        Write-Warning "'$FeedbackSourcePath' has no artifact-ready.txt marker; leaving the stored feedback unchanged."
        return
    }

    Push-StateBranch -StatePath $StatePath -Message 'Update WinMatsch feedback' -MaxPushAttempts $MaxPushAttempts -Change {
        $store = New-Item -ItemType Directory -Path (Join-Path $StatePath 'winmatsch-feedback') -Force
        # Lock files are never copied: they only make sense on the machine that wrote them.
        Get-ChildItem -LiteralPath $store.FullName -File | Where-Object Extension -In '.json', '.lock' | Remove-Item -Force
        Get-ChildItem -LiteralPath $FeedbackSourcePath -Filter '*.json' -File | Copy-Item -Destination $store.FullName
    }
}
