<#
.SYNOPSIS
    Records why a package produced no manifest, for the summary of the run.
.DESCRIPTION
    Reads the outputs of the generate step as JSON from GENERATE_OUTPUTS.
#>
$ErrorActionPreference = 'Stop'

$outputs = $env:GENERATE_OUTPUTS | ConvertFrom-Json -AsHashtable
$failed = -not $outputs['reason'] -or $outputs['reason'] -in 'UnhandledError', 'GeneratorFailed'
$message = if ($outputs['error']) { $outputs['error'] } else { $outputs['detail'] }
if ($failed -and -not $message) { $message = 'Failed before the generator reported a result.' }

New-Item -ItemType Directory -Path ./generation-outcome -Force | Out-Null
[ordered]@{
    package = $env:PACKAGE_NAME
    reason  = if ($failed) { 'Failed' } else { $outputs['reason'] }
    version = $outputs['version']
    code    = if ($outputs['error-code']) { $outputs['error-code'] } else { $outputs['generator-exit-code'] }
    error   = $message
} | ConvertTo-Json | Tee-Object -FilePath ./generation-outcome/outcome.json
