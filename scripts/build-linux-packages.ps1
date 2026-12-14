# build-linux-packages.ps1
#
# Build the fork's .deb and .rpm packages with nfpm. The script builds static
# linux/amd64 and linux/arm64 binaries, downloads a pinned nfpm binary into
# .build/tools when needed (no system installation), and writes the packages
# plus a checksum file.
#
# Usage:
#   .\scripts\build-linux-packages.ps1
#   .\scripts\build-linux-packages.ps1 -Version 0.15.3 -Validate
#   .\scripts\build-linux-packages.ps1 -SkipBuild -NfpmPath C:\tools\nfpm.exe
#
# Output names (both architectures, matching the other release artifacts):
#   smartctl-exporter-<version>.linux.<arch>.deb
#   smartctl-exporter-<version>.linux.<arch>.rpm
#
# The packages do not enable or start the systemd service; that is left to the
# administrator. See packaging/linux/smartctl_exporter.service.

[CmdletBinding()]
param(
    [string]$Version = '',
    [string]$OutputDir = '',
    [string]$NfpmPath = '',
    [string[]]$Architectures = @('amd64', 'arm64'),
    [switch]$SkipBuild,
    [switch]$Validate
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($OutputDir)) {
    $OutputDir = Join-Path $repoRoot '.build/packages'
}
$OutputDir = [System.IO.Path]::GetFullPath($OutputDir)
New-Item -ItemType Directory -Force -Path $OutputDir | Out-Null

if ([string]::IsNullOrWhiteSpace($Version)) {
    $Version = (Get-Content (Join-Path $repoRoot 'VERSION') -Raw).Trim()
}

# The fork uses plain semantic versions (for example 0.15.3). The nfpm config
# sets no release: deb reads Version 0.15.3, rpm gets its default Release 1.
if ($Version -notmatch '^\d+\.\d+\.\d+$') {
    throw "Version must be numeric x.y.z (e.g. 0.15.3), got '$Version'."
}
$pkgVersion = $Version

function Write-Step([string]$Message) {
    Write-Host "==> $Message"
}

$onWindows = [System.Environment]::OSVersion.Platform -eq 'Win32NT'

# ---------------------------------------------------------------------------
# 1. Resolve nfpm (PATH, local cache, or pinned download).
# ---------------------------------------------------------------------------
$nfpmVersion = '2.49.1'
$nfpmSha = @{
    'Windows' = '506704630D839F33CB9A11D6179CDB147A758FF14DF8DB658006F5C6E028B7DA'
    'Linux'   = '381DB5EFC5B65219F14B91AAE0493577191AC399D1108ABD5D1387A6FF900DD6'
}

function Resolve-Nfpm {
    param([string]$ExplicitPath)
    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath)) {
        if (-not (Test-Path $ExplicitPath)) { throw "nfpm not found: $ExplicitPath" }
        return [System.IO.Path]::GetFullPath($ExplicitPath)
    }
    $onPath = Get-Command nfpm -ErrorAction SilentlyContinue
    if ($onPath) { return $onPath.Source }

    $cacheDir = Join-Path $repoRoot ".build/tools/nfpm-$nfpmVersion"
    $cached = Join-Path $cacheDir $(if ($onWindows) { 'nfpm.exe' } else { 'nfpm' })
    if (Test-Path $cached) { return $cached }

    Write-Step "Downloading nfpm $nfpmVersion to .build/tools"
    $toolsDir = Join-Path $repoRoot '.build/tools'
    New-Item -ItemType Directory -Force -Path $toolsDir | Out-Null
    if ($onWindows) {
        $asset = "nfpm_${nfpmVersion}_Windows_x86_64.zip"
        $archive = Join-Path $toolsDir "nfpm-$nfpmVersion.zip"
        Invoke-WebRequest -Uri "https://github.com/goreleaser/nfpm/releases/download/v$nfpmVersion/$asset" -OutFile $archive -UseBasicParsing
        $hash = (Get-FileHash $archive -Algorithm SHA256).Hash.ToUpper()
        if ($hash -ne $nfpmSha['Windows']) {
            Remove-Item $archive -Force -ErrorAction SilentlyContinue
            throw "nfpm checksum mismatch: got $hash"
        }
        New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
        Expand-Archive -Path $archive -DestinationPath $cacheDir -Force
        Remove-Item $archive -Force
    } else {
        $asset = "nfpm_${nfpmVersion}_Linux_x86_64.tar.gz"
        $archive = Join-Path $toolsDir "nfpm-$nfpmVersion.tar.gz"
        Invoke-WebRequest -Uri "https://github.com/goreleaser/nfpm/releases/download/v$nfpmVersion/$asset" -OutFile $archive -UseBasicParsing
        $hash = (Get-FileHash $archive -Algorithm SHA256).Hash.ToUpper()
        if ($hash -ne $nfpmSha['Linux']) {
            Remove-Item $archive -Force -ErrorAction SilentlyContinue
            throw "nfpm checksum mismatch: got $hash"
        }
        New-Item -ItemType Directory -Force -Path $cacheDir | Out-Null
        & tar -xzf $archive -C $cacheDir
        if ($LASTEXITCODE -ne 0) { throw "failed to extract nfpm archive" }
        Remove-Item $archive -Force
    }
    if (-not (Test-Path $cached)) { throw "nfpm was not extracted to $cached" }
    return $cached
}

$nfpm = Resolve-Nfpm $NfpmPath
Write-Host "    nfpm: $nfpm"
Write-Host "    version: deb $pkgVersion, rpm $pkgVersion (Release 1)"

# ---------------------------------------------------------------------------
# 2. Build static Linux binaries.
# ---------------------------------------------------------------------------
$revision = 'unknown'
$branch = 'unknown'
Push-Location $repoRoot
try {
    $revision = (& git rev-parse --short HEAD 2>$null | Out-String).Trim()
    $branch = (& git rev-parse --abbrev-ref HEAD 2>$null | Out-String).Trim()
} catch {
    Write-Warning "git metadata unavailable: $_"
} finally {
    Pop-Location
}
$buildDate = (Get-Date).ToString('yyyyMMdd-HH:mm:ss')
$ldflags = @(
    '-s', '-w',
    "-X github.com/prometheus/common/version.Version=$Version",
    "-X github.com/prometheus/common/version.Revision=$revision",
    "-X github.com/prometheus/common/version.Branch=$branch",
    "-X github.com/prometheus/common/version.BuildDate=$buildDate"
) -join ' '

$workDir = Join-Path $OutputDir 'work'
$binaries = @{}
foreach ($arch in $Architectures) {
    if ($arch -notin @('amd64', 'arm64')) { throw "unsupported architecture: $arch" }
    $binary = Join-Path $workDir "linux-$arch/smartctl_exporter"
    New-Item -ItemType Directory -Force -Path (Split-Path -Parent $binary) | Out-Null
    if (-not $SkipBuild) {
        Write-Step "Building linux/$arch binary"
        $oldGoos, $oldGoarch, $oldCgo = $env:GOOS, $env:GOARCH, $env:CGO_ENABLED
        $env:GOOS, $env:GOARCH, $env:CGO_ENABLED = 'linux', $arch, '0'
        Push-Location $repoRoot
        try {
            & go build -trimpath -ldflags $ldflags -o $binary .
            if ($LASTEXITCODE -ne 0) { throw "go build failed for linux/$arch with exit code $LASTEXITCODE" }
        } finally {
            Pop-Location
            $env:GOOS, $env:GOARCH, $env:CGO_ENABLED = $oldGoos, $oldGoarch, $oldCgo
        }
    } elseif (-not (Test-Path $binary)) {
        throw "SkipBuild was set but the binary does not exist: $binary"
    }
    $binaries[$arch] = $binary
    Write-Host "    linux/${arch}: $binary"
}

# ---------------------------------------------------------------------------
# 3. Build deb and rpm for each architecture.
# ---------------------------------------------------------------------------
$nfpmTemplate = Get-Content (Join-Path $repoRoot 'packaging/linux/nfpm.yaml') -Raw
$targets = @()
foreach ($arch in $Architectures) {
    # nfpm does not expand environment variables in contents.src, so render a
    # per-architecture config with literal values.
    $nfpmConfig = Join-Path $OutputDir "nfpm-$arch.yaml"
    $rendered = $nfpmTemplate.Replace('${ARCH}', $arch).Replace('${PKG_VERSION}', $pkgVersion).Replace('${BINARY}', $binaries[$arch])
    Set-Content -Path $nfpmConfig -Value $rendered -Encoding ASCII

    # nfpm 2.49.1 has no file_name_template option, so the artifact names are
    # supplied here: deb and rpm both use the release-wide
    # smartctl-exporter-<version>.linux.<arch> style. The package metadata
    # (Package/Version/Architecture) stays nfpm's.
    $deb = Join-Path $OutputDir "smartctl-exporter-${Version}.linux.${arch}.deb"
    $rpm = Join-Path $OutputDir "smartctl-exporter-${Version}.linux.${arch}.rpm"

    Write-Step "Building $(Split-Path -Leaf $deb)"
    Push-Location $repoRoot
    try {
        & $nfpm package --config $nfpmConfig --packager deb --target $deb
        if ($LASTEXITCODE -ne 0) { throw "nfpm deb failed for $arch with exit code $LASTEXITCODE" }
    } finally { Pop-Location }

    Write-Step "Building $(Split-Path -Leaf $rpm)"
    Push-Location $repoRoot
    try {
        & $nfpm package --config $nfpmConfig --packager rpm --target $rpm
        if ($LASTEXITCODE -ne 0) { throw "nfpm rpm failed for $arch with exit code $LASTEXITCODE" }
    } finally { Pop-Location }

    $targets += $deb
    $targets += $rpm
}

$sumsFile = Join-Path $OutputDir 'sha256sums-packages.txt'
$lines = foreach ($target in $targets) {
    $hash = (Get-FileHash $target -Algorithm SHA256).Hash.ToLower()
    "$hash  $(Split-Path -Leaf $target)" | Set-Content -Path "$target.sha256" -Encoding ASCII
    "$hash  $(Split-Path -Leaf $target)"
}
$lines | Set-Content -Path $sumsFile -Encoding ASCII

Write-Host ''
foreach ($target in $targets) {
    Write-Host ("{0,12}  {1}" -f (Get-Item $target).Length, $target)
}
Write-Host "Sums: $sumsFile"

# ---------------------------------------------------------------------------
# 4. Optional validation of file lists and metadata.
# ---------------------------------------------------------------------------
if ($Validate) {
    Write-Step 'Validating packages'
    $sevenZip = (Get-Command 7z -ErrorAction SilentlyContinue).Source
    if (-not $sevenZip) {
        $candidate = 'C:\Program Files\7-Zip\7z.exe'
        if (Test-Path $candidate) { $sevenZip = $candidate }
    }
    foreach ($target in $targets) {
        if ($sevenZip) {
            # A deb/rpm wraps a further data.tar.*/payload.cpio.gz, so extract
            # twice before checking the file list.
            $tmp = Join-Path $OutputDir ('validate-' + [System.IO.Path]::GetFileNameWithoutExtension($target))
            if (Test-Path $tmp) { Remove-Item $tmp -Recurse -Force }
            New-Item -ItemType Directory -Force -Path $tmp | Out-Null
            & $sevenZip x -y "-o$tmp" $target | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "7z could not extract $target" }

            $payload = Get-ChildItem $tmp -File | Where-Object { $_.Name -match '^(data\.tar|.*\.cpio)' } | Select-Object -First 1
            if (-not $payload) { throw "$target has no data payload" }
            $payloadDir = "$tmp-payload"
            New-Item -ItemType Directory -Force -Path $payloadDir | Out-Null
            & $sevenZip x -y "-o$payloadDir" $payload.FullName | Out-Null
            if ($LASTEXITCODE -ne 0) { throw "7z could not extract $($payload.Name)" }

            $paths = Get-ChildItem $payloadDir -Recurse -File | ForEach-Object {
                $_.FullName.Substring($payloadDir.Length).Replace('\', '/')
            }
            foreach ($required in @(
                '/usr/bin/smartctl_exporter',
                '/usr/lib/systemd/system/smartctl_exporter.service',
                '/etc/default/smartctl_exporter'
            )) {
                if (-not ($paths | Where-Object { $_ -like "*$required" })) {
                    throw "$target does not contain $required (found: $($paths -join ', '))"
                }
            }
            Remove-Item $tmp, $payloadDir -Recurse -Force
            Write-Host "    $([System.IO.Path]::GetFileName($target)): payload OK"
        } else {
            Write-Warning "7z not found; skipping payload listing for $target"
        }
    }
}
