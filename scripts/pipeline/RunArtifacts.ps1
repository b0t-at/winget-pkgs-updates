function Get-RunArtifact {
    <#
    .SYNOPSIS
        Lists all artifacts of the current workflow run. Needs GH_TOKEN.
    #>
    for ($page = 1; ; $page++) {
        $response = gh api "repos/$env:GITHUB_REPOSITORY/actions/runs/$env:GITHUB_RUN_ID/artifacts?per_page=100&page=$page"
        if ($LASTEXITCODE -ne 0) { throw 'Could not list the artifacts of this run.' }
        $batch = @(($response | ConvertFrom-Json).artifacts)
        $batch
        if ($batch.Count -lt 100) { break }
    }
}
