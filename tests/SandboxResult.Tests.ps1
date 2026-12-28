$ErrorActionPreference = 'Stop'
Set-StrictMode -Version Latest

Describe 'Sandbox results' {
    BeforeAll {
        $validationScripts = Join-Path (Split-Path -Parent $PSScriptRoot) 'scripts/validation'
        . (Join-Path $validationScripts 'SandboxResult.ps1')
        $sandboxScript = Get-Content -LiteralPath (Join-Path $validationScripts 'Test-Manifest-Sandbox.ps1') -Raw
    }

    BeforeEach {
        $logs = Join-Path $TestDrive ([guid]::NewGuid())
        New-Item -ItemType Directory -Path $logs | Out-Null
    }

    It 'passes for exit code <Code>' -ForEach @(
        @{ Code = '0' }
        @{ Code = '-1978334967' }
        @{ Code = '-1978334965' }
    ) {
        Set-Content -Path (Join-Path $logs 'FINISHED') -Value "INSTALL_EXIT_CODE=$Code"
        (Get-SandboxInstallResult -LogsFolder $logs).Passed | Should -BeTrue
    }

    It 'fails for marker "<Marker>"' -ForEach @(
        @{ Marker = 'INSTALL_EXIT_CODE=1' }
        @{ Marker = 'INSTALL_EXIT_CODE=-1978335226' }
        @{ Marker = 'INSTALL_EXIT_CODE=' }
        @{ Marker = 'COMPLETED' }
        @{ Marker = '' }
    ) {
        Set-Content -Path (Join-Path $logs 'FINISHED') -Value $Marker
        (Get-SandboxInstallResult -LogsFolder $logs).Passed | Should -BeFalse
    }

    It 'fails when the sandbox never finished' {
        (Get-SandboxInstallResult -LogsFolder $logs).Passed | Should -BeFalse
    }

    It 'removes links but keeps their targets and regular logs' -Skip:$IsWindows {
        $secret = Join-Path $TestDrive 'secret'
        New-Item -ItemType Directory -Path $secret -Force | Out-Null
        Set-Content -Path (Join-Path $secret 'token.txt') -Value 'x'
        Set-Content -Path (Join-Path $logs 'install.log') -Value 'x'
        New-Item -ItemType SymbolicLink -Path (Join-Path $logs 'dir') -Target $secret | Out-Null
        New-Item -ItemType SymbolicLink -Path (Join-Path $logs 'file.log') -Target (Join-Path $secret 'token.txt') | Out-Null

        @(Remove-SandboxLogLinks -LogsFolder $logs).Count | Should -Be 2
        (Get-ChildItem -LiteralPath $logs -Force).Name | Should -Be 'install.log'
        Join-Path $secret 'token.txt' | Should -Exist
    }

    It 'shares only the read-only input and the logs folder with the sandbox' {
        $configuration = [xml] [regex]::Match($sandboxScript, '(?s)<Configuration>.*?</Configuration>').Value
        $folders = @($configuration.Configuration.MappedFolders.MappedFolder)

        $folders.HostFolder | Should -Be @('$($script:InputFolder)', '$($script:LogsFolder)')
        $folders.ReadOnly | Should -Be @('true', 'false')
        $configuration.Configuration.ClipboardRedirection | Should -Be 'Disable'
    }
}
