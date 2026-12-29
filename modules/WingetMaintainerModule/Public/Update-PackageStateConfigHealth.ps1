function Update-PackageStateConfigHealth {
    <#
    .SYNOPSIS
        Synchronizes definitive Config Health findings into package state.

    .DESCRIPTION
        Stores a nested configHealth marker for AssetMissing and RepoMissing
        results. A later non-blocking result clears that marker, allowing a
        recovered package back into the update matrix. Existing validation and
        open-PR state is preserved.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string] $StatePath,

        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]] $Results,

        [Parameter()]
        [datetime] $CheckedAt = (Get-Date).ToUniversalTime()
    )

    function Get-ConfigHealthResultField {
        param(
            [Parameter(Mandatory = $true)] $Result,
            [Parameter(Mandatory = $true)] [string] $Name
        )

        if ($Result -is [System.Collections.IDictionary]) {
            return $Result[$Name]
        }

        $property = $Result.PSObject.Properties[$Name]
        if ($null -eq $property) {
            return $null
        }
        return $property.Value
    }

    $blocked = 0
    $updated = 0
    $cleared = 0
    $checkedAtText = $CheckedAt.ToUniversalTime().ToString('o')

    foreach ($result in $Results) {
        $packageId = [string](Get-ConfigHealthResultField -Result $result -Name 'PackageId')
        if ([string]::IsNullOrWhiteSpace($packageId)) {
            continue
        }

        $status = [string](Get-ConfigHealthResultField -Result $result -Name 'Status')
        $shouldBlock = $status -in @('AssetMissing', 'RepoMissing')
        $entry = Get-PackageState -StatePath $StatePath -PackageIdentifier $packageId
        if ($null -eq $entry) { $entry = [ordered]@{} }
        $stateFile = Get-PackageStateFile $StatePath $packageId

        if ($shouldBlock) {
            $blocked++
            $detail = [string](Get-ConfigHealthResultField -Result $result -Name 'Detail')
            $tag = [string](Get-ConfigHealthResultField -Result $result -Name 'Tag')
            $existingHealth = if ($entry.Contains('configHealth')) { $entry['configHealth'] } else { $null }
            if ($null -ne $existingHealth -and $existingHealth -isnot [System.Collections.IDictionary]) {
                throw "Config Health state for '$packageId' must be an object."
            }

            $isUnchanged = $null -ne $existingHealth -and
                [string]$existingHealth['status'] -eq $status -and
                [string]$existingHealth['detail'] -eq $detail -and
                [string]$existingHealth['tag'] -eq $tag
            if ($isUnchanged) {
                continue
            }

            $entry['configHealth'] = [ordered]@{
                status    = $status
                detail    = $detail
                tag       = $tag
                checkedAt = $checkedAtText
            }
            Write-StateFile -Path $stateFile -Entry $entry
            $updated++
            continue
        }

        if ($entry.Contains('configHealth')) {
            $entry.Remove('configHealth')
            Write-StateFile -Path $stateFile -Entry $entry
            $cleared++
        }
    }

    return [PSCustomObject]@{
        Blocked = $blocked
        Updated = $updated
        Cleared = $cleared
        Changed = $updated -gt 0 -or $cleared -gt 0
    }
}
