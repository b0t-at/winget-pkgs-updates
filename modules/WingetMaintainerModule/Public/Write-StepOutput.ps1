function Write-StepOutput {
    <#
    .SYNOPSIS
        Sets outputs of the current GitHub Actions step. Does nothing outside of Actions.
    .PARAMETER Values
        Output name to value. Line breaks become spaces, because GitHub would
        read the text after a line break as another output.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)] [System.Collections.IDictionary] $Values
    )

    if (-not $env:GITHUB_OUTPUT) { return }
    $lines = foreach ($name in $Values.Keys) {
        "$name=$(("$($Values[$name])" -replace '\s*[\r\n]+\s*', ' ').Trim())"
    }
    Add-Content -LiteralPath $env:GITHUB_OUTPUT -Value $lines -Encoding utf8
}
