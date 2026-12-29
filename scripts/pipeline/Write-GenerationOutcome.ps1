<#
.SYNOPSIS
    Records why a package produced no manifest, for the summary of the run.
.DESCRIPTION
    Reads the outputs of the generate step as JSON from GENERATE_OUTPUTS.
#>
$ErrorActionPreference = 'Stop'

$outputs = $env:GENERATE_OUTPUTS | ConvertFrom-Json -AsHashtable
$isDecision = $outputs['reason'] -in 'QuestionsRequired', 'BlockedByUpstreamVerdict'

New-Item -ItemType Directory -Path ./generation-outcome -Force | Out-Null
[ordered]@{
    package = $env:PACKAGE_NAME
    reason  = if ($isDecision) { $outputs['reason'] } else { 'Failed' }
    version = $outputs['version']
    code    = if ($outputs['error-code']) { $outputs['error-code'] } else { $outputs['generator-exit-code'] }
    error   = if ($outputs['error']) { $outputs['error'] } else { 'Failed before the generator reported a result.' }
} | ConvertTo-Json | Tee-Object -FilePath ./generation-outcome/outcome.json
