Describe 'SelectPackagesNeedingUpdateScript' {
    It 'passes every regression check' {
        $ErrorActionPreference = 'Stop'
        Set-StrictMode -Version Latest

        # End-to-end tests for scripts/Select-PackagesNeedingUpdate.ps1: the fail-open
        # fallback and the randomized batch cap.

        $repositoryRoot = Split-Path -Parent $PSScriptRoot
        $scriptPath = Join-Path $repositoryRoot 'scripts/Select-PackagesNeedingUpdate.ps1'

        function Invoke-PrecheckScript {
            param(
                [Parameter(Mandatory = $true)]
                [object[]] $Packages,
                [object[]] $ScriptPackages,
                [string] $BatchSize,
                [System.Collections.IDictionary] $PackageState = @{},
                # Overrides the state of Package.Blocked with raw file content.
                [string] $PackageStateContent
            )

            $folder = Join-Path ([System.IO.Path]::GetTempPath()) "precheck-$([guid]::NewGuid().ToString('N'))"
            New-Item -ItemType Directory -Path (Join-Path $folder 'state/packages') -Force | Out-Null
            $outputFile = Join-Path $folder 'output.txt'
            try {
                # JSON is valid YAML, so the lists can be written without a YAML module.
                ConvertTo-Json -InputObject $Packages -Depth 10 | Set-Content (Join-Path $folder 'packages.yml')
                $scriptPackagesFile = ''
                if ($ScriptPackages) {
                    $scriptPackagesFile = Join-Path $folder 'scripts.yml'
                    ConvertTo-Json -InputObject $ScriptPackages -Depth 10 | Set-Content $scriptPackagesFile
                }
                foreach ($id in $PackageState.Keys) {
                    $PackageState[$id] | ConvertTo-Json -Depth 10 | Set-Content (Join-Path $folder "state/packages/$id.json")
                }
                if ($PackageStateContent) {
                    Set-Content (Join-Path $folder 'state/packages/Package.Blocked.json') $PackageStateContent
                }

                # No tokens: the precheck GraphQL call fails, exercising the fail-open path.
                $psi = @(
                    "`$env:WINGET_UPSTREAM_READ_TOKEN = `$null",
                    "`$env:GITHUB_TOKEN = `$null",
                    "`$env:GH_TOKEN = `$null",
                    "`$env:UPDATE_BATCH_SIZE = '$BatchSize'",
                    "`$env:MONITORED_PACKAGES_FILE = '$folder/packages.yml'",
                    "`$env:SCRIPT_PACKAGES_FILE = '$scriptPackagesFile'",
                    "`$env:STATE_PATH = '$folder/state'",
                    "`$env:GITHUB_OUTPUT = '$outputFile'",
                    "& '$scriptPath'"
                ) -join [Environment]::NewLine
                $childOutput = @(& pwsh -NoProfile -Command $psi 2>&1)
                if ($LASTEXITCODE -ne 0) {
                    throw "Precheck script exited with code ${LASTEXITCODE}: $($childOutput -join "`n")"
                }

                $outputContent = Get-Content -LiteralPath $outputFile -Raw
                $includeLine = ($outputContent -split "`r?`n") | Where-Object { $_ -like 'include=*' } | Select-Object -First 1
                $anyLine = ($outputContent -split "`r?`n") | Where-Object { $_ -like 'any=*' } | Select-Object -First 1
                $healthBlockedLine = ($outputContent -split "`r?`n") | Where-Object { $_ -like 'health_blocked_count=*' } | Select-Object -First 1
                if (-not $includeLine -or -not $anyLine -or -not $healthBlockedLine) {
                    throw "GITHUB_OUTPUT is missing include=/any=/health_blocked_count= lines: $outputContent"
                }

                return [PSCustomObject]@{
                    Include            = @(($includeLine.Substring('include='.Length)) | ConvertFrom-Json)
                    Any                = $anyLine.Substring('any='.Length)
                    HealthBlockedCount = [int]$healthBlockedLine.Substring('health_blocked_count='.Length)
                    ChildOutput        = ($childOutput | ForEach-Object { "$_" }) -join "`n"
                    ScriptBadge        = Get-Content (Join-Path $folder 'state/badges/script-packages.json') -Raw | ConvertFrom-Json
                }
            }
            finally {
                Remove-Item -LiteralPath $folder -Recurse -Force -ErrorAction SilentlyContinue
            }
        }

        $failures = @()

        # --- Fallback below the cap keeps every package ---
        $smallList = @(1..5 | ForEach-Object { [PSCustomObject]@{ id = "Package.Small$_"; repo = "owner/repo$_"; url = "https://example.invalid/$_" } })
        $smallResult = Invoke-PrecheckScript -Packages $smallList
        if (@($smallResult.Include).Count -ne 5) {
            $failures += "Fallback below the cap must keep all packages, got $(@($smallResult.Include).Count) of 5."
        }
        if ($smallResult.Any -ne 'true') {
            $failures += "Fallback below the cap must report any=true, got '$($smallResult.Any)'."
        }

        # --- Fallback above the default batch size is limited to 30 random packages ---
        $largeList = @(1..300 | ForEach-Object { [PSCustomObject]@{ id = "Package.Large$_"; repo = "owner/repo$_"; url = "https://example.invalid/$_" } })
        $largeResult = Invoke-PrecheckScript -Packages $largeList
        if (@($largeResult.Include).Count -ne 30) {
            $failures += "Fallback above the cap must select exactly 30 packages, got $(@($largeResult.Include).Count)."
        }
        if ($largeResult.Any -ne 'true') {
            $failures += "Fallback above the cap must report any=true, got '$($largeResult.Any)'."
        }
        $knownIds = @($largeList | ForEach-Object { $_.id })
        $selectedIds = @($largeResult.Include | ForEach-Object { $_.id })
        $unknown = @($selectedIds | Where-Object { $_ -notin $knownIds })
        if ($unknown.Count -gt 0) {
            $failures += "Capped selection contains unknown package ids: $($unknown -join ', ')."
        }
        if (@($selectedIds | Select-Object -Unique).Count -ne 30) {
            $failures += "Capped selection must not contain duplicate packages."
        }

        # --- The batch size is tunable, and never exceeds the 256-job matrix limit ---
        $tunedResult = Invoke-PrecheckScript -Packages $largeList -BatchSize '12'
        if (@($tunedResult.Include).Count -ne 12) {
            $failures += "UPDATE_BATCH_SIZE must override the default, expected 12, got $(@($tunedResult.Include).Count)."
        }

        $overLimitResult = Invoke-PrecheckScript -Packages $largeList -BatchSize '1000'
        if (@($overLimitResult.Include).Count -ne 256) {
            $failures += "UPDATE_BATCH_SIZE above the matrix limit must cap at 256, got $(@($overLimitResult.Include).Count)."
        }

        $invalidResult = Invoke-PrecheckScript -Packages $largeList -BatchSize 'not-a-number'
        if (@($invalidResult.Include).Count -ne 30) {
            $failures += "An invalid UPDATE_BATCH_SIZE must fall back to the default of 30, got $(@($invalidResult.Include).Count)."
        }

        # --- A selection below the batch size keeps every eligible package ---
        $underBatch = @(1..7 | ForEach-Object { [PSCustomObject]@{ id = "Package.Under$_"; repo = "owner/repo$_"; url = "https://example.invalid/$_" } })
        $underResult = Invoke-PrecheckScript -Packages $underBatch
        if (@($underResult.Include).Count -ne 7) {
            $failures += "A list below the batch size must stay intact, got $(@($underResult.Include).Count) of 7."
        }

        # --- Script packages have no precheck: all of them run, on top of the batch ---
        $scriptList = @(1..3 | ForEach-Object { [PSCustomObject]@{ id = "Script.Package$_"; websiteUrl = "https://example.invalid/$_" } })
        $scriptResult = Invoke-PrecheckScript -Packages $largeList -ScriptPackages $scriptList -BatchSize '1000'
        if (@($scriptResult.Include).Count -ne 256 -or @($scriptResult.Include | Where-Object id -Like 'Script.*').Count -ne 3) {
            $failures += "The matrix must hold all script packages and at most 256 jobs, got $(@($scriptResult.Include).Count)."
        }
        if ($scriptResult.ScriptBadge.message -ne '3') {
            $failures += "The badge must show the number of script packages, got '$($scriptResult.ScriptBadge.message)'."
        }

        # --- Definitive Config Health blocks survive GraphQL precheck fallback. ---
        $healthState = @{
            'Package.Blocked' = @{
                configHealth = @{
                    status    = 'AssetMissing'
                    detail    = 'Expected setup.exe is absent.'
                    checkedAt = '2026-08-18T00:00:00Z'
                }
            }
        }
        $healthPackages = @(
            [PSCustomObject]@{ id = 'Package.Blocked'; repo = 'owner/blocked'; url = 'https://example.invalid/blocked' },
            [PSCustomObject]@{ id = 'Package.Healthy'; repo = 'owner/healthy'; url = 'https://example.invalid/healthy' }
        )
        $healthResult = Invoke-PrecheckScript -Packages $healthPackages -PackageState $healthState
        if (@($healthResult.Include).Count -ne 1 -or $healthResult.Include[0].id -ne 'Package.Healthy') {
            $failures += "Config Health block must remain excluded when GraphQL precheck falls back. Child output: $($healthResult.ChildOutput)"
        }
        if ($healthResult.HealthBlockedCount -ne 1) {
            $failures += "Expected one Config Health block in fallback, got $($healthResult.HealthBlockedCount). Child output: $($healthResult.ChildOutput)"
        }
        if ($healthResult.Any -ne 'true') {
            $failures += "Fallback with one healthy package must report any=true, got '$($healthResult.Any)'."
        }

        $allBlockedResult = Invoke-PrecheckScript -Packages @($healthPackages[0]) -PackageState $healthState
        if (@($allBlockedResult.Include).Count -ne 0 -or $allBlockedResult.Any -ne 'false') {
            $failures += 'All Config Health-blocked packages must suppress the generation matrix.'
        }

        # --- A corrupt health cache is loud but does not halt healthy packages. ---
        $corruptStateResult = Invoke-PrecheckScript -Packages $healthPackages -PackageStateContent '{not-json'
        if (@($corruptStateResult.Include).Count -ne 2 -or $corruptStateResult.Any -ne 'true') {
            $failures += 'A corrupt Config Health cache must fall back to processing all packages.'
        }
        if ($corruptStateResult.HealthBlockedCount -ne 0) {
            $failures += "A corrupt Config Health cache must report zero trusted blocks, got $($corruptStateResult.HealthBlockedCount)."
        }

        # --- A missing package file must fail loudly instead of silently doing nothing ---
        $null = & pwsh -NoProfile -Command "`$env:MONITORED_PACKAGES_FILE = 'does-not-exist.yml'; & '$scriptPath'" 2>&1
        if ($LASTEXITCODE -eq 0) {
            $failures += 'A missing MONITORED_PACKAGES_FILE must fail the precheck.'
        }

        if ($failures.Count -gt 0) {
            throw "$($failures.Count) check(s) failed:`n$($failures -join "`n")"
        }

        Write-Host 'All Select-PackagesNeedingUpdate script tests passed.' -ForegroundColor Green
    }
}
