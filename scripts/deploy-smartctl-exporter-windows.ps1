# deploy-smartctl-exporter-windows.ps1
#
# Upgrade smartctl_exporter on a Windows node and enable the fork's ATA SSD
# endurance statistics (--smartctl.ata-ssd-statistics).
#
# The NSSM service is stopped, the current binary is backed up, the new binary
# is installed, the flag is appended to AppParameters without touching an
# existing --smartctl.path, the service is started again, and /metrics is
# checked for the ATA endurance indicator.
#
# Usage (elevated PowerShell):
#   .\deploy-smartctl-exporter-windows.ps1 -BinaryPath .\.build\smartctl_exporter.exe
#   .\deploy-smartctl-exporter-windows.ps1 -DownloadUrl https://... -ExpectedSha256 ABC...
#
# Build the binary from the repository root with:
#   GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -o .build/smartctl_exporter.exe .
#
# The script only touches the service and the install directory. It does not
# modify any repository files.

[CmdletBinding()]
param(
    [string]$ServiceName = 'smartctl_exporter',
    [string]$InstallDir = 'C:\Program Files\smartmontools\bin',
    [string]$SmartctlPath = '',
    [string]$BinaryPath = '',
    [string]$DownloadUrl = '',
    [string]$ExpectedSha256 = '',
    [string]$Nssm = 'nssm',
    [string]$MetricsUrl = 'http://localhost:9633/metrics',
    [int]$StartTimeoutSeconds = 30
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$exe = Join-Path $InstallDir 'smartctl_exporter.exe'
$newExe = "$exe.new"

function Get-RepoVersion {
    $versionFile = Join-Path $repoRoot 'VERSION'
    if (Test-Path $versionFile) {
        return (Get-Content $versionFile -Raw).Trim()
    }
    return 'unknown'
}

if ([string]::IsNullOrWhiteSpace($SmartctlPath)) {
    $SmartctlPath = Join-Path $InstallDir 'smartctl.exe'
}

if ([string]::IsNullOrWhiteSpace($BinaryPath) -and [string]::IsNullOrWhiteSpace($DownloadUrl)) {
    $BinaryPath = Join-Path $repoRoot '.build\smartctl_exporter.exe'
}

if ([string]::IsNullOrWhiteSpace($DownloadUrl) -and -not (Test-Path $BinaryPath)) {
    throw "Binary not found: $BinaryPath. Build it with GOOS=windows GOARCH=amd64 CGO_ENABLED=0 go build -o .build/smartctl_exporter.exe . or pass -DownloadUrl."
}

$service = Get-Service -Name $ServiceName -ErrorAction SilentlyContinue
if (-not $service) {
    throw "Windows service '$ServiceName' not found. Install it with NSSM before deploying."
}

$version = Get-RepoVersion
Write-Host "[1/5] Preparing smartctl_exporter (repo version $version) ..."
if (Test-Path $exe) {
    $bak = "$exe.bak-" + (Get-Date -Format 'yyyyMMddHHmmss')
    Copy-Item $exe $bak -Force
    Write-Host "      Previous binary backed up to $bak"
}

if (-not [string]::IsNullOrWhiteSpace($DownloadUrl)) {
    Invoke-WebRequest -Uri $DownloadUrl -OutFile $newExe -UseBasicParsing
} else {
    Copy-Item $BinaryPath $newExe -Force
}

if (-not [string]::IsNullOrWhiteSpace($ExpectedSha256)) {
    $hash = (Get-FileHash $newExe -Algorithm SHA256).Hash.ToUpper()
    if ($hash -ne $ExpectedSha256.ToUpper()) {
        Remove-Item $newExe -Force -ErrorAction SilentlyContinue
        throw "sha256 mismatch: got $hash, want $ExpectedSha256"
    }
    Write-Host "      sha256 verified: $hash"
} else {
    Write-Warning 'No -ExpectedSha256 supplied; skipping checksum verification.'
}

Write-Host '[2/5] Stopping service and replacing binary ...'
& $Nssm stop $ServiceName | Out-Null
if ($LASTEXITCODE -ne 0) {
    throw "nssm stop $ServiceName failed with exit code $LASTEXITCODE"
}
Move-Item -Force $newExe $exe

Write-Host '[3/5] Appending --smartctl.ata-ssd-statistics ...'
$current = (& $Nssm get $ServiceName AppParameters | Out-String).Trim()
if ($current -notmatch 'ata-ssd-statistics') {
    if ([string]::IsNullOrWhiteSpace($current)) {
        # Preserve the configured smartctl location when the service had no
        # explicit parameters.
        $current = "--smartctl.path=`"$SmartctlPath`""
    }
    & $Nssm set $ServiceName AppParameters "$current --smartctl.ata-ssd-statistics" | Out-Null
    if ($LASTEXITCODE -ne 0) {
        throw "nssm set $ServiceName AppParameters failed with exit code $LASTEXITCODE"
    }
    Write-Host "      AppParameters: $current --smartctl.ata-ssd-statistics"
} else {
    Write-Host "      --smartctl.ata-ssd-statistics already present: $current"
}

Write-Host '[4/5] Starting service ...'
& $Nssm start $ServiceName | Out-Null
$deadline = (Get-Date).AddSeconds($StartTimeoutSeconds)
do {
    Start-Sleep -Seconds 1
    $status = (& $Nssm status $ServiceName | Out-String).Trim()
} while ($status -notmatch 'SERVICE_RUNNING' -and (Get-Date) -lt $deadline)

if ($status -notmatch 'SERVICE_RUNNING') {
    throw "Service did not reach SERVICE_RUNNING within $StartTimeoutSeconds seconds (last status: $status)"
}
Write-Host "      Service status: $status"

Write-Host '[5/5] Checking /metrics ...'
try {
    $metrics = (Invoke-WebRequest -Uri $MetricsUrl -UseBasicParsing -TimeoutSec 30).Content
    $endurance = $metrics -split "`n" | Select-String 'statistic_name="Percentage Used Endurance Indicator"'
    if ($endurance) {
        Write-Host '      ATA endurance indicator found:'
        $endurance | Select-Object -First 2 | ForEach-Object { Write-Host "        $($_.Line.Trim())" }
    } else {
        Write-Warning 'Percentage Used Endurance Indicator not found (device may be NVMe/SAS or not report Device Statistics page 7).'
    }
    if ($metrics -match 'smartctl_device\{') {
        Write-Host '      smartctl_device present; scrape looks healthy.'
    } else {
        Write-Warning 'smartctl_device missing; scrape may be failing.'
    }
} catch {
    Write-Warning "Failed to read $MetricsUrl : $_"
}

Write-Host 'Deployment finished.'
