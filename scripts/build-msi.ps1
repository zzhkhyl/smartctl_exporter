# build-msi.ps1
#
# Build the smartctl_exporter Windows MSI (WiX v3). Repeatable: builds the
# windows/amd64 binary, downloads the pinned WiX toolset when necessary, links
# the MSI, writes a .sha256 file, and optionally validates the package without
# installing it.
#
# Usage (PowerShell 5.1+ or pwsh):
#   .\scripts\build-msi.ps1
#   .\scripts\build-msi.ps1 -Version 0.15.3 -Validate
#   .\scripts\build-msi.ps1 -SkipBuild -BinaryPath .build\smartctl_exporter.exe
#
# The script never runs msiexec /i, so it does not register the service or
# modify the machine. -Validate uses an administrative install (msiexec /a),
# which only extracts the payload for inspection.
#
# The MSI carries the WixUI_Minimal user interface, so an interactive install
# ends on the ExitDialog finish page with an "open http://localhost:9633/"
# check box. Silent installs (/qn) skip the UI sequence as usual.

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

# The fork uses plain semantic versions, so ProductVersion is the version
# itself (for example 0.15.3). MSI limits major/minor to 255 and build to 65535.
if ($Version -notmatch '^(\d+)\.(\d+)\.(\d+)$') {
    throw "Version must be numeric x.y.z (e.g. 0.15.3), got '$Version'."
}
$major, $minor, $msiBuild = [int]$Matches[1], [int]$Matches[2], [int]$Matches[3]
$msiVersion = $Version
if ($major -gt 255 -or $minor -gt 255 -or $msiBuild -gt 65535) {
    throw "MSI ProductVersion out of range: $msiVersion"
}
Write-Host "MSI ProductVersion $msiVersion"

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
$licenseRtf = Join-Path $repoRoot 'packaging\windows\license.rtf'
if (-not (Test-Path $licenseRtf)) {
    throw "license.rtf not found: $licenseRtf"
}
# The WixUIExtension en-US localization pins the MSI database code page to
# 1252, which cannot hold the Chinese ExitDialog check box text. This local
# file declares 936 so the string survives.
$localization = Join-Path $repoRoot 'packaging\windows\msi-en-us.wxl'
if (-not (Test-Path $localization)) {
    throw "MSI localization file not found: $localization"
}
$intermediate = Join-Path $OutputDir 'wix'
New-Item -ItemType Directory -Force -Path $intermediate | Out-Null

$wixobj = Join-Path $intermediate 'smartctl_exporter.wixobj'
$msi = Join-Path $OutputDir "smartctl_exporter-$Version.windows-amd64.msi"

Write-Step 'Compiling WiX source'
# WixUIExtension supplies the dialog set; WixUtilExtension supplies the WixCA
# binary and the WixShellExec action that opens the browser from ExitDialog.
& $candle -nologo -arch x64 -ext WixUIExtension -ext WixUtilExtension -out $wixobj `
    "-dProductVersion=$msiVersion" `
    "-dSourceBinary=$binary" `
    "-dSmartctlPath=$SmartctlPath" `
    "-dlicenseRtf=$licenseRtf" `
    $wxs
if ($LASTEXITCODE -ne 0) {
    throw "candle failed with exit code $LASTEXITCODE"
}

Write-Step 'Linking MSI'
& $light -nologo -ext WixUIExtension -ext WixUtilExtension -loc $localization -out $msi -b $repoRoot $wixobj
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
        if ($svc.Arguments -notmatch '(^|\s)--service(\s|$)' -or $svc.Arguments -notmatch 'ata-ssd-statistics' -or $svc.Arguments -notmatch 'web.listen-address=:9633') {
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

        # The MSI must be interactive (not silent-only): a UI sequence, an
        # ExitDialog finish page, the optional check box, and the WixShellExec
        # action that opens the exporter endpoint.
        $uiSequence = @(Get-MsiRows $db 'SELECT Action FROM InstallUISequence' @('Action'))
        if ($uiSequence.Count -eq 0) {
            throw 'InstallUISequence is empty; the MSI would install silently only'
        }
        Write-Host "    InstallUISequence actions: $($uiSequence.Count)"

        $dialogs = @(Get-MsiRows $db "SELECT Dialog FROM Dialog WHERE Dialog='ExitDialog'" @('Dialog'))
        if ($dialogs.Count -ne 1) { throw 'ExitDialog is missing from the Dialog table' }
        Write-Host '    Dialog: ExitDialog present'

        $controls = @(Get-MsiRows $db "SELECT Control, Type, Property, Text FROM Control WHERE Dialog_='ExitDialog'" @('Control', 'Type', 'Property', 'Text'))
        $checkBox = $controls | Where-Object {
            $_.Type -eq 'CheckBox' -and $_.Property -eq 'WIXUI_EXITDIALOGOPTIONALCHECKBOX'
        } | Select-Object -First 1
        if (-not $checkBox) {
            throw 'ExitDialog has no optional check box (WIXUI_EXITDIALOGOPTIONALCHECKBOX)'
        }
        if ($checkBox.Text -notmatch 'WIXUI_EXITDIALOGOPTIONALCHECKBOXTEXT') {
            throw "ExitDialog check box does not use the optional text property: $($checkBox.Text)"
        }
        Write-Host "    ExitDialog check box: $($checkBox.Control) Text=$($checkBox.Text)"

        $uiProperties = @(Get-MsiRows $db "SELECT Property, Value FROM Property WHERE Property='WIXUI_EXITDIALOGOPTIONALCHECKBOXTEXT' OR Property='WixShellExecTarget'" @('Property', 'Value'))
        $checkBoxText = ($uiProperties | Where-Object { $_.Property -eq 'WIXUI_EXITDIALOGOPTIONALCHECKBOXTEXT' } | Select-Object -First 1)
        $shellTarget = ($uiProperties | Where-Object { $_.Property -eq 'WixShellExecTarget' } | Select-Object -First 1)
        if (-not $checkBoxText -or [string]::IsNullOrWhiteSpace($checkBoxText.Value)) {
            throw 'WIXUI_EXITDIALOGOPTIONALCHECKBOXTEXT property is missing or empty'
        }
        $expectedCheckBoxText = [string]([char]0x6253) + [string]([char]0x5F00) + ' http://localhost:9633/'
        if ($checkBoxText.Value -cne $expectedCheckBoxText) {
            throw "ExitDialog check box text is not the expected label: '$($checkBoxText.Value)'"
        }
        if (-not $shellTarget -or $shellTarget.Value -notmatch '^http://localhost:9633/?$') {
            throw "WixShellExecTarget is missing or unexpected: $($shellTarget.Value)"
        }
        Write-Host "    WIXUI_EXITDIALOGOPTIONALCHECKBOXTEXT: $($checkBoxText.Value)"
        Write-Host "    WixShellExecTarget: $($shellTarget.Value)"

        $launch = @(Get-MsiRows $db "SELECT Action, Type, Source, Target FROM CustomAction WHERE Action='LaunchBrowser'" @('Action', 'Type', 'Source', 'Target'))
        if ($launch.Count -ne 1) { throw 'LaunchBrowser custom action is missing' }
        if ($launch[0].Source -ne 'WixCA' -or $launch[0].Target -ne 'WixShellExec') {
            throw "LaunchBrowser is not the WixShellExec action: Source=$($launch[0].Source) Target=$($launch[0].Target)"
        }
        Write-Host "    CustomAction: LaunchBrowser Type=$($launch[0].Type) Source=$($launch[0].Source) Target=$($launch[0].Target)"

        $publish = @(Get-MsiRows $db "SELECT Dialog_, Control_, Event, Argument, Condition FROM ControlEvent WHERE Dialog_='ExitDialog' AND Control_='Finish' AND Event='DoAction'" @('Dialog_', 'Control_', 'Event', 'Argument', 'Condition'))
        $launchPublish = $publish | Where-Object { $_.Argument -eq 'LaunchBrowser' } | Select-Object -First 1
        if (-not $launchPublish) {
            throw 'ExitDialog Finish button does not publish LaunchBrowser'
        }
        if ($launchPublish.Condition -notmatch 'WIXUI_EXITDIALOGOPTIONALCHECKBOX') {
            throw "LaunchBrowser is not gated on the check box: $($launchPublish.Condition)"
        }
        Write-Host "    Finish action: $($launchPublish.Argument) Condition=$($launchPublish.Condition)"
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
