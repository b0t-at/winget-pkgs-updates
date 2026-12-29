Describe 'WingetUpstreamPrPolicy' {
    It 'passes every regression check' {
        $ErrorActionPreference = 'Stop'
        Set-StrictMode -Version Latest

        $repositoryRoot = Split-Path -Parent $PSScriptRoot
        $module = Import-Module (Join-Path $repositoryRoot 'modules/WingetMaintainerModule/WingetMaintainerModule.psd1') -Force -PassThru -WarningAction SilentlyContinue

        function Assert-True {
            param([bool] $Condition, [string] $Message)
            if (-not $Condition) { throw $Message }
        }

        $now = [datetime]::new(2026, 9, 3, 12, 0, 0, [DateTimeKind]::Utc)

        # ---------------------------------------------------------------------------
        Write-Host 'TEST: waived validation label holds minor and patch supersession for 30 days'
        $waivedPr = [PSCustomObject]@{
            number     = 429889
            title      = 'Update version: caomengxuan666.WinuxCmd version 1.0.3'
            labels     = @('Azure-Pipeline-Passed', 'Validation-No-Executables', 'Waived-Validation-No-Executables')
            created_at = $now.AddDays(-10).ToString('o')
            html_url   = 'https://github.com/microsoft/winget-pkgs/pull/429889'
        }
        $waivedHold = & $module { param($items, $now) Find-WingetPkgsWaivedValidationHold -PackageIdentifier 'caomengxuan666.WinuxCmd' -Version '1.1.0' -BotLogin 'damn-good-b0t' -Now $now -SearchInvoker { $items } } @($waivedPr) $now
        Assert-True ($null -ne $waivedHold -and $waivedHold.Number -eq 429889 -and $waivedHold.Reason -match 'Waived-Validation-No-Executables') "Expected waived PR to hold a minor release, got: $($waivedHold | ConvertTo-Json -Compress)"

        Write-Host 'TEST: waived validation hold expires after 30 days'
        $oldWaivedPr = $waivedPr.PSObject.Copy(); $oldWaivedPr.created_at = $now.AddDays(-31).ToString('o')
        $waivedHold = & $module { param($items, $now) Find-WingetPkgsWaivedValidationHold -PackageIdentifier 'caomengxuan666.WinuxCmd' -Version '1.1.0' -BotLogin 'damn-good-b0t' -Now $now -SearchInvoker { $items } } @($oldWaivedPr) $now
        Assert-True ($null -eq $waivedHold) "31-day-old waived PR must not hold: $($waivedHold | ConvertTo-Json -Compress)"

        # ---------------------------------------------------------------------------
        Write-Host 'TEST: failure memory blocks a closed unmerged PR with a blocking label'
        $closedBlocked = [PSCustomObject]@{
            number       = 426592
            title        = 'Update version: yhay81.sqrail version 0.3.4'
            state        = 'closed'
            labels       = @([PSCustomObject]@{ name = 'URL-Validation-Error' }, [PSCustomObject]@{ name = 'Needs-Author-Feedback' })
            pull_request = [PSCustomObject]@{ merged_at = $null }
            html_url     = 'https://github.com/microsoft/winget-pkgs/pull/426592'
        }
        $blocked = & $module { param($items) Find-WingetPkgsBlockedBotPr -PackageIdentifier 'yhay81.sqrail' -Version '0.3.4' -BotLogin 'damn-good-b0t' -SearchInvoker { $items } } @($closedBlocked)
        Assert-True ($null -ne $blocked -and $blocked.Number -eq 426592) "Expected the closed URL-Validation-Error PR to block, got: $($blocked | ConvertTo-Json -Compress)"
        Assert-True (@($blocked.Labels) -contains 'URL-Validation-Error' -and @($blocked.Labels) -notcontains 'Needs-Author-Feedback') 'Only blocking labels must be reported.'

        Write-Host 'TEST: merged PR never blocks'
        $merged = $closedBlocked.PSObject.Copy(); $merged.pull_request = [PSCustomObject]@{ merged_at = '2026-08-30T00:00:00Z' }
        $blocked = & $module { param($items) Find-WingetPkgsBlockedBotPr -PackageIdentifier 'yhay81.sqrail' -Version '0.3.4' -BotLogin 'damn-good-b0t' -SearchInvoker { $items } } @($merged)
        Assert-True ($null -eq $blocked) 'Merged PR must not block.'

        Write-Host 'TEST: closed PR without blocking labels does not block'
        $closedPlain = $closedBlocked.PSObject.Copy(); $closedPlain.labels = @('Needs-Author-Feedback', 'Manifest-Metadata-Consistency')
        $blocked = & $module { param($items) Find-WingetPkgsBlockedBotPr -PackageIdentifier 'yhay81.sqrail' -Version '0.3.4' -BotLogin 'damn-good-b0t' -SearchInvoker { $items } } @($closedPlain)
        Assert-True ($null -eq $blocked) 'Closed PR without blocking labels must not block.'

        Write-Host 'TEST: a different version of the same package does not block'
        $blocked = & $module { param($items) Find-WingetPkgsBlockedBotPr -PackageIdentifier 'yhay81.sqrail' -Version '0.3.5' -BotLogin 'damn-good-b0t' -SearchInvoker { $items } } @($closedBlocked)
        Assert-True ($null -eq $blocked) 'A new upstream release must not be blocked by the previous version verdict.'

        Write-Host 'TEST: every audited blocking label is honoured'
        foreach ($label in @('Validation-Defender-Error', 'Binary-Validation-Error', 'Validation-Certificate-Root', 'URL-Validation-Error', 'Validation-Unattended-Failed', 'Validation-Installation-Error', 'Validation-Shell-Execute', 'Blocking-Issue', 'DriverInstall')) {
            $pr = $closedBlocked.PSObject.Copy(); $pr.labels = @($label)
            $blocked = & $module { param($items) Find-WingetPkgsBlockedBotPr -PackageIdentifier 'yhay81.sqrail' -Version '0.3.4' -BotLogin 'damn-good-b0t' -SearchInvoker { $items } } @($pr)
            Assert-True ($null -ne $blocked) "Label $label did not block."
        }

        # ---------------------------------------------------------------------------
        Write-Host 'TEST: duplicate identifier guard compares installer hashes'
        $duplicateScratch = Join-Path $repositoryRoot "tests\scratch-duplicate-$([guid]::NewGuid().ToString('N'))"
        try {
            New-Item -ItemType Directory -Path $duplicateScratch -Force | Out-Null
            @"
PackageIdentifier: PatrickHener.Goshs
PackageVersion: 2.1.6
Installers:
- Architecture: x64
  InstallerUrl: https://example.invalid/goshs.zip
  InstallerSha256: 1111111111111111111111111111111111111111111111111111111111111111
ManifestType: installer
ManifestVersion: 1.12.0
"@ | Set-Content -LiteralPath (Join-Path $duplicateScratch 'PatrickHener.Goshs.installer.yaml')

            $searchItems = @(
                [PSCustomObject]@{
                    number   = 436891
                    title    = 'Update version: GoshsLabs.Goshs version 2.1.6'
                    body     = 'same app'
                    html_url = 'https://github.com/microsoft/winget-pkgs/pull/436891'
                }
            )
            $duplicate = & $module {
                param($Path, $Items)
                $searchInvoker = { $Items }.GetNewClosure()
                Find-WingetDuplicateIdentifierByInstallerHash `
                    -PackageIdentifier 'PatrickHener.Goshs' `
                    -Version '2.1.6' `
                    -ManifestPath $Path `
                    -SearchInvoker $searchInvoker `
                    -ManifestReader { param($Identifier) 'InstallerSha256: 1111111111111111111111111111111111111111111111111111111111111111' }
            } $duplicateScratch $searchItems
            Assert-True ($duplicate.Duplicate -and $duplicate.MatchingIdentifier -ceq 'GoshsLabs.Goshs') "Expected duplicate GoshsLabs.Goshs, got: $($duplicate | ConvertTo-Json -Compress)"
        }
        finally {
            Remove-Item -LiteralPath $duplicateScratch -Recurse -Force -ErrorAction SilentlyContinue
        }

        Write-Host 'TEST: duplicate identifier guard fails open on search errors'
        $duplicateScratch = Join-Path $repositoryRoot "tests\scratch-duplicate-$([guid]::NewGuid().ToString('N'))"
        try {
            New-Item -ItemType Directory -Path $duplicateScratch -Force | Out-Null
            'InstallerSha256: 2222222222222222222222222222222222222222222222222222222222222222' | Set-Content -LiteralPath (Join-Path $duplicateScratch 'Grandpied33.STH.installer.yaml')
            $duplicate = & $module {
                param($Path)
                Find-WingetDuplicateIdentifierByInstallerHash `
                    -PackageIdentifier 'Grandpied33.STH' `
                    -Version '0.2.43' `
                    -ManifestPath $Path `
                    -SearchInvoker { throw 'search API unavailable' } `
                    -ManifestReader { throw 'must not read manifests' }
            } $duplicateScratch
            Assert-True (-not $duplicate.Duplicate -and @($duplicate.Warnings).Count -eq 1 -and $duplicate.Warnings[0] -match 'search API unavailable') "Expected fail-open warning, got: $($duplicate | ConvertTo-Json -Compress)"
        }
        finally {
            Remove-Item -LiteralPath $duplicateScratch -Recurse -Force -ErrorAction SilentlyContinue
        }

        # ---------------------------------------------------------------------------
        Write-Host 'TEST: bot login resolution'
        $originalBotLogin = $env:BOT_LOGIN
        $originalForkRepo = $env:WINGET_PKGS_FORK_REPO
        try {
            $env:BOT_LOGIN = ''
            $env:WINGET_PKGS_FORK_REPO = 'damn-good-b0t/winget-pkgs'
            Assert-True ((& $module { Get-WingetBotLogin }) -ceq 'damn-good-b0t') 'Fork owner must resolve as bot login.'
            $env:BOT_LOGIN = 'explicit-bot'
            Assert-True ((& $module { Get-WingetBotLogin }) -ceq 'explicit-bot') 'BOT_LOGIN must win over the fork owner.'
            $env:BOT_LOGIN = ''
            $env:WINGET_PKGS_FORK_REPO = ''
            Assert-True ($null -eq (& $module { Get-WingetBotLogin })) 'Unconfigured bot login must resolve to null.'
        }
        finally {
            $env:BOT_LOGIN = $originalBotLogin
            $env:WINGET_PKGS_FORK_REPO = $originalForkRepo
        }

        # ---------------------------------------------------------------------------
        Write-Host 'TEST: release freshness hold uses the newest requested asset upload'
        $release = [PSCustomObject]@{
            published_at = $now.AddHours(-10).ToString('o')
            assets       = @(
                [PSCustomObject]@{ browser_download_url = 'https://github.com/loreste/mako/releases/download/v0.5.12/mako-x86_64-pc-windows-msvc.zip'; created_at = $now.AddHours(-10).ToString('o'); updated_at = $now.AddHours(-1).ToString('o') },
                [PSCustomObject]@{ browser_download_url = 'https://github.com/loreste/mako/releases/download/v0.5.12/mako-linux.tar.gz'; created_at = $now.AddHours(-10).ToString('o'); updated_at = $now.AddHours(-10).ToString('o') }
            )
        }
        $freshHold = Get-GHReleaseFreshnessHold -Repo 'loreste/mako' -Tag 'v0.5.12' -InstallerUrls @('https://github.com/loreste/mako/releases/download/v0.5.12/mako-x86_64-pc-windows-msvc.zip') -MinAgeHours 4 -ReleaseProvider { $release } -Now $now
        Assert-True ($null -ne $freshHold -and [Math]::Round($freshHold.AgeHours) -eq 1) "Re-uploaded Windows asset 1 h ago must hold: $($freshHold | ConvertTo-Json -Compress)"

        Write-Host 'TEST: unrelated fresh assets do not hold when the requested asset is old'
        $swapped = [PSCustomObject]@{
            published_at = $now.AddHours(-10).ToString('o')
            assets       = @(
                [PSCustomObject]@{ browser_download_url = 'https://github.com/loreste/mako/releases/download/v0.5.12/mako-x86_64-pc-windows-msvc.zip'; updated_at = $now.AddHours(-10).ToString('o') },
                [PSCustomObject]@{ browser_download_url = 'https://github.com/loreste/mako/releases/download/v0.5.12/mako-linux.tar.gz'; updated_at = $now.AddMinutes(-5).ToString('o') }
            )
        }
        $noHold = Get-GHReleaseFreshnessHold -Repo 'loreste/mako' -Tag 'v0.5.12' -InstallerUrls @('https://github.com/loreste/mako/releases/download/v0.5.12/MAKO-x86_64-pc-windows-msvc.zip') -MinAgeHours 4 -ReleaseProvider { $swapped } -Now $now
        Assert-True ($null -eq $noHold) "Old requested asset must not hold because of an unrelated fresh asset: $($noHold | ConvertTo-Json -Compress)"

        Write-Host 'TEST: without a matching asset every asset counts'
        $allAssetsHold = Get-GHReleaseFreshnessHold -Repo 'loreste/mako' -Tag 'v0.5.12' -InstallerUrls @('https://example.invalid/other.zip') -MinAgeHours 4 -ReleaseProvider { $swapped } -Now $now
        Assert-True ($null -ne $allAssetsHold) 'Unmatched installer URLs must fall back to all assets.'

        Write-Host 'TEST: fresh publish time alone holds'
        $justPublished = [PSCustomObject]@{ published_at = $now.AddMinutes(-30).ToString('o'); assets = @() }
        $publishHold = Get-GHReleaseFreshnessHold -Repo 'vendor/app' -Tag 'v1' -MinAgeHours 4 -ReleaseProvider { $justPublished } -Now $now
        Assert-True ($null -ne $publishHold) 'A release published 30 minutes ago must hold.'

        Write-Host 'TEST: MinAgeHours 0 disables the gate without reading the release'
        $disabled = Get-GHReleaseFreshnessHold -Repo 'vendor/app' -Tag 'v1' -MinAgeHours 0 -ReleaseProvider { throw 'must not be called' } -Now $now
        Assert-True ($null -eq $disabled) 'MinAgeHours 0 must not hold.'

        Write-Host 'TEST: 48-hour publisher delay holds a day-old release'
        $dayOld = [PSCustomObject]@{ published_at = $now.AddHours(-30).ToString('o'); assets = @([PSCustomObject]@{ browser_download_url = 'https://example.invalid/a.msi'; updated_at = $now.AddHours(-30).ToString('o') }) }
        $delayHold = Get-GHReleaseFreshnessHold -Repo 'rizukirr/apic' -Tag 'v0.5.1' -InstallerUrls @('https://example.invalid/a.msi') -MinAgeHours 48 -ReleaseProvider { $dayOld } -Now $now
        Assert-True ($null -ne $delayHold -and $delayHold.MinAgeHours -eq 48) 'A 30-hour-old release must wait for the 48-hour publisher delay.'

        Write-Host 'TEST: minimum release age precedence'
        $originalMinAge = $env:WINGET_MIN_RELEASE_AGE_HOURS
        try {
            $env:WINGET_MIN_RELEASE_AGE_HOURS = ''
            Assert-True ((& $module { Resolve-WingetMinReleaseAgeHours -Configured '' }) -eq 0) 'Default must be 0 hours (disabled).'
            Assert-True ((& $module { Resolve-WingetMinReleaseAgeHours -Configured '48' }) -eq 48) 'Configured value must win.'
            Assert-True ((& $module { Resolve-WingetMinReleaseAgeHours -Configured $null }) -eq 0) 'Null configuration must fall back.'
            $env:WINGET_MIN_RELEASE_AGE_HOURS = '6'
            Assert-True ((& $module { Resolve-WingetMinReleaseAgeHours -Configured '' }) -eq 6) 'Environment variable must override the default.'
            Assert-True ((& $module { Resolve-WingetMinReleaseAgeHours -Configured '48' }) -eq 48) 'Configured value must override the environment.'
            Assert-True ((& $module { Resolve-WingetMinReleaseAgeHours -Configured '-2' }) -eq 0) 'Negative values disable the gate.'
            Assert-True ((& $module { Resolve-WingetMinReleaseAgeHours -Configured 'abc' }) -eq 6) 'Non-numeric configuration falls through.'
        }
        finally {
            $env:WINGET_MIN_RELEASE_AGE_HOURS = $originalMinAge
        }

        # ---------------------------------------------------------------------------
        Write-Host 'TEST: numeric stream guard accepts the pinned stream and rejects others'
        & $module { Assert-WingetNumericStreamVersion -PackageId 'OpenJS.Electron.41' -Version '41.2.0' -Tag 'v41.2.0' }
        & $module { Assert-WingetNumericStreamVersion -PackageId 'LookupFoundation.RevitLookup.2021' -Version '2021.5.3' -Tag '2027.0.3' }
        & $module { Assert-WingetNumericStreamVersion -PackageId 'Vendor.App' -Version '9.9.9' -Tag 'v9.9.9' }
        $streamError = $null
        try { & $module { Assert-WingetNumericStreamVersion -PackageId 'OpenJS.Electron.41' -Version '43.4.0' -Tag 'v43.4.0' } } catch { $streamError = $_ }
        Assert-True ($null -ne $streamError -and "$streamError" -match '43 stream') "Foreign stream version must throw, got: $streamError"

        # ---------------------------------------------------------------------------
        Write-Host 'TEST: channel cooldown blocks recently validated Nightly/Beta/Canary packages only'
        $statePath = Join-Path ([System.IO.Path]::GetTempPath()) "channel-cooldown-$([guid]::NewGuid())"
        try {
            New-Item -ItemType Directory -Path (Join-Path $statePath 'packages') -Force | Out-Null
            $entries = @{
                'mikf.gallery-dl.Nightly'   = @{ version = '2026.09.02'; state = 'VALIDATION_PASSED'; lastUpdated = $now.AddDays(-1).ToString('o') }
                'yt-dlp.yt-dlp.nightly'     = @{ version = '2026.08.30'; state = 'VALIDATION_FAILED'; lastUpdated = $now.AddDays(-4).ToString('o') }
                'Vendicated.Vencord.Canary' = @{ version = '1.0.0'; state = 'VALIDATION_FAILED'; lastUpdated = $now.AddHours(-2).ToString('o') }
                'Vendor.App.Beta'           = @{ version = '1.0.0'; state = 'VALIDATION_PASSED'; lastUpdated = $now.AddDays(-2.5).ToString('o') }
                'Vendor.Stable'             = @{ version = '1.0.0'; state = 'VALIDATION_PASSED'; lastUpdated = $now.ToString('o') }
                'Vendor.NoTimestamp.Nightly' = @{ version = '1.0.0'; state = 'VALIDATION_PASSED' }
            }
            foreach ($id in $entries.Keys) {
                $entries[$id] | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $statePath "packages/$id.json")
            }

            $blocks = Get-PackageStateChannelCooldownBlocks -StatePath $statePath -CooldownDays 3 -Now $now
            Assert-True ($blocks.Contains('mikf.gallery-dl.Nightly')) 'Nightly validated yesterday must be blocked.'
            Assert-True ($blocks.Contains('Vendicated.Vencord.Canary')) 'Canary validated 2 h ago must be blocked.'
            Assert-True ($blocks.Contains('Vendor.App.Beta')) 'Beta validated 2.5 days ago must be blocked.'
            Assert-True (-not $blocks.Contains('yt-dlp.yt-dlp.nightly')) 'Nightly validated 4 days ago must not be blocked.'
            Assert-True (-not $blocks.Contains('Vendor.Stable')) 'Stable packages are never throttled.'
            Assert-True (-not $blocks.Contains('Vendor.NoTimestamp.Nightly')) 'Entries without lastUpdated are not blocked.'
            Assert-True ($blocks['mikf.gallery-dl.Nightly']['lastVersion'] -ceq '2026.09.02') 'Block details must carry the last version.'

            $disabledBlocks = Get-PackageStateChannelCooldownBlocks -StatePath $statePath -CooldownDays 0 -Now $now
            Assert-True ($disabledBlocks.Count -eq 0) 'CooldownDays 0 must disable the throttle.'
        }
        finally {
            Remove-Item -Path $statePath -Recurse -Force -ErrorAction SilentlyContinue
        }

        Write-Host 'TEST: channel identifier classification'
        foreach ($id in @('mikf.gallery-dl.Nightly', 'yt-dlp.yt-dlp.nightly', 'Vendor.App.Beta', 'Vendor.App.PreRelease', 'Vendor.App.Pre-release', 'Vendor.App.Preview', 'Vendicated.Vencord.Canary')) {
            Assert-True (& $module { param($id) Test-WingetChannelPackageId -PackageId $id } $id) "$id must be a channel identifier."
        }
        foreach ($id in @('Vendor.App', 'OpenJS.Electron.41', 'Vendor.BetaTools', 'Vendor.Nightly.App')) {
            Assert-True (-not (& $module { param($id) Test-WingetChannelPackageId -PackageId $id } $id)) "$id must not be a channel identifier."
        }

        Write-Host 'Upstream PR policy tests passed.' -ForegroundColor Green
    }
}
