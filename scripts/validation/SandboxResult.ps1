# Host-side handling of what a Windows Sandbox run leaves in its logs folder.
# The installer under test can write anything into that folder, so nothing in it
# is executed, followed or echoed unguarded.

# Exit codes with which `winget install` reports a successful installation.
# https://github.com/microsoft/winget-cli/blob/master/doc/windows/package-manager/winget/returnCodes.md
$script:SuccessfulInstallExitCodes = @(
    0
    -1978334967 # INSTALL_REBOOT_REQUIRED_TO_FINISH
    -1978334965 # INSTALL_REBOOT_INITIATED
)

<#
.SYNOPSIS
    Deletes links from the logs folder and returns their paths.

.DESCRIPTION
    actions/upload-artifact follows links, so one that points at a host file
    would publish that file with the logs.
#>
function Remove-SandboxLogLinks {
    param(
        [Parameter(Mandatory = $true)]
        [string] $LogsFolder
    )

    $links = @(Get-ChildItem -LiteralPath $LogsFolder -Recurse -Force -Attributes ReparsePoint -ErrorAction Stop)
    foreach ($link in $links) {
        # Delete() removes the link itself, never its target.
        $link.Delete()
        $link.FullName
    }
}

<#
.SYNOPSIS
    Decides whether the sandboxed installation succeeded. Fails closed.
#>
function Get-SandboxInstallResult {
    param(
        [Parameter(Mandatory = $true)]
        [string] $LogsFolder
    )

    $finishedFile = Join-Path $LogsFolder 'FINISHED'
    if (-not (Test-Path -LiteralPath $finishedFile -PathType Leaf)) {
        return [pscustomobject]@{ Passed = $false; Reason = 'The sandbox did not report completion.' }
    }

    $marker = "$(Get-Content -LiteralPath $finishedFile -TotalCount 1)".Trim()
    if ($marker -notmatch '^INSTALL_EXIT_CODE=(?<Code>-?\d{1,10})$') {
        return [pscustomobject]@{ Passed = $false; Reason = 'The sandbox reported no install exit code.' }
    }

    $exitCode = [long] $Matches['Code']
    return [pscustomobject]@{
        Passed = $exitCode -in $script:SuccessfulInstallExitCodes
        Reason = "winget install exited with code $exitCode."
    }
}
