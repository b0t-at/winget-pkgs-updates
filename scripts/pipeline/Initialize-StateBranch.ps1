<#
.SYNOPSIS
    Creates the `state` branch from data/ on main. Does nothing when it exists.
.DESCRIPTION
    One-time migration, run by the first update run on main. Delete this script,
    its workflow step and data/ once the branch exists. Needs GH_TOKEN with
    contents: write.
#>
$ErrorActionPreference = 'Stop'
$repositoryRoot = Resolve-Path (Join-Path $PSScriptRoot '..' '..')

function Invoke-Git {
    & git @args
    if ($LASTEXITCODE -ne 0) { throw "git $($args -join ' ') failed." }
}

$remote = Invoke-Git -C $repositoryRoot remote get-url origin
if (Invoke-Git ls-remote --heads $remote state) {
    Write-Host 'The state branch exists.'
    return
}

$staging = Join-Path ([IO.Path]::GetTempPath()) "state-$([guid]::NewGuid())"
$packages = New-Item -ItemType Directory -Path (Join-Path $staging 'packages') -Force

$state = Get-Content (Join-Path $repositoryRoot 'data/package-state.json') -Raw | ConvertFrom-Json -AsHashtable -DateKind String
foreach ($id in $state.Keys) {
    $state[$id].Remove('description') # was never filled
    $state[$id] | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath (Join-Path $packages "$id.json") -Encoding utf8
}
Copy-Item (Join-Path $repositoryRoot 'data/winmatsch-feedback') $staging -Recurse
@'
# Bot state

Written by the update workflows, never by hand. `packages/` holds the
validation history of each package, `winmatsch-feedback/` the upstream verdicts
that WinMatsch reads, and `badges/` the numbers shown in the README on `main`.
'@ | Set-Content (Join-Path $staging 'README.md') -Encoding utf8

Invoke-Git -C $staging init --quiet --initial-branch=state
Invoke-Git -C $staging add --all
Invoke-Git -C $staging -c user.name='github-actions[bot]' -c user.email='41898282+github-actions[bot]@users.noreply.github.com' commit --quiet -m 'Move bot state from main'
if ($env:GITHUB_ACTIONS -eq 'true') { gh auth setup-git }
Invoke-Git -C $staging push --quiet $remote state
Write-Host "Created the state branch with $($state.Count) packages."
