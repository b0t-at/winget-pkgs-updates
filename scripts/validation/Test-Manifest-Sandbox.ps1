### Exit Codes:
# -1 = Sandbox is not enabled
#  0 = Success
#  1 = Error fetching GitHub release
#  2 = Unable to kill a running process
#  3 = WinGet is not installed
#  4 = Manifest validation error
#  5 = Test data folder could not be cleaned
#  6 = Installation in the sandbox failed or did not complete
###

[CmdletBinding()]
Param(
    [Parameter(Position = 0, HelpMessage = 'The Manifest URL to download and install in the Sandbox.')]
    [String] $ManifestURL,
    # ManifestPath - Alternative to ManifestURL for local testing
    [Parameter(HelpMessage = 'The local path to the manifest folder to install in the Sandbox.')]
    [ValidateScript({
            if ($_ -and -not (Test-Path -Path $_ -PathType Container)) { 
                throw "ManifestPath '$_' does not exist or is not a directory." 
            }
            return $true
        })]
    [String] $ManifestPath,
    # Script
    [Parameter(Position = 1, HelpMessage = 'The script to run in the Sandbox.')]
    [ScriptBlock] $Script,
    # WinGetVersion
    [Parameter(HelpMessage = 'The version of WinGet to use')]
    [string] $WinGetVersion,
    # WinGetOptions
    [Parameter(HelpMessage = 'Additional options for WinGet')]
    [string] $WinGetOptions,
    # Switches
    [switch] $SkipManifestValidation,
    [switch] $Prerelease,
    [switch] $EnableExperimentalFeatures,
    [switch] $Clean,
    # Keep the sandbox window open after the install finishes so a human can
    # inspect the machine state. Defaults to on for interactive local runs and
    # off in CI (GitHub Actions / Azure Pipelines / generic CI).
    [switch] $KeepSandboxOpen
)

. (Join-Path $PSScriptRoot 'GitHubApiCache.ps1')
. (Join-Path $PSScriptRoot 'SandboxResult.ps1')

Write-Host "Running Test-Manifest-Sandbox"

# Validate that exactly one of ManifestURL or ManifestPath is provided (or neither for WinGet-only install)
if (![String]::IsNullOrWhiteSpace($ManifestURL) -and ![String]::IsNullOrWhiteSpace($ManifestPath)) {
    Write-Error "Cannot specify both -ManifestURL and -ManifestPath. Please provide only one." -ErrorAction Stop
    exit 1
}

# Handle manifest source
if (![String]::IsNullOrWhiteSpace($ManifestPath)) {
    # Use local manifest path directly
    Write-Host "Using local manifest from: $ManifestPath"
    $Manifest = (Resolve-Path -Path $ManifestPath).Path
    
    # Derive package name from the manifest files
    $yamlFiles = Get-ChildItem -Path $Manifest -Filter "*.yaml" -File
    if ($yamlFiles.Count -eq 0) {
        Write-Error "No YAML files found in manifest folder: $ManifestPath" -ErrorAction Stop
        exit 4
    }
    
    # Extract package identifier from filename (e.g., "Fork.Fork.yaml" -> "Fork.Fork")
    $versionFile = $yamlFiles | Where-Object { $_.Name -notmatch '\.(installer|locale)\.' } | Select-Object -First 1
    if ($versionFile) {
        $package = $versionFile.BaseName
    } else {
        # Fallback: use the first yaml file's base name
        $package = ($yamlFiles[0].BaseName -split '\.')[0..1] -join '.'
    }
    Write-Host "Package identifier: $package"
}
elseif (![String]::IsNullOrWhiteSpace($ManifestURL)) {
    Write-Host "Downloading manifest from URL: $ManifestURL"
    $ManifestURL = $ManifestURL.TrimEnd('/')
    $SplittedURL = $ManifestURL -split '/'

    # Define the regular expression to find values between a single lowercase char and the version number
    $regex = '/([a-z])/(.*?)/([0-9.]*$)'

    # Find all values between a single letter and the version number
    if ($ManifestURL -match $regex) {
        # Split the matched string by '/'
        $package = ($Matches[2]).replace("/", ".")
    }
    else {
        $package = "$($SplittedURL[-2]).$($SplittedURL[-3])"
    }

    if (Test-Path -Path (Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'ManifestDownload')) {
        Remove-Item -Path (Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'ManifestDownload') -Force -Recurse
    }
    $Manifest = New-Item -ItemType Directory -Path (Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath 'ManifestDownload')
    Invoke-WebRequest -Uri "$ManifestURL\$package.yaml" -OutFile "$Manifest\$package.yaml"
    Invoke-WebRequest -Uri "$ManifestURL\$package.installer.yaml" -OutFile "$Manifest\$package.installer.yaml"
    Invoke-WebRequest -Uri "$ManifestURL\$package.locale.en-US.yaml" -OutFile "$Manifest\$package.locale.en-US.yaml"
    Write-Host "Manifest Path: $Manifest"
}
else {
    Write-Host "No ManifestURL or ManifestPath provided. Only WinGet will be installed."
    $Manifest = $null
}

enum DependencySources {
    InRelease
    Legacy
}

# Script Behaviors
$ProgressPreference = 'SilentlyContinue'
$ErrorActionPreference = 'Stop' # This gets overridden most places, but is set explicitly here to help catch errors
if ($PSBoundParameters.Keys -notcontains 'InformationAction') { $InformationPreference = 'Continue' } # If the user didn't explicitly set an InformationAction, Override their preference
$script:UseNuGetForMicrosoftUIXaml = $false
$script:ScriptName = 'SandboxTest'
$script:AppInstallerPFN = 'Microsoft.DesktopAppInstaller_8wekyb3d8bbwe'
$script:DependenciesBaseName = 'DesktopAppInstaller_Dependencies'
$script:ReleasesApiUrl = 'https://api.github.com/repos/microsoft/winget-cli/releases?per_page=100'
$script:DependencySource = [DependencySources]::InRelease
$script:UsePowerShellModuleForInstall = $false
$script:CachedTokenExpiration = 30 # Days

# File Names
$script:AppInstallerMsixFileName = "$script:AppInstallerPFN.msixbundle" # This should exactly match the name of the file in the CLI GitHub Release
$script:DependenciesZipFileName = "$script:DependenciesBaseName.zip" # This should exactly match the name of the file in the CLI GitHub Release

# Download Urls
$script:VcLibsDownloadUrl = 'https://aka.ms/Microsoft.VCLibs.x64.14.00.Desktop.appx'
$script:UiLibsDownloadUrl_v2_7 = 'https://github.com/microsoft/microsoft-ui-xaml/releases/download/v2.7.3/Microsoft.UI.Xaml.2.7.x64.appx'
$script:UiLibsDownloadUrl_v2_8 = 'https://github.com/microsoft/microsoft-ui-xaml/releases/download/v2.8.6/Microsoft.UI.Xaml.2.8.x64.appx'
$script:UiLibsDownloadUrl_NuGet = 'https://globalcdn.nuget.org/packages/microsoft.ui.xaml.2.8.6.nupkg?packageVersion=2.8.6'

# Expected Hashes
$script:VcLibsHash = 'B56A9101F706F9D95F815F5B7FA6EFBAC972E86573D378B96A07CFF5540C5961'
$script:UiLibsHash_v2_7 = '8CE30D92ABEC6522BEB2544E7B716983F5CBA50751B580D89A36048BF4D90316'
$script:UiLibsHash_v2_8 = '249D2AFB41CC009494841372BD6DD2DF46F87386D535DDF8D9F32C97226D2E46'
$script:UiLibsHash_NuGet = '6B62BD3C277F55518C3738121B77585AC5E171C154936EC58D87268BBAE91736'

# File Paths
$script:AppInstallerDataFolder = Join-Path -Path (Join-Path -Path $env:LOCALAPPDATA -ChildPath 'Packages') -ChildPath $script:AppInstallerPFN
$script:TokenValidationCache = Join-Path -Path $script:AppInstallerDataFolder -ChildPath 'TokenValidationCache'
$script:DependenciesCacheFolder = Join-Path -Path $script:AppInstallerDataFolder -ChildPath "$script:ScriptName.Dependencies"
$releaseCacheRoot = if (![string]::IsNullOrWhiteSpace($env:RUNNER_TOOL_CACHE)) {
    $env:RUNNER_TOOL_CACHE
} else {
    $script:DependenciesCacheFolder
}
$script:ReleasesCacheFolder = Join-Path -Path $releaseCacheRoot -ChildPath 'winget-pkgs-updates\github-api'
$script:TestDataFolder = Join-Path -Path $script:AppInstallerDataFolder -ChildPath $script:ScriptName
# Only these two folders are shared with the sandbox: the input read-only, the logs writable.
$script:InputFolder = Join-Path -Path $script:TestDataFolder -ChildPath 'Input'
$script:LogsFolder = Join-Path -Path $script:TestDataFolder -ChildPath 'Logs'
$script:ConfigurationFile = Join-Path -Path $script:TestDataFolder -ChildPath "$script:ScriptName.wsb"

# Sandbox Settings
$script:SandboxInputFolder = 'C:\SandboxInput'
$script:SandboxLogsFolder = 'C:\SandboxLogs'
$script:SandboxWorkingDirectory = 'C:\SandboxTest'
$script:SandboxBootstrapFile = Join-Path -Path $script:SandboxInputFolder -ChildPath "$script:ScriptName.ps1"
$script:HostGeoID = (Get-WinHomeLocation).GeoID

# Misc
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# Ensure the System.Net.Http assembly is loaded
Add-Type -AssemblyName System.Net.Http
$script:HttpClient = New-Object System.Net.Http.HttpClient
$script:CleanupPaths = @()

# Prefer the job-scoped GitHub token so concurrent workflows do not share a user's API quota.
$script:GitHubToken = if (![string]::IsNullOrWhiteSpace($env:GITHUB_TOKEN)) {
    $env:GITHUB_TOKEN
} else {
    $env:WINGET_PKGS_GITHUB_TOKEN
}

# The experimental features get updated later based on a switch that is set
$script:SandboxWinGetSettings = @{
    '$schema'            = 'https://aka.ms/winget-settings.schema.json'
    logging              = @{
        level = 'verbose'
    }
    experimentalFeatures = @{
        fonts = $false
    }
}

####
# Description: Cleans up resources used by the script and then exits
# Inputs: Exit code
# Outputs: None
####
function Invoke-CleanExit {
    param (
        [Parameter(Mandatory = $true)]
        [int] $ExitCode
    )
    Write-Host "`n--> Cleaning up resources for clean exit ..."
    Invoke-FileCleanup -FilePaths $script:CleanupPaths
    $script:HttpClient.Dispose()
    Write-Debug "Exiting ($ExitCode)"
    exit $ExitCode
}

####
# Description: Ensures that a folder is present. Creates it if it does not exist
# Inputs: Path to folder
# Outputs: Boolean. True if path exists or was created; False if otherwise
####
function Initialize-Folder {
    param (
        [Parameter(Mandatory = $true)]
        [String] $FolderPath
    )
    $FolderPath = [System.Io.Path]::GetFullPath($FolderPath) # Normalize the path just in case the separation characters weren't quite right, or dot notation was used
    if (Test-Path -Path $FolderPath -PathType Container) { return $true } # The path exists and is a folder
    if (Test-Path -Path $FolderPath) { return $false } # The path exists but was not a folder
    Write-Debug "Initializing folder at $FolderPath"
    $directorySeparator = [System.IO.Path]::DirectorySeparatorChar

    # Build the path up one part at a time. This is safer than using the `-Force` parameter on New-Item to create the directory
    foreach ($pathPart in $FolderPath.Split($directorySeparator)) {
        $builtPath += $pathPart + $directorySeparator
        if (!(Test-Path -Path $builtPath)) { New-Item -Path $builtPath -ItemType Directory | Out-Null }
    }

    # Make sure that the path was actually created
    return Test-Path -Path $FolderPath
}

####
# Description: Gets the details for a specific WinGet CLI release
# Inputs: Nullable GitHub API Token
# Outputs: Nullable Object containing GitHub release details
####
function Get-Release {
    param (
        [Parameter()]
        [AllowEmptyString()]
        [String] $GitHubToken
    )

    if (![string]::IsNullOrWhiteSpace($GitHubToken)) {
        Write-Verbose 'Adding Bearer Token Authentication to Releases API Request'
    }
    else {
        Write-Warning @"
A valid GitHub token was not provided. You may encounter API rate limits.
Please provide GITHUB_TOKEN or WINGET_PKGS_GITHUB_TOKEN.
"@
    }

    $releasesAPIResponse = @(Get-CachedGitHubApiResponse `
            -Uri $script:ReleasesApiUrl `
            -Token $GitHubToken `
            -CacheDirectory $script:ReleasesCacheFolder `
            -CacheName 'microsoft-winget-cli-releases')
    if (!$script:Prerelease) {
        $releasesAPIResponse = $releasesAPIResponse.Where({ !$_.prerelease })
    }
    if (![String]::IsNullOrWhiteSpace($script:WinGetVersion)) {
        $releasesAPIResponse = @($releasesAPIResponse.Where({ $_.tag_name -match $('^v?' + [regex]::escape($script:WinGetVersion)) }))
    }
    if ($releasesAPIResponse.Count -lt 1) { return $null }
    return $releasesAPIResponse | Sort-Object -Property published_at -Descending | Select-Object -First 1
}

####
# Description: Gets the content of a file from a URI
# Inputs: Remote URI
# Outputs: File Contents
####
function Get-RemoteContent {
    param (
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [String] $URL,
        [String] $OutputPath = '',
        [switch] $Raw
    )
    Write-Debug "Attempting to fetch content from $URL"
    # Check if the URL is valid before trying to download
    # If the URL is null, return a status code of 400
    if ([String]::IsNullOrWhiteSpace($URL)) {
        $response = @{ StatusCode = 400 }
    } else {
        $response = Invoke-WebRequest -Uri $URL -Method Head -ErrorAction SilentlyContinue
    }
    if ($response.StatusCode -ne 200) {
        Write-Debug "Fetching remote content from $URL returned status code $($response.StatusCode)"
        return $null
    }
    # If a path was specified, store it at that path; Otherwise use the temp folder
    if ($OutputPath) {
        $localFile = [System.IO.FileInfo]::new($OutputPath)
    } else {
        $localFile = New-TemporaryFile
    }
    Write-Debug "Remote content will be stored at $($localFile.FullName)"
    # Mark the file for cleanup when the script ends if the raw data was requested
    if ($Raw) {
        $script:CleanupPaths += @($localFile.FullName)
    }
    try {
        $downloadTask = $script:HttpClient.GetByteArrayAsync($URL)
        [System.IO.File]::WriteAllBytes($localfile.FullName, $downloadTask.Result)
    }
    catch {
        # If the download fails, write a zero-byte file anyways
        $null | Out-File $localFile.FullName
    }
    # If the raw content was requested, return the content, otherwise, return the FileInfo object
    if ($Raw) {
        return Get-Content -Path $localFile.FullName
    } else {
        return $localFile
    }
}

####
# Description: Removes files and folders from the file system
# Inputs: List of paths to remove
# Outputs: None
####
function Invoke-FileCleanup {
    param (
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [AllowEmptyCollection()]
        [String[]] $FilePaths
    )
    if (!$FilePaths) { return }
    foreach ($path in $FilePaths) {
        Write-Debug "Removing $path"
        if (Test-Path $path) { Remove-Item -Path $path -Recurse }
        else { Write-Warning "Could not remove $path as it does not exist" }
    }
}

####
# Description: Stops a process and waits for it to terminate
# Inputs: ProcessName, TimeoutSeconds
# Outputs: None
####
function Stop-NamedProcess {
    [CmdletBinding(SupportsShouldProcess)]
    param (
        [Parameter(Mandatory = $true)]
        [String] $ProcessName,
        [int] $TimeoutMilliseconds = 30000 # Default to 30 seconds
    )
    $process = Get-Process -Name $ProcessName -ErrorAction SilentlyContinue
    if (!$process) { return } # Process was not running

    # Stop The Process
    Write-Information "--> Stopping $ProcessName"
    if ($PSCmdlet.ShouldProcess($process)) { $process | Stop-Process -WhatIf:$WhatIfPreference }

    $elapsedTime = 0
    $waitMilliseconds = 500
    $processStillRunning = $true
    # Wait for the process to terminate
    do {
        $processStillRunning = Get-Process -Name $processName -ErrorAction SilentlyContinue
        if ($processStillRunning) {
            Write-Debug "$ProcessName is still running after $($elapsedTime/1000) seconds"
            Start-Sleep -Milliseconds $waitMilliseconds  # Wait before checking again
            $elapsedTime += $waitMilliseconds
        }
    } while ($processStillRunning -and $elapsedTime -lt $TimeoutMilliseconds)

    if ($processStillRunning) {
        Write-Error -Category OperationTimeout "Unable to terminate running process: $ProcessName" -ErrorAction Continue
        Invoke-CleanExit -ExitCode 2
    }
}

####
# Description: Ensures that a file has the expected checksum
# Inputs: Expected Checksum, Path to file, Hashing algorithm
# Outputs: Boolean
####
function Test-FileChecksum {
    param (
        [Parameter(Mandatory = $true)]
        [String] $ExpectedChecksum,
        [Parameter(Mandatory = $true)]
        [String] $Path,
        [Parameter()]
        [String] $Algorithm = 'SHA256'
    )

    # Get the hash of the file that is currently at the expected location for the dependency; This can be $null
    $currentHash = Get-FileHash -Path $Path -Algorithm $Algorithm -ErrorAction SilentlyContinue
    return ($currentHash -and $currentHash.Hash -eq $ExpectedChecksum)
}


#### Start of main script ####

# Check if Windows Sandbox is enabled
if (-Not (Get-Command 'WindowsSandbox' -ErrorAction SilentlyContinue)) {
    Write-Error -ErrorAction Continue -Category NotInstalled -Message @'
Windows Sandbox does not seem to be available. Check the following URL for prerequisites and further details:
https://docs.microsoft.com/windows/security/threat-protection/windows-sandbox/windows-sandbox-overview

You can run the following command in an elevated PowerShell for enabling Windows Sandbox:
$ Enable-WindowsOptionalFeature -Online -FeatureName 'Containers-DisposableClientVM'
'@
    Invoke-CleanExit -ExitCode -1
}

# Validate the provided manifest
if (!$SkipManifestValidation -and ![String]::IsNullOrWhiteSpace($Manifest)) {
    # Check that WinGet is Installed
    if (!(Get-Command 'winget.exe' -ErrorAction SilentlyContinue)) {
        Write-Error -Category NotInstalled 'WinGet is not installed. Manifest cannot be validated' -ErrorAction Continue
        Invoke-CleanExit -ExitCode 3
    }
    Write-Information "--> Validating Manifest"
    $validateCommandOutput =
        & {
            # Store current output encoding setting
            $prevOutEnc = [Console]::OutputEncoding
            # Set [Console]::OutputEncoding to UTF-8 since winget uses UTF-8 for output
            [Console]::OutputEncoding = $OutputEncoding = [System.Text.Utf8Encoding]::new()

            winget.exe validate $Manifest

            # Reset the encoding to the previous values
            [Console]::OutputEncoding = $prevOutEnc
        }
        switch ($LASTEXITCODE) {
        '-1978335191' {
            # Skip the first line and the empty last line
            $validateCommandOutput | Select-Object -Skip 1 -SkipLast 1 | ForEach-Object {
                Write-Information $_
            }

            Write-Error -Category ParserError 'Manifest validation failed' -ErrorAction Continue
            Invoke-CleanExit -ExitCode 4
        }
        '-1978335192' {
            # Skip the first line and the empty last line
            $validateCommandOutput | Select-Object -Skip 1 -SkipLast 1 | ForEach-Object {
                Write-Information $_
            }
            Write-Warning 'Manifest validation succeeded with warnings'
            Start-Sleep -Seconds 5 # Allow the user 5 seconds to read the warnings before moving on
        }
        Default {
            Write-Information $validateCommandOutput.Trim() # On the success, print an empty line after the command output
        }
    }
}

# Get the details for the version of WinGet that was requested
Write-Verbose "Fetching release details from $script:ReleasesApiUrl; Filters: {Prerelease=$script:Prerelease; Version~=$script:WinGetVersion}"
try {
    $script:WinGetReleaseDetails = Get-Release -GitHubToken $script:GitHubToken
}
catch {
    Write-Error "Unable to obtain WinGet release metadata. $($_.Exception.Message)" -ErrorAction Continue
    Invoke-CleanExit -ExitCode 1
}
if (!$script:WinGetReleaseDetails) {
    Write-Error -Category ObjectNotFound 'No WinGet releases found matching criteria' -ErrorAction Continue
    Invoke-CleanExit -ExitCode 1
}
if (!$script:WinGetReleaseDetails.assets) {
    Write-Error -Category ResourceUnavailable 'Could not fetch WinGet CLI release assets' -ErrorAction Continue
    Invoke-CleanExit -ExitCode 1
}

Write-Verbose 'Parsing Release Information'
# Parse the needed URLs out of the release. It is entirely possible that these could end up being $null
$script:AppInstallerMsixShaDownloadUrl = $script:WinGetReleaseDetails.assets.Where({ $_.name -eq "$script:AppInstallerPFN.txt" }).browser_download_url
$script:AppInstallerMsixDownloadUrl = $script:WinGetReleaseDetails.assets.Where({ $_.name -eq $script:AppInstallerMsixFileName }).browser_download_url
$script:DependenciesShaDownloadUrl = $script:WinGetReleaseDetails.assets.Where({ $_.name -eq "$script:DependenciesBaseName.txt" }).browser_download_url
$script:DependenciesZipDownloadUrl = $script:WinGetReleaseDetails.assets.Where({ $_.name -eq $script:DependenciesZipFileName }).browser_download_url
Write-Debug @"

    AppInstallerMsixShaDownloadUrl = $script:AppInstallerMsixShaDownloadUrl
    AppInstallerMsixDownloadUrl = $script:AppInstallerMsixDownloadUrl
    DependenciesShaDownloadUrl = $script:DependenciesShaDownloadUrl
    DependenciesZipDownloadUrl = $script:DependenciesZipDownloadUrl
"@

# Parse out the version
$script:AppInstallerReleaseTag = $script:WinGetReleaseDetails.tag_name
$script:AppInstallerParsedVersion = [System.Version]($script:AppInstallerReleaseTag -replace '(^v)|(-preview$)')
Write-Debug "Using Release version $script:AppinstallerReleaseTag ($script:AppInstallerParsedVersion)"

# Get the hashes for the files that change with each release version
Write-Verbose 'Fetching file hash information'
$script:AppInstallerMsixHash = Get-RemoteContent -URL $script:AppInstallerMsixShaDownloadUrl -Raw
$script:DependenciesZipHash = Get-RemoteContent -URL $script:DependenciesShaDownloadUrl -Raw
Write-Debug @"

    AppInstallerMsixHash = $script:AppInstallerMsixHash
    DependenciesZipHash = $script:DependenciesZipHash
"@

# Set the folder for the files that change with each release version
$script:AppInstallerReleaseAssetsFolder = Join-Path -Path (Join-Path -Path $script:AppInstallerDataFolder -ChildPath 'bin') -ChildPath $script:AppInstallerReleaseTag

# Build the dependency information
Write-Verbose 'Building Dependency List'
$script:AppInstallerDependencies = @()
if ($script:AppInstallerParsedVersion -ge [System.Version]'1.9.25180') {
    # As of WinGet 1.9.25180, VCLibs no longer publishes to the public URL and must be downloaded from the WinGet release
    # Add the Zip file from the release to the dependencies
    Write-Debug "Adding $script:DependenciesZipFileName to dependency list"
    $script:AppInstallerDependencies += @{
        DownloadUrl = $script:DependenciesZipDownloadUrl
        Checksum    = $script:DependenciesZipHash
        Algorithm   = 'SHA256'
        SaveTo      = (Join-Path -Path $script:AppInstallerReleaseAssetsFolder -ChildPath $script:DependenciesZipFileName)
    }
}
else {
    $script:DependencySource = [DependencySources]::Legacy
    # Add the VCLibs to the dependencies
    Write-Debug 'Adding VCLibs UWP to dependency list'
    $script:AppInstallerDependencies += @{
        DownloadUrl = $script:VcLibsDownloadUrl
        Checksum    = $script:VcLibsHash
        Algorithm   = 'SHA256'
        SaveTo      = (Join-Path -Path $script:DependenciesCacheFolder -ChildPath 'Microsoft.VCLibs.Desktop.x64.appx')
    }
    if ($script:UseNuGetForMicrosoftUIXaml) {
        # Add the NuGet file to the dependencies
        Write-Debug 'Adding Microsoft.UI.Xaml (NuGet) to dependency list'
        $script:AppInstallerDependencies += @{
            DownloadUrl = $script:UiLibsDownloadUrl_NuGet
            Checksum    = $script:UiLibsHash_NuGet
            Algorithm   = 'SHA256'
            SaveTo      = (Join-Path -Path $script:DependenciesCacheFolder -ChildPath 'Microsoft.UI.Xaml.zip')
        }
    }
    # As of WinGet 1.7.10514 (https://github.com/microsoft/winget-cli/pull/4218), the dependency on uiLibsUwP was bumped from version 2.7.3 to version 2.8.6
    elseif ($script:AppInstallerParsedVersion -lt [System.Version]'1.7.10514') {
        # Add Xaml 2.7 to the dependencies
        Write-Debug 'Adding Microsoft.UI.Xaml (v2.7) to dependency list'
        $script:AppInstallerDependencies += @{
            DownloadUrl = $script:UiLibsDownloadUrl_v2_7
            Checksum    = $script:UiLibsHash_v2_7
            Algorithm   = 'SHA256'
            SaveTo      = (Join-Path -Path $script:DependenciesCacheFolder -ChildPath 'Microsoft.UI.Xaml.2.7.x64.appx')
        }
    }
    else {
        # Add Xaml 2.8 to the dependencies
        Write-Debug 'Adding Microsoft.UI.Xaml (v2.8) to dependency list'
        $script:AppInstallerDependencies += @{
            DownloadUrl = $script:UiLibsDownloadUrl_v2_8
            Checksum    = $script:UiLibsHash_v2_8
            Algorithm   = 'SHA256'
            SaveTo      = (Join-Path -Path $script:DependenciesCacheFolder -ChildPath 'Microsoft.UI.Xaml.2.8.x64.appx')
        }
    }
}

# Add WinGet as a dependency for itself
# This seems weird, but it's the easiest way to ensure that it is downloaded and has the right hash
Write-Debug "Adding $script:AppInstallerMsixFileName ($script:AppInstallerReleaseTag) to dependency list"
$script:AppInstallerDependencies += @{
    DownloadUrl = $script:AppInstallerMsixDownloadUrl
    Checksum    = $script:AppInstallerMsixHash
    Algorithm   = 'SHA256'
    SaveTo      = (Join-Path -Path $script:AppInstallerReleaseAssetsFolder -ChildPath $script:AppInstallerMsixFileName)
}

# If the PowerShell Module will be used, destroy the dependency list that was just created
# This is cleaner than adding if statements everywhere to try and handle this flag.
# Since the time it takes to build the dependency tree is minimal, don't worry about performance yet
if ($script:UsePowerShellModuleForInstall) {
    $script:AppInstallerDependencies = @()
}

# Process the dependency list
Write-Information '--> Checking Dependencies'
foreach ($dependency in $script:AppInstallerDependencies) {
    # On a clean install, remove the existing files
    if ($Clean) { Invoke-FileCleanup -FilePaths $dependency.SaveTo }

    # If the hash doesn't match, the dependency needs to be re-downloaded
    # If the file doesn't exist on the system, the hashes will not match since $null != ''
    Write-Verbose "Checking the hash of $($dependency.SaveTo)"
    if (!(Test-FileChecksum -ExpectedChecksum $dependency.Checksum -Path $dependency.SaveTo -Algorithm $dependency.Algorithm)) {
        if (!(Initialize-Folder $($dependency.SaveTo | Split-Path))) { throw "Could not create folder for caching $($dependency.DownloadUrl)" } # The folder needs to be present, otherwise the WebClient request will fail
        Write-Information "  - Downloading $($dependency.DownloadUrl)"
        Get-RemoteContent -URL $dependency.DownloadUrl -OutputPath $dependency.SaveTo -ErrorAction SilentlyContinue | Out-Null
    }

    # If the hash didn't match, remove the item so the sandbox can fall-back to using the PowerShell module
    if (!(Test-FileChecksum -ExpectedChecksum $dependency.Checksum -Path $dependency.SaveTo -Algorithm $dependency.Algorithm)) {
        $script:UsePowerShellModuleForInstall = $true
        Write-Debug "Hashes did not match; Expected $($dependency.Checksum), Received $((Get-FileHash $dependency.SaveTo -Algorithm $dependency.Algorithm -ErrorAction Continue).Hash)"
        Remove-Item $dependency.SaveTo -Force | Out-Null
        # Continue on these errors because the PowerShell module will be used instead
        Write-Error -Category SecurityError 'Dependency hash does not match the downloaded file' -ErrorAction Continue
        Write-Error -Category SecurityError 'Please open an issue referencing this error at https://bit.ly/WinGet-SandboxTest-Needs-Update' -ErrorAction Continue
        break # Skip processing further dependencies, since the PowerShell Module will be used
    }
}

# Kill the active running sandbox, if it exists, otherwise the test data folder can't be removed
Stop-NamedProcess -ProcessName 'WindowsSandboxClient'
Stop-NamedProcess -ProcessName 'WindowsSandboxRemoteSession'
Write-Host '--> Ensuring previous sandbox instances are closed. Waiting...'
Start-Sleep -Seconds 5 # Wait for the lock on the file to be released

# Remove the test data folder if it exists. We will rebuild it with new test data
Write-Verbose 'Cleaning up previous test data'
try {
    Invoke-FileCleanup -FilePaths $script:TestDataFolder
} catch {
    # If we can't remove the folder itself (e.g., due to locks), try to remove just the contents
    Write-Warning "Could not remove test data folder, attempting to clear contents instead"
    try {
        if (Test-Path $script:TestDataFolder) {
            Get-ChildItem -Path $script:TestDataFolder -Recurse -Force | Remove-Item -Force -Recurse -ErrorAction Stop
            Write-Verbose 'Test data folder contents cleared successfully'
        }
    } catch {
        Write-Error -Category ResourceUnavailable "Could not clean test data folder at $script:TestDataFolder" -ErrorAction Continue
        Invoke-CleanExit -ExitCode 5
    }
}

# Create the paths if they don't exist
foreach ($folder in @($script:InputFolder, $script:LogsFolder)) {
    if (!(Initialize-Folder $folder)) { throw 'Could not create folder for mapping files into the sandbox' }
}
if (!(Initialize-Folder $script:DependenciesCacheFolder)) { throw 'Could not create folder for caching dependencies' }

# Set Experimental Features to be Enabled, If requested
if ($EnableExperimentalFeatures) {
    Write-Debug 'Setting Experimental Features to Enabled'
    $experimentalFeatures = @($script:SandboxWinGetSettings.experimentalFeatures.Keys)
    foreach ($feature in $experimentalFeatures) {
        $script:SandboxWinGetSettings.experimentalFeatures[$feature] = $true
    }
}

# Copy files to the input folder that will be mapped into the sandbox
Write-Verbose "Copying assets into $script:InputFolder"
if ($Manifest) { Copy-Item -Path $Manifest -Destination $script:InputFolder -Recurse -ErrorAction SilentlyContinue }
$script:SandboxWinGetSettings | ConvertTo-Json | Out-File -FilePath (Join-Path -Path $script:InputFolder -ChildPath 'settings.json') -Encoding ascii
foreach ($dependency in $script:AppInstallerDependencies) { Copy-Item -Path $dependency.SaveTo -Destination $script:InputFolder -ErrorAction SilentlyContinue }

# Create a script file from the script parameter
if (-Not [String]::IsNullOrWhiteSpace($Script)) {
    Write-Verbose "Creating script file from 'Script' argument"
    $Script | Out-File -Path (Join-Path $script:InputFolder -ChildPath 'BoundParameterScript.ps1')
}

# Create the bootstrapping script
Write-Verbose 'Creating the script for bootstrapping the sandbox'
@"
function Update-EnvironmentVariables {
    foreach(`$level in "Machine","User") {
        [Environment]::GetEnvironmentVariables(`$level).GetEnumerator() | % {
            # For Path variables, append the new values, if they're not already in there
            if(`$_.Name -match '^Path$') {
                `$_.Value = (`$((Get-Content "Env:`$(`$_.Name)") + ";`$(`$_.Value)") -split ';' | Select -unique) -join ';'
            }
          `$_
        } | Set-Content -Path { "Env:`$(`$_.Name)" }
    }
}

function Get-ARPTable {
    `$registry_paths = @('HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*','HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKCU:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*')
    return Get-ItemProperty `$registry_paths -ErrorAction SilentlyContinue |
        Where-Object { `$_.DisplayName -and (-not `$_.SystemComponent -or `$_.SystemComponent -ne 1 ) } |
        Select-Object DisplayName, DisplayVersion, Publisher, @{N='ProductCode'; E={`$_.PSChildName}}, @{N='Scope'; E={if(`$_.PSDrive.Name -eq 'HKCU') {'User'} else {'Machine'}}}
}

# The input is mapped read-only, so unpack and install from a copy inside the sandbox
Copy-Item -Path '$($script:SandboxInputFolder)' -Destination '$($script:SandboxWorkingDirectory)' -Recurse
Push-Location '$($script:SandboxWorkingDirectory)'
Write-Host @'
--> Installing WinGet
'@
`$ProgressPreference = 'SilentlyContinue'

try {
    if ($([int]$script:UsePowerShellModuleForInstall)) { throw } # Using exceptions for control logic is generally not preferred, but is done here to keep things clean and readable
    Get-ChildItem -Filter '*.zip' | Expand-Archive
    Get-ChildItem -Recurse -Filter '*.appx' | Where-Object {`$_.FullName -match 'x64'} | Add-AppxPackage -ErrorAction Stop
    # This path is set explicitly instead of using Get-ChildItem as an error prevention measure
    Add-AppxPackage './$($script:AppInstallerPFN).msixbundle' -ErrorAction Stop
} catch {
  Write-Host -ForegroundColor Red 'Could not install from cached packages. Falling back to Repair-WinGetPackageManager cmdlet'
  try {
    Install-PackageProvider -Name NuGet -Force | Out-Null
    Install-Module -Name Microsoft.WinGet.Client -Force -Repository PSGallery | Out-Null
  } catch {
    throw "Microsoft.Winget.Client was not installed successfully"
  } finally {
    # Check to be sure it acutally installed
    if (-not(Get-Module -ListAvailable -Name Microsoft.Winget.Client)) {
      throw "Microsoft.Winget.Client was not found. Check that the Windows Package Manager PowerShell module was installed correctly."
    }
  }
  Repair-WinGetPackageManager -Version $($script:AppInstallerReleaseTag)
}

Write-Host @'
--> Disabling safety warning when running installers
'@
New-Item -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\Associations' | Out-Null
New-ItemProperty -Path 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Policies\Associations' -Name 'ModRiskFileTypes' -Type 'String' -Value '.bat;.exe;.reg;.vbs;.chm;.msi;.js;.cmd' | Out-Null

Write-Host @'
Tip: you can type 'Update-EnvironmentVariables' to update your environment variables, such as after installing a new software.
'@

Write-Host @'

--> Configuring Winget
'@
winget settings --Enable LocalManifestFiles
winget settings --Enable LocalArchiveMalwareScanOverride
Get-ChildItem -Filter 'settings.json' | Copy-Item -Destination C:\Users\WDAGUtilityAccount\AppData\Local\Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\settings.json
Set-WinHomeLocation -GeoID $($script:HostGeoID)

`$manifestFolder = (Get-ChildItem `$pwd -Directory).Where({Get-ChildItem `$_ -Filter '*.yaml'}).FullName | Select-Object -First 1
if (`$manifestFolder) {
    Write-Host @"

--> Installing the Manifest `$(`$manifestFolder | Split-Path -Leaf)

`"@
    
    `$LogsFolder = '$($script:SandboxLogsFolder)'
    
    # Capture ARP entries before installation
    `$originalARP = Get-ARPTable
    `$originalARP | Export-Csv -Path (Join-Path `$LogsFolder 'ARP_Before.csv') -NoTypeInformation
    `$originalARP | ConvertTo-Json | Out-File -FilePath (Join-Path `$LogsFolder 'ARP_Before.json') -Encoding utf8
    
    winget install -m `$manifestFolder --accept-package-agreements --verbose-logs --ignore-local-archive-malware-scan --dependency-source winget $WinGetOptions
    `$installExitCode = `$LASTEXITCODE
    Write-Host "winget install exited with code `$installExitCode"

    Write-Host @'

--> Refreshing environment variables
'@
    Update-EnvironmentVariables

    Write-Host @'

--> Comparing ARP Entries
'@
    `$newARP = Get-ARPTable
    `$newARP | Export-Csv -Path (Join-Path `$LogsFolder 'ARP_After.csv') -NoTypeInformation
    `$newARP | ConvertTo-Json | Out-File -FilePath (Join-Path `$LogsFolder 'ARP_After.json') -Encoding utf8
    
    # @() guards against a null table (a clean sandbox can report zero ARP entries, which
    # makes Compare-Object throw); '<=' keeps only entries the install actually added.
    `$arpDifference = Compare-Object @(`$newARP) @(`$originalARP) -Property DisplayName,DisplayVersion,Publisher,ProductCode,Scope |
        Where-Object { `$_.SideIndicator -eq '<=' } | Select-Object -Property * -ExcludeProperty SideIndicator
    `$arpDifference | Format-Table
    `$arpDifference | Export-Csv -Path (Join-Path `$LogsFolder 'ARP_Differences.csv') -NoTypeInformation
    `$arpDifference | ConvertTo-Json | Out-File -FilePath (Join-Path `$LogsFolder 'ARP_Differences.json') -Encoding utf8
    
    Write-Host @'

--> Copying WinGet logs
'@
    `$WingetLogDir = Join-Path `$env:LOCALAPPDATA 'Packages\Microsoft.DesktopAppInstaller_8wekyb3d8bbwe\LocalState\DiagOutputDir'
    if (Test-Path `$WingetLogDir) {
        `$WingetLogsDestination = Join-Path `$LogsFolder 'WinGetLogs'
        Copy-Item -Path `$WingetLogDir -Destination `$WingetLogsDestination -Recurse -Force
        Write-Host "Copied WinGet logs to: `$WingetLogsDestination"
    } else {
        Write-Host "WinGet log directory not found at: `$WingetLogDir"
    }
    
    Write-Host @'

--> Creating completion marker
'@
    # Create a FINISHED file to signal completion and report the result. The host closes
    # the sandbox as soon as the file exists, so it must appear with its content.
    `$pendingMarker = Join-Path `$LogsFolder 'FINISHED.tmp'
    "INSTALL_EXIT_CODE=`$installExitCode" | Out-File -FilePath `$pendingMarker -Encoding utf8
    Move-Item -Path `$pendingMarker -Destination (Join-Path `$LogsFolder 'FINISHED')
    Write-Host "Installation and logging complete. You can now close the sandbox."
}

`$BoundParameterScript = Get-ChildItem -Filter 'BoundParameterScript.ps1'
if (`$BoundParameterScript) {
    Write-Host @'

--> Running the following script: {
`$(Get-Content -Path `$BoundParameterScript.FullName)
}

'@
& `$BoundParameterScript.FullName
}

Pop-Location
"@ | Out-File -FilePath $(Join-Path -Path $script:InputFolder -ChildPath "$script:ScriptName.ps1")

# Create the WSB file
# Although this could be done using the native XML processor, it's easier to just write the content directly as a string
Write-Verbose 'Creating WSB file for launching the sandbox'
@"
<Configuration>
  <Networking>Enable</Networking>
  <ClipboardRedirection>Disable</ClipboardRedirection>
  <PrinterRedirection>Disable</PrinterRedirection>
  <AudioInput>Disable</AudioInput>
  <VideoInput>Disable</VideoInput>
  <MappedFolders>
    <MappedFolder>
      <HostFolder>$($script:InputFolder)</HostFolder>
      <SandboxFolder>$($script:SandboxInputFolder)</SandboxFolder>
      <ReadOnly>true</ReadOnly>
    </MappedFolder>
    <MappedFolder>
      <HostFolder>$($script:LogsFolder)</HostFolder>
      <SandboxFolder>$($script:SandboxLogsFolder)</SandboxFolder>
      <ReadOnly>false</ReadOnly>
    </MappedFolder>
  </MappedFolders>
  <LogonCommand>
  <Command>PowerShell Start-Process PowerShell -WindowStyle Maximized -WorkingDirectory '$($script:SandboxInputFolder)' -ArgumentList '-ExecutionPolicy Bypass -NoExit -NoLogo -File $($script:SandboxBootstrapFile)'</Command>
  </LogonCommand>
</Configuration>
"@ | Out-File -FilePath $script:ConfigurationFile

Write-Information @"
--> Starting Windows Sandbox, and:
    - Mounting the following directories:
      - $($script:InputFolder) as read-only
      - $($script:LogsFolder) as read-and-write
    - Installing WinGet
    - Configuring Winget
"@

if (-Not [String]::IsNullOrWhiteSpace($Manifest)) {
    Write-Information @"
      - Installing the Manifest $(Split-Path $Manifest -Leaf)
      - Refreshing environment variables
      - Comparing ARP Entries
"@
}

if (-Not [String]::IsNullOrWhiteSpace($Script)) {
    Write-Information @"
      - Running the following script: {
$Script
}
"@
}

Write-Verbose "Invoking the sandbox using $script:ConfigurationFile"
#WindowsSandbox $script:ConfigurationFile
Start-Process -FilePath "WindowsSandbox.exe" -ArgumentList "`"$script:ConfigurationFile`"" -WindowStyle Normal
# Wait for the sandbox to start
Start-Sleep -Seconds 5

# Wait for sandbox to complete with timeout
Write-Information "--> Waiting for sandbox installation to complete..."
$LogsFolder = $script:LogsFolder
$FinishedFile = Join-Path $LogsFolder 'FINISHED'
$TimeoutSeconds = 900 # 15 minutes
$ElapsedSeconds = 0
$CheckIntervalSeconds = 2

$isCiEnvironment = ($env:CI -eq 'true') -or ($env:GITHUB_ACTIONS -eq 'true') -or ($env:TF_BUILD -eq 'true')
$canPrompt = [Environment]::UserInteractive -and -not [Console]::IsInputRedirected -and -not $isCiEnvironment
$keepSandboxOpenEffective = $KeepSandboxOpen.IsPresent -or $canPrompt

# Without a manifest nothing reports completion; the sandbox is opened for manual use
if (-not $Manifest) { Invoke-CleanExit -ExitCode 0 }

$sandboxCompleted = $false
while ($ElapsedSeconds -lt $TimeoutSeconds) {
    if (Test-Path -LiteralPath $FinishedFile) {
        Write-Information "--> Sandbox installation completed successfully"
        $sandboxCompleted = $true

        if ($keepSandboxOpenEffective) {
            # The logs folder is a read-write mapped folder, so all results are
            # already on the host - the sandbox only needs to stay alive for
            # manual inspection of the machine state.
            Write-Host "--> Sandbox left open for inspection. Logs stream live to: $LogsFolder" -ForegroundColor Yellow
            if ($canPrompt) {
                Read-Host '--> Look around in the sandbox, then press ENTER to close it'
                Write-Information "--> Closing Windows Sandbox"
                Stop-NamedProcess -ProcessName 'WindowsSandboxClient'
                Stop-NamedProcess -ProcessName 'WindowsSandboxRemoteSession'
                Start-Sleep -Seconds 20 # Allow time for the sandbox to close gracefully
            }
            else {
                Write-Host '--> Close the sandbox window when done; all state is discarded on close.' -ForegroundColor Yellow
            }
        }
        else {
            # Kill the sandbox processes now that installation is complete
            Write-Information "--> Closing Windows Sandbox"
            Stop-NamedProcess -ProcessName 'WindowsSandboxClient'
            Stop-NamedProcess -ProcessName 'WindowsSandboxRemoteSession'
            Start-Sleep -Seconds 20 # Allow time for the sandbox to close gracefully
        }

        break
    }
    
    Start-Sleep -Seconds $CheckIntervalSeconds
    $ElapsedSeconds += $CheckIntervalSeconds
    
    # Show progress every 10 seconds
    if ($ElapsedSeconds % 10 -eq 0) {
        Write-Verbose "Waiting for completion... ($ElapsedSeconds/$TimeoutSeconds seconds elapsed)"
    }
}

if (-not $sandboxCompleted) {
    Write-Warning @"
Timeout waiting for sandbox to complete after $TimeoutSeconds seconds.

This could mean:
  1. The installation is taking longer than expected
  2. The sandbox was closed before the installation completed
  3. An error occurred during the installation process

Partial logs: $LogsFolder
"@

    # Stop the installer before its output is read
    if (-not $keepSandboxOpenEffective) {
        Stop-NamedProcess -ProcessName 'WindowsSandboxClient'
        Stop-NamedProcess -ProcessName 'WindowsSandboxRemoteSession'
        Start-Sleep -Seconds 20 # Allow time for the sandbox to close gracefully
    }
}

$removedLinks = @(Remove-SandboxLogLinks -LogsFolder $LogsFolder)

# The report prints text that the installer controls, so keep the runner from
# interpreting any of it as workflow commands.
$resumeToken = [guid]::NewGuid().ToString('N')
if ($env:GITHUB_ACTIONS -eq 'true') { Write-Host "::stop-commands::$resumeToken" }
try {
    & (Join-Path $PSScriptRoot 'Invoke-SandboxLogValidation.ps1') -LogFolder $LogsFolder
}
catch {
    Write-Warning "Could not analyze the sandbox logs: $($_.Exception.Message)"
}
finally {
    if ($env:GITHUB_ACTIONS -eq 'true') { Write-Host "::${resumeToken}::" }
}

$installResult = Get-SandboxInstallResult -LogsFolder $LogsFolder
if ($removedLinks.Count -gt 0) {
    $installResult.Passed = $false
    $installResult.Reason = "The installer left $($removedLinks.Count) link(s) in the logs folder."
}

if (-not $installResult.Passed) {
    Write-Error "Sandbox validation failed: $($installResult.Reason)" -ErrorAction Continue
    Invoke-CleanExit -ExitCode 6
}

Write-Host "Sandbox validation passed: $($installResult.Reason)"
Invoke-CleanExit -ExitCode 0
