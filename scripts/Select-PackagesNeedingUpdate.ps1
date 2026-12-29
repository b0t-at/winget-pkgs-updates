# Decides which packages the update workflow processes in this run, and writes
# them as the `include` list of the generation matrix.
#
# Environment:
#   MONITORED_PACKAGES_FILE  Packages with GitHub releases. Only those with an
#                            unpublished release are included (batched GraphQL).
#   SCRIPT_PACKAGES_FILE     Packages with an update script (optional). They
#                            have no cheap check, so every run includes them.
#   STATE_PATH               Checkout of the state branch. Default: ./.state
#   UPDATE_BATCH_SIZE        Limit for GitHub packages per run. Default: 30
#
# Fail-open: if the precheck itself fails, all packages are candidates, so that
# a broken precheck can never suppress real updates.
$ErrorActionPreference = 'Stop'

Import-Module (Join-Path $PSScriptRoot '..' 'modules' 'WingetMaintainerModule' 'WingetMaintainerModule.psd1') -Force

$packages = @(Get-MonitoredPackage -Path $env:MONITORED_PACKAGES_FILE)
$scriptPackages = @(if ($env:SCRIPT_PACKAGES_FILE) { Get-MonitoredPackage -Path $env:SCRIPT_PACKAGES_FILE })
$statePath = if ($env:STATE_PATH) { $env:STATE_PATH } else { './.state' }

# Health blocks are a safety control, but a corrupt cache must not take down
# every healthy package. The final installer URL preflight still blocks
# definitive dead URLs when this cache cannot be read.
try {
    $configHealthBlocks = Get-PackageStateConfigHealthBlocks -StatePath $statePath
}
catch {
    Write-Warning "Could not load Config Health blocks from '$statePath': $($_.Exception.Message). Continuing without cached blocks; final installer URL preflight remains active."
    $configHealthBlocks = @{}
}

function New-ConfigHealthSkippedEntry {
    param(
        [Parameter(Mandatory = $true)] $Package,
        [Parameter(Mandatory = $true)] [System.Collections.IDictionary] $Health
    )

    return [PSCustomObject]@{
        Package      = $Package
        Reason       = 'ConfigHealthBlocked'
        HealthStatus = [string]$Health['status']
        Detail       = [string]$Health['detail']
        CheckedAt    = [string]$Health['checkedAt']
    }
}

$include = $packages
$skipped = @()

try {
    $result = Select-GitHubPackagesNeedingUpdate `
        -Packages $packages `
        -StatePath $statePath `
        -ConfigHealthBlocks $configHealthBlocks
    $include = @(foreach ($entry in $result.Include) {
        $package = $entry.Package
        if ($entry.PSObject.Properties['Version']) {
            # If the package stops for a known reason, Save-GenerationHold.ps1
            # stores these values, so that the next runs can recognize the case.
            $precheck = [ordered]@{ version = [string]$entry.Version; entryHash = Get-PackageEntryHash $package }
            $package = $package | Select-Object -Property *, @{ Name = 'precheck'; Expression = { $precheck } }
        }
        $package
    })
    $skipped = @($result.Skipped)

    $skippedGroups = @($skipped | Group-Object -Property Reason)
    foreach ($group in $skippedGroups) {
        Write-Host "Skipping $($group.Count) package(s) [$($group.Name)]: $(@($group.Group | ForEach-Object { $_.Package.id }) -join ', ')"
    }

    $includeGroups = @($result.Include | Group-Object -Property Reason)
    foreach ($group in $includeGroups) {
        Write-Host "Including $($group.Count) package(s) [$($group.Name)]: $(@($group.Group | ForEach-Object { $_.Package.id }) -join ', ')"
    }
}
catch {
    Write-Warning "Update precheck failed: $($_.Exception.Message). Falling back to all packages except known Config Health blocks."
    $fallbackInclude = [System.Collections.Generic.List[object]]::new()
    $fallbackSkipped = [System.Collections.Generic.List[object]]::new()
    foreach ($package in $packages) {
        $packageId = [string]$package.id
        if ($configHealthBlocks.Contains($packageId)) {
            $fallbackSkipped.Add((New-ConfigHealthSkippedEntry -Package $package -Health $configHealthBlocks[$packageId]))
            continue
        }
        $fallbackInclude.Add($package)
    }
    $include = @($fallbackInclude)
    $skipped = @($fallbackSkipped)
}

$healthBlocked = @($skipped | Where-Object { $_.Reason -eq 'ConfigHealthBlocked' })
if ($healthBlocked.Count -gt 0) {
    Write-Warning "Config Health blocked $($healthBlocked.Count) package(s) with known stale GitHub release assets."
    $summary = @(
        '## Config Health submission gate'
        ''
        "Blocked **$($healthBlocked.Count)** package(s) with a definitive stale GitHub release asset:"
        ''
        '| Package | Status | Detail | Checked UTC |'
        '| --- | --- | --- | --- |'
    )
    foreach ($entry in ($healthBlocked | Sort-Object { $_.Package.id })) {
        $detail = ("$($entry.Detail)" -replace '\s*[\r\n]+\s*', ' ').Replace('|', '\|')
        $summary += "| $($entry.Package.id) | ``$($entry.HealthStatus)`` | $detail | $($entry.CheckedAt) |"
    }
    $summaryText = $summary -join "`n"
    Write-Host $summaryText
    if (-not [string]::IsNullOrWhiteSpace($env:GITHUB_STEP_SUMMARY)) {
        $summaryText | Out-File -FilePath $env:GITHUB_STEP_SUMMARY -Append
    }
}

# Held packages do not run, so their earlier results would otherwise be invisible.
$held = @($skipped | Where-Object { $_.Reason -eq 'Held' } | Sort-Object HoldReason, { $_.Package.id })
if ($held.Count -gt 0 -and $env:GITHUB_STEP_SUMMARY) {
    $summary = @(
        "## Held packages ($($held.Count))"
        ''
        'The last attempt at this version stopped for a known reason. Each package is tried again after 7 days, for a new version, or when its entry in the package list changes.'
        ''
        '| Package | Version | Reason | Detail | Since (UTC) |'
        '| --- | --- | --- | --- | --- |'
    )
    foreach ($entry in $held) {
        $cells = $entry.Package.id, $entry.Version, $entry.HoldReason, $entry.Detail, $entry.HeldAt | ForEach-Object {
            $text = ("$_" -replace '\s*[\r\n]+\s*', ' ').Replace('|', '\|')
            if ($text) { $text } else { '-' }
        }
        $summary += "| $($cells -join ' | ') |"
    }
    $summary -join "`n" | Out-File -FilePath $env:GITHUB_STEP_SUMMARY -Append
}

# GitHub rejects matrices with more than 256 jobs, and a scheduled run should stay
# short. The pick is random, so that consecutive runs rotate through all packages
# instead of starving the end of the alphabet.
$maxBatchSize = 256 - $scriptPackages.Count
$defaultBatchSize = 30
$batchSize = $defaultBatchSize

if (-not [string]::IsNullOrWhiteSpace($env:UPDATE_BATCH_SIZE)) {
    $parsedBatchSize = 0
    if ([int]::TryParse($env:UPDATE_BATCH_SIZE.Trim(), [ref] $parsedBatchSize) -and $parsedBatchSize -gt 0) {
        $batchSize = $parsedBatchSize
    }
    else {
        Write-Warning "UPDATE_BATCH_SIZE '$($env:UPDATE_BATCH_SIZE)' is not a positive integer; using the default of $defaultBatchSize."
    }
}

if ($batchSize -gt $maxBatchSize) {
    Write-Warning "UPDATE_BATCH_SIZE $batchSize exceeds the matrix limit; capping at $maxBatchSize."
    $batchSize = $maxBatchSize
}

if (@($include).Count -gt $batchSize) {
    $deferredCount = @($include).Count - $batchSize
    Write-Warning "Include list ($(@($include).Count)) exceeds the batch size of $batchSize. Randomly selecting $batchSize package(s); $deferredCount deferred to the next scheduled run."
    $include = @($include | Get-Random -Count $batchSize)
}

Write-Host "Selected $(@($include).Count) of $($packages.Count) GitHub packages and all $($scriptPackages.Count) script packages."
$include = @($include) + $scriptPackages

Write-StepOutput @{
    include              = ConvertTo-Json -InputObject $include -Depth 10 -Compress
    any                  = "$($include.Count -gt 0)".ToLower()
    health_blocked_count = $healthBlocked.Count
}

# shields.io reads these files for the badges in the README.
$badges = @{
    'github-packages.json' = [ordered]@{ schemaVersion = 1; label = 'GitHub packages'; message = "$($packages.Count)"; color = 'blue' }
    'script-packages.json' = [ordered]@{ schemaVersion = 1; label = 'Script packages'; message = "$($scriptPackages.Count)"; color = 'green' }
}
$badgesPath = New-Item -ItemType Directory -Path (Join-Path $statePath 'badges') -Force
foreach ($name in $badges.Keys) {
    $badges[$name] | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $badgesPath $name) -Encoding utf8
}
