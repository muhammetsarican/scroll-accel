# Installs and controls scroll-accel on Windows 10/11. No admin rights needed.
# Keep this file ASCII: Windows PowerShell 5.1 misreads other characters.
$ErrorActionPreference = 'Stop'

$Version  = '0.1.0'
$Releases = 'https://github.com/muhammetsarican/scroll-accel/releases'
$Name     = 'scroll-accel'
$Dir      = Join-Path $env:LOCALAPPDATA $Name
$Exe      = Join-Path $Dir "$Name.exe"
$Conf     = Join-Path $Dir "$Name.conf"
$Script   = Join-Path $Dir "$Name.ps1"
$Source   = Join-Path $Dir 'ScrollAccel.cs'
$Command  = Join-Path $env:LOCALAPPDATA "Microsoft\WindowsApps\$Name.cmd"   # Already in PATH
$RunKey   = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'

$DefaultConfig = @'
# scroll-accel settings. After editing, run: scroll-accel --restart
# Times are in seconds: BUILD_GAP <= HOLD_GAP < RESET_TIMEOUT

# Multipliers to step through while scrolling fast, lowest to highest
CURVE = 1, 1, 1, 1, 1.25, 1.5, 1.75, 2, 2.3, 2.6, 3, 3.5, 4, 4.5, 5, 7, 10, 15, 20
# Top speed: cuts the curve here, or extends it if higher
MAX_MULT = 20
# Fast ticks needed to move one step along the curve (higher = slower build-up)
SLOWNESS = 3.5
# Ticks closer together than this build up speed
BUILD_GAP = 0.15
# Pauses up to this long keep the current speed
HOLD_GAP = 0.6
# After HOLD_GAP speed fades, and is back to 1x at this point
RESET_TIMEOUT = 1.5
'@

function Show-Help {
    Write-Host @'
Usage: scroll-accel [OPTION]

  --install [version]   Install this version, or a released one (e.g. --install 0.1.0), and start it (default)
  --update              Install the latest release
  --start               Start
  --stop                Stop until the next login
  --restart             Restart
  --status              Show whether it is running
  --top-speed <number>  Set the maximum multiplier (2-300, e.g. --top-speed 8)
  --slowness <number>   Set how slowly speed builds up (1-10, higher = slower)
  --default             Restore all default settings
  --uninstall           Remove the program, keep settings
  --purge               Remove everything, including settings
  --version             Show the version
  --help                Show this help
'@
}

function Stop-WithError($Message) {
    Write-Host "Error: $Message"
    exit 1
}

function Assert-Installed {
    if (-not (Test-Path $Exe) -or -not (Test-Path $Conf)) {
        Stop-WithError 'Not installed yet. Run --install first.'
    }
}

function Get-Accel {
    Get-Process -Name $Name -ErrorAction SilentlyContinue | Where-Object { $_.Path -eq $Exe }
}

function Stop-Accel {
    $running = @(Get-Accel)
    if ($running.Count) {
        $running | Stop-Process -Force
        $running | Wait-Process -Timeout 5 -ErrorAction SilentlyContinue
    }
}

function Start-Accel {
    Assert-Installed
    if (Get-Accel) { return }
    Start-Process -FilePath $Exe -WorkingDirectory $Dir
    Start-Sleep -Milliseconds 700
    if (-not (Get-Accel)) { Stop-WithError 'It did not stay running. Antivirus or Smart App Control may be blocking it.' }
}

function Install-Accel {
    New-Item -ItemType Directory -Force -Path $Dir | Out-Null
    if ($PSScriptRoot -ne $Dir) {
        Copy-Item (Join-Path $PSScriptRoot 'ScrollAccel.cs') $Source -Force
        Copy-Item $PSCommandPath $Script -Force
    }

    # The C# compiler that is part of .NET Framework, included with Windows
    $csc = 'Framework64', 'Framework' |
        ForEach-Object { Join-Path $env:WINDIR "Microsoft.NET\$_\v4.0.30319\csc.exe" } |
        Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $csc) { Stop-WithError 'The .NET Framework 4 compiler (csc.exe) was not found.' }

    # Build to a temporary name, so a failed build leaves the old version running
    $new = "$Exe.new"
    & $csc /nologo /optimize+ /target:winexe "/out:$new" $Source
    if ($LASTEXITCODE -ne 0) { Stop-WithError 'Build failed.' }
    Stop-Accel
    Move-Item $new $Exe -Force

    if (-not (Test-Path $Conf)) { Set-Content -Path $Conf -Value $DefaultConfig -Encoding Ascii }
    if (-not (Test-Path $RunKey)) { New-Item -Path $RunKey -Force | Out-Null }
    Set-ItemProperty -Path $RunKey -Name $Name -Value "`"$Exe`""
    # One line, so cmd does not look for a next line after --uninstall deletes the file
    Set-Content -Path $Command -Encoding Ascii -Value (
        '@powershell -NoProfile -ExecutionPolicy Bypass -File "%LOCALAPPDATA%\scroll-accel\scroll-accel.ps1" %* & exit /b')
    Start-Accel
    Write-Host "scroll-accel $Version is installed and running. For options, open a new terminal and run: scroll-accel --help"
}

# Downloads a released version and installs it. $Wanted: a version like 0.1.0, or 'latest'
function Install-Release($Wanted) {
    $Wanted = $Wanted -replace '^v', ''
    if ($Wanted -eq 'latest') { $url = "$Releases/latest/download/scroll-accel-windows.zip" }
    elseif ($Wanted -match '^\d+\.\d+\.\d+$') { $url = "$Releases/download/v$Wanted/scroll-accel-windows.zip" }
    else { Stop-WithError "Enter a version like 0.1.0. All versions: $Releases" }

    $temp = Join-Path ([IO.Path]::GetTempPath()) "scroll-accel-$([guid]::NewGuid())"
    New-Item -ItemType Directory -Path $temp | Out-Null
    $code = 0
    try {
        Write-Host "Downloading scroll-accel ($Wanted)..."
        $ProgressPreference = 'SilentlyContinue'   # The progress bar makes downloads very slow
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
        $zip = Join-Path $temp 'release.zip'
        try { Invoke-WebRequest -UseBasicParsing -Uri $url -OutFile $zip }
        catch { Stop-WithError "Could not download this version. Nothing was changed. All versions: $Releases" }
        Expand-Archive -Path $zip -DestinationPath $temp
        & powershell -NoProfile -ExecutionPolicy Bypass -File (Join-Path $temp 'scroll-accel.ps1') --install
        $code = $LASTEXITCODE
    }
    finally { Remove-Item $temp -Recurse -Force -ErrorAction SilentlyContinue }
    exit $code
}

function Uninstall-Accel([bool]$Purge) {
    Stop-Accel
    Remove-ItemProperty -Path $RunKey -Name $Name -ErrorAction SilentlyContinue
    Remove-Item $Exe, $Source, $Script, $Command -Force -ErrorAction SilentlyContinue
    if ($Purge) { Remove-Item $Conf, "$Conf.bak" -Force -ErrorAction SilentlyContinue }
    # Only remove the folder if nothing is left in it
    if ((Test-Path $Dir) -and -not (Get-ChildItem $Dir -Force)) { Remove-Item $Dir }
    if ($Purge) { Write-Host 'Removed, including settings.' } else { Write-Host "Removed. Settings kept: $Conf" }
}

function Set-Option($Key, $Value) {
    Assert-Installed
    $found = $false
    $lines = @(Get-Content $Conf | ForEach-Object {
        if ($_ -match "^\s*$Key\s*=") { $found = $true; "$Key = $Value" } else { $_ }
    })
    if (-not $found) { $lines += "$Key = $Value" }
    Set-Content -Path $Conf -Value $lines -Encoding Ascii
    Stop-Accel
    Start-Accel
}

$option = if ($args.Count) { [string]$args[0] } else { '--install' }
$value  = if ($args.Count -gt 1) { [string]$args[1] } else { '' }

switch ($option) {
    '--install'   { if ($value) { Install-Release $value } else { Install-Accel } }
    '--update'    { Install-Release 'latest' }
    '--start'     { Start-Accel; Write-Host 'Started.' }
    '--stop'      { Stop-Accel; Write-Host 'Stopped.' }
    '--restart'   { Stop-Accel; Start-Accel; Write-Host 'Restarted.' }
    '--status'    { if (Get-Accel) { Write-Host 'Running.' } else { Write-Host 'Not running.'; exit 3 } }
    '--top-speed' {
        if ($value -notmatch '^[1-9][0-9]{0,2}$' -or [int]$value -lt 2 -or [int]$value -gt 300) {
            Stop-WithError 'Enter a whole number from 2 to 300 (e.g. --top-speed 8).'
        }
        Set-Option 'MAX_MULT' $value
        Write-Host "Top speed set to ${value}x."
    }
    '--slowness'  {
        if ($value -notmatch '^([1-9](\.[0-9]+)?|10)$') {
            Stop-WithError 'Enter a number from 1 to 10 (e.g. --slowness 4).'
        }
        Set-Option 'SLOWNESS' $value
        Write-Host "Slowness set to $value."
    }
    '--default'   {
        Assert-Installed
        Copy-Item $Conf "$Conf.bak" -Force
        Set-Content -Path $Conf -Value $DefaultConfig -Encoding Ascii
        Stop-Accel
        Start-Accel
        Write-Host "Defaults restored. Previous settings: $Conf.bak"
    }
    '--uninstall' { Uninstall-Accel $false }
    '--purge'     { Uninstall-Accel $true }
    { $_ -in '--version', '-v' } { Write-Host "scroll-accel $Version" }
    { $_ -in '--help', '-h' } { Show-Help }
    default       { Write-Host "Unknown option: $option"; Show-Help; exit 1 }
}
