# build-msi.ps1
#
# Build the smartctl_exporter Windows MSI (WiX v3). Repeatable: builds the
# windows/amd64 binary, downloads the pinned WiX toolset when necessary, links
# the MSI, writes a .sha256 file, and optionally validates the package without
# installing it.
#
# Usage (PowerShell 5.1+ or pwsh):
#   .\scripts\build-msi.ps1
#   .\scripts\build-msi.ps1 -Version 0.15-1 -Validate
#   .\scripts\build-msi.ps1 -SkipBuild -BinaryPath .build\smartctl_exporter.exe
#
# The script never runs msiexec /i, so it does not register the service or
# modify the machine. -Validate uses an administrative install (msiexec /a),
# which only extracts the payload for inspection.

[CmdletBinding()]
param(
    [string]$Version = '',
    [string]$BinaryPath = '',
    [string]$OutputDir = '',
    [string]$SmartctlPath = 'C:\Program Files\smartmontools\bin\smartctl.exe',
    [string]$WixDir = '',
    [switch]$SkipBuild,
    [switch]$Validate
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $repoRoot '.build'
}
$OutputDir = [System.IO.Path]::GetFullPath($OutputDir)

if ([string]::IsNullOrWhiteSpace($Version)) {
    $versionFile = Join-Path $repoRoot 'VERSION'
    if (-not (Test-Path $versionFile)) {
        throw "VERSION file not found: $versionFile"
    }
    $Version = (Get-Content $versionFile -Raw).Trim()
}

# Fork versions are <upstream>-<revision>, e.g. 0.15-1 (upstream 0.15.0 plus
# fork revision 1). MSI ProductVersion must be purely numeric, so the revision
# is mapped to the build digit: 0.15-1 -> 0.15.1, 0.15-2 -> 0.15.2,
# 0.16-1 -> 0.16.1. Revisions above 65535 are not supported (MSI build limit).
$binaryVersion = $Version
if ($Version -match '^(\d+)\.(\d+)-(\d+)$') {
    $major, $minor, $msiBuild = [int]$Matches[1], [int]$Matches[2], [int]$Matches[3]
    $msiVersion = "$major.$minor.$msiBuild"
} elseif ($Version -match '^(\d+)\.(\d+)\.(\d+)$') {
    # Plain upstream version: use it as-is.
    $major, $minor, $msiBuild = [int]$Matches[1], [int]$Matches[2], [int]$Matches[3]
    $msiVersion = $Version
} else {
    throw "Version must be <upstream>-<revision> (e.g. 0.15-1) or numeric x.y.z, got '$Version'."
}
if ($major -gt 255 -or $minor -gt 255 -or $msiBuild -gt 65535) {
    throw "MSI ProductVersion out of range: $msiVersion"
}
Write-Host "Fork version $binaryVersion maps to MSI ProductVersion $msiVersion"

$binary = if ([string]::IsNullOrWhiteSpace($BinaryPath)) {
    Join-Path $OutputDir "smartctl_exporter-$Version.windows-amd64.exe"
} else {
    [System.IO.Path]::GetFullPath($BinaryPath)
}

function Write-Step([string]$Message) {
    Write-Host "==> $Message"
}

# ---------------------------------------------------------------------------
# 1. Build the Windows binary.
# ---------------------------------------------------------------------------
if (-not $SkipBuild) {
    Write-Step "Building windows/amd64 binary (version $Version)"
    New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

    $revision = 'unknown'
    $branch = 'unknown'
    $date = (Get-Date).ToString('yyyyMMdd-HH:mm:ss')
    Push-Location $repoRoot
    try {
        $revision = (& git rev-parse --short HEAD 2>$null | Out-String).Trim()
        $branch = (& git rev-parse --abbrev-ref HEAD 2>$null | Out-String).Trim()
    } catch {
        Write-Warning "git metadata unavailable: $_"
    } finally {
        Pop-Location
    }

    $ldflags = @(
        '-s', '-w',
        "-X github.com/prometheus/common/version.Version=$Version",
        "-X github.com/prometheus/common/version.Revision=$revision",
        "-X github.com/prometheus/common/version.Branch=$branch",
        "-X github.com/prometheus/common/version.BuildDate=$date"
    ) -join ' '

    $oldGoos, $oldGoarch, $oldCgo = $env:GOOS, $env:GOARCH, $env:CGO_ENABLED
    $env:GOOS, $env:GOARCH, $env:CGO_ENABLED = 'windows', 'amd64', '0'
    Push-Location $repoRoot
    try {
        & go build -trimpath -ldflags $ldflags -o $binary .
        if ($LASTEXITCODE -ne 0) {
            throw "go build failed with exit code $LASTEXITCODE"
        }
    } finally {
        Pop-Location
        $env:GOOS, $env:GOARCH, $env:CGO_ENABLED = $oldGoos, $oldGoarch, $oldCgo
    }
} elseif (-not (Test-Path $binary)) {
    throw "SkipBuild was set but the binary does not exist: $binary"
}
Write-Host "    binary: $binary"

# ---------------------------------------------------------------------------
# 2. Resolve the WiX v3 toolset (PATH, local cache, or pinned download).
# ---------------------------------------------------------------------------
$wixZipUrl = 'https://github.com/wixtoolset/wix3/releases/download/wix3112rtm/wix311-binaries.zip'
$wixZipSha = '2C1888D5D1DBA377FC7FA14444CF556963747FF9A0A289A3599CF09DA03B9E2E'

function Resolve-WixDir {
    param([string]$ExplicitDir)
    if (-not [string]::IsNullOrWhiteSpace($ExplicitDir)) {
        if (-not (Test-Path (Join-Path $ExplicitDir 'candle.exe'))) {
            throw "WiX candle.exe not found in $ExplicitDir"
        }
        return [System.IO.Path]::GetFullPath($ExplicitDir)
    }
    $onPath = Get-Command candle.exe -ErrorAction SilentlyContinue
    if ($onPath) {
        return Split-Path -Parent $onPath.Source
    }
    $cache = Join-Path $repoRoot '.build\tools\wix311'
    if (Test-Path (Join-Path $cache 'candle.exe')) {
        return $cache
    }

    Write-Step "Downloading WiX v3.11 toolset to .build/tools"
    $toolsDir = Join-Path $repoRoot '.build\tools'
    New-Item -ItemType Directory -Force -Path $toolsDir | Out-Null
    $zip = Join-Path $toolsDir 'wix311-binaries.zip'
    Invoke-WebRequest -Uri $wixZipUrl -OutFile $zip -UseBasicParsing
    $hash = (Get-FileHash $zip -Algorithm SHA256).Hash.ToUpper()
    if ($hash -ne $wixZipSha) {
        Remove-Item $zip -Force -ErrorAction SilentlyContinue
        throw "WiX download checksum mismatch: got $hash, want $wixZipSha"
    }
    if (Test-Path $cache) {
        Remove-Item $cache -Recurse -Force
    }
    Expand-Archive -Path $zip -DestinationPath $cache -Force
    Remove-Item $zip -Force
    return $cache
}

$wix = Resolve-WixDir $WixDir
$candle = Join-Path $wix 'candle.exe'
$light = Join-Path $wix 'light.exe'
Write-Host "    wix: $wix"

# ---------------------------------------------------------------------------
# 3. Compile and link the MSI.
# ---------------------------------------------------------------------------
$wxs = Join-Path $repoRoot 'packaging\windows\smartctl_exporter.wxs'
$intermediate = Join-Path $OutputDir 'wix'
New-Item -ItemType Directory -Force -Path $intermediate | Out-Null

$wixobj = Join-Path $intermediate 'smartctl_exporter.wixobj'
$msi = Join-Path $OutputDir "smartctl_exporter-$Version.windows-amd64.msi"

Write-Step 'Compiling WiX source'
& $candle -nologo -arch x64 -out $wixobj `
    "-dProductVersion=$msiVersion" `
    "-dSourceBinary=$binary" `
    "-dSmartctlPath=$SmartctlPath" `
    $wxs
if ($LASTEXITCODE -ne 0) {
    throw "candle failed with exit code $LASTEXITCODE"
}

Write-Step 'Linking MSI'
& $light -nologo -out $msi -b $repoRoot $wixobj
if ($LASTEXITCODE -ne 0) {
    throw "light failed with exit code $LASTEXITCODE"
}

$msiHash = (Get-FileHash $msi -Algorithm SHA256).Hash
$shaFile = "$msi.sha256"
"$($msiHash.ToLower())  $(Split-Path -Leaf $msi)" | Set-Content -Path $shaFile -Encoding ASCII

Write-Host ''
Write-Host "MSI:    $msi"
Write-Host "SHA256: $msiHash"
Write-Host "Sums:   $shaFile"

# ---------------------------------------------------------------------------
# 4. Optional structural validation (no installation).
# ---------------------------------------------------------------------------
function Open-MsiDatabase([string]$Path) {
    $installer = New-Object -ComObject WindowsInstaller.Installer
    return $installer.OpenDatabase($Path, 0)
}

function Get-MsiRows($Database, [string]$Query, [string[]]$Columns) {
    $view = $Database.OpenView($Query)
    try {
        [void]$view.Execute()
        $rows = New-Object System.Collections.ArrayList
        while ($true) {
            $record = $view.Fetch()
            if (-not $record) { break }
            $row = [ordered]@{}
            for ($i = 1; $i -le $Columns.Count; $i++) {
                # Record.FieldCount is not exposed through PowerShell COM late
                # binding, so the column list is supplied by the caller.
                $row[$Columns[$i - 1]] = $record.StringData($i)
            }
            [void]$rows.Add([pscustomobject]$row)
            [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($record)
        }
        return @($rows)
    } finally {
        [void]$view.Close()
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($view)
    }
}

if ($Validate) {
    Write-Step 'Validating MSI structure'

    $db = Open-MsiDatabase $msi
    try {
        $serviceInstall = @(Get-MsiRows $db 'SELECT Name, StartType, StartName, Arguments FROM ServiceInstall' @('Name', 'StartType', 'StartName', 'Arguments'))
        if ($serviceInstall.Count -ne 1) {
            throw "expected 1 ServiceInstall row, found $($serviceInstall.Count)"
        }
        $svc = $serviceInstall[0]
        Write-Host "    ServiceInstall: Name=$($svc.Name) StartType=$($svc.StartType) StartName=$($svc.StartName)"
        Write-Host "                    Arguments=$($svc.Arguments)"
        if ($svc.Name -ne 'smartctl_exporter') { throw "unexpected service name: $($svc.Name)" }
        if ($svc.StartType -ne '2') { throw "service StartType is $($svc.StartType), want 2 (Automatic)" }
        if ($svc.Arguments -notmatch 'ata-ssd-statistics' -or $svc.Arguments -notmatch 'web.listen-address=:9633') {
            throw "service arguments are missing required flags: $($svc.Arguments)"
        }

        $serviceControl = @(Get-MsiRows $db 'SELECT Name, Event, Wait FROM ServiceControl' @('Name', 'Event', 'Wait'))
        if ($serviceControl.Count -lt 1) { throw 'no ServiceControl row; service would not be removed on uninstall' }
        foreach ($row in $serviceControl) {
            Write-Host "    ServiceControl: Name=$($row.Name) Event=$($row.Event) Wait=$($row.Wait)"
        }

        $files = @(Get-MsiRows $db 'SELECT FileName FROM File' @('FileName'))
        Write-Host "    File: $(($files | ForEach-Object { $_.FileName }) -join ', ')"
        # FileName can hold a "short|long" pair; match the long name.
        if (-not ($files | Where-Object { $_.FileName -match 'smartctl_exporter\.exe' })) {
            throw 'smartctl_exporter.exe is not in the File table'
        }

        $properties = @(Get-MsiRows $db "SELECT Value FROM Property WHERE Property='SMARTCTL_PATH'" @('Value'))
        if ($properties.Count -ne 1) { throw 'SMARTCTL_PATH property missing' }
        Write-Host "    SMARTCTL_PATH: $($properties[0].Value)"
    } finally {
        [void][System.Runtime.InteropServices.Marshal]::ReleaseComObject($db)
    }

    $extractDir = Join-Path $OutputDir 'msi-extract'
    if (Test-Path $extractDir) {
        Remove-Item $extractDir -Recurse -Force
    }
    Write-Step "Administrative install (msiexec /a) to $extractDir"
    $proc = Start-Process -FilePath 'msiexec.exe' -Wait -PassThru -ArgumentList @(
        '/a', "`"$msi`"", '/qn', "TARGETDIR=`"$extractDir`""
    )
    if ($proc.ExitCode -ne 0) {
        throw "msiexec /a failed with exit code $($proc.ExitCode)"
    }
    $extracted = Get-ChildItem -Path $extractDir -Recurse -Filter 'smartctl_exporter.exe' -ErrorAction SilentlyContinue
    if (-not $extracted) {
        throw 'administrative install did not produce smartctl_exporter.exe'
    }
    Write-Host "    extracted: $($extracted[0].FullName)"

    Write-Host 'MSI validation passed (not installed).'
}
