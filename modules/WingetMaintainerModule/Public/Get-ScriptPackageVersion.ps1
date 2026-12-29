function Get-ScriptPackageVersion {
    <#
    .SYNOPSIS
        Runs the scripts in scripts/Packages and returns the version each one finds.
    .DESCRIPTION
        Run it from the repository root. The scripts run in parallel, because one
        slow website must not hold up the others.
    .OUTPUTS
        A hashtable of package identifier and version. The version is empty when
        the script found no usable release. A package is missing when its script
        failed, needs Windows or did not finish in time.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param(
        [Parameter(Mandatory)] [AllowEmptyCollection()] [object[]] $Packages,
        [int] $TimeoutSeconds = 180
    )

    $modulePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'WingetMaintainerModule.psd1'
    $versions = @{}
    $failures = @{}
    # The time limit applies to all scripts together. Reaching it is an error, but
    # the results that arrived before are kept.
    $ErrorActionPreference = 'SilentlyContinue'
    $Packages | ForEach-Object -ThrottleLimit 8 -TimeoutSeconds $TimeoutSeconds -Parallel {
        # Same as in a workflow step: a failed download stops the script.
        $global:ErrorActionPreference = 'Stop'
        $global:ProgressPreference = 'SilentlyContinue'
        $result = @{ Id = $_.id; Version = ''; Failure = '' }
        try {
            Import-Module $using:modulePath -DisableNameChecking
            $latest = Get-VersionAndUrl -wingetPackage $_.id -WebsiteURL "$($_.PSObject.Properties['websiteUrl']?.Value)"
            if ($latest) {
                $result.Version = "$($latest.Version)".Trim()
                if ($result.Version -notmatch '^\d') { $result.Failure = "'$($result.Version)' is not a version." }
            }
        }
        catch {
            $result.Failure = $_.Exception.Message
        }
        $result
    } | ForEach-Object {
        if ($_.Failure) { $failures[$_.Id] = $_.Failure }
        else { $versions[$_.Id] = $_.Version }
    }

    foreach ($id in $Packages.id | Where-Object { -not $versions.ContainsKey($_) }) {
        $reason = $failures[$id] ?? "The script did not finish within $TimeoutSeconds seconds."
        Write-Warning "Could not look up the version of ${id}: $reason"
    }
    return $versions
}
