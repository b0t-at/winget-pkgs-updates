function Get-WinMatschRuntime {
    if ($IsWindows) {
        # The x64 build also runs on Windows on Arm.
        return 'win-x64'
    }

    $architecture = "$([System.Runtime.InteropServices.RuntimeInformation]::OSArchitecture)".ToLowerInvariant()
    $platform = if ($IsMacOS) { 'osx' } else { 'linux' }
    return "$platform-$architecture"
}

function Install-WinMatsch {
    Install-PinnedTool -Name 'winmatsch' -Runtime (Get-WinMatschRuntime)
}
