# smartctl_exporter

[![Build Status](https://github.com/prometheus-community/smartctl_exporter/actions/workflows/ci.yml/badge.svg)](https://github.com/prometheus-community/smartctl_exporter/actions/workflows/ci.yml)
[![Container Repository on Quay](https://quay.io/repository/prometheuscommunity/smartctl-exporter/status "Container Repository on Quay")](https://quay.io/repository/prometheuscommunity/smartctl-exporter)

Export smartctl statistics to prometheus

Example output you can show in [EXAMPLE.md](EXAMPLE.md)

## Fork versioning

This fork carries pending upstream fixes on top of a released upstream version.
Its releases use normal semantic versions, independent of upstream: the fork's
releases based on upstream `0.15.0` are `0.15.1`, `0.15.2` and `0.15.3`, tagged
`v0.15.1`, `v0.15.2` and `v0.15.3`. Further releases on the same upstream
version continue as `0.15.4`, and so on.

All artifacts use that same version. `smartctl_exporter --version`, the release
archives, the deb and rpm packages and the Windows MSI all report `0.15.3`. The
deb `Version` and the rpm `Version` are `0.15.3`; nfpm's default rpm `Release`
is `1`, so the full rpm package version is `0.15.3-1`.

## Need more?
**If you need additional metrics - contact me :)**

**Create a feature request, describe the metric that you would like to have and
attach exported from smartctl json file**

# Requirements
`smartmontools` >= 7.0, because export to json [released in 7.0](https://www.smartmontools.org/browser/tags/RELEASE_7_0/smartmontools/NEWS#L11)

# Configuration
## Command line options

The exporter will scan the system for available devices if no `--smartctl.device`
flags are used.

```
usage: smartctl_exporter [<flags>]

Flags:
  -h, --[no-]help                Show context-sensitive help (also try --help-long and --help-man).
      --smartctl.path="/usr/sbin/smartctl"
                                 The path to the smartctl binary
      --smartctl.interval=60s    The interval between smartctl polls
      --smartctl.rescan=10m      The interval between rescanning for new/disappeared devices. If the interval is smaller than 1s no
                                 rescanning takes place. If any devices are configured with smartctl.device also no rescanning takes place.
      --[no-]smartctl.scan       Enable scanning. This is a default if no devices are specified
      --smartctl.device=SMARTCTL.DEVICE ...
                                 The device to monitor. Device type can be specified after a semicolon, eg. '/dev/bus/0;megaraid,1'
                                 (repeatable)
      --smartctl.device-exclude=""
                                 Regexp of devices to exclude from automatic scanning. (mutually exclusive to device-include)
      --smartctl.device-include=""
                                 Regexp of devices to exclude from automatic scanning. (mutually exclusive to device-exclude)
      --smartctl.scan-device-type=SMARTCTL.SCAN-DEVICE-TYPE ...
                                 Device type to use during automatic scan. Special by-id value forces predictable device names. (repeatable)
      --smartctl.powermode-check="standby"
                                 Whether or not to check powermode before fetching data
      --[no-]smartctl.ata-ssd-statistics
                                 Collect the ATA Solid State Device Statistics log using smartctl --log=devstat,7.
      --[no-]service             Run as a Windows service (started by the Service Control Manager). Not supported on other platforms.
      --web.telemetry-path="/metrics"
                                 Path under which to expose metrics
      --[no-]web.systemd-socket  Use systemd socket activation listeners instead of port listeners (Linux only).
      --web.listen-address=:9633 ...
                                 Addresses on which to expose metrics and web interface. Repeatable for multiple addresses. Examples:
                                 `:9100` or `[::1]:9100` for http, `vsock://:9100` for vsock
      --web.config.file=""       Path to configuration file that can enable TLS or authentication. See:
                                 https://github.com/prometheus/exporter-toolkit/blob/master/docs/web-configuration.md
      --log.level=info           Only log messages with the given severity or above. One of: [debug, info, warn, error]
      --log.format=logfmt        Output format of log messages. One of: [logfmt, json]
      --[no-]version             Show application version.
```

## ATA SSD endurance statistics

Some ATA SSDs report their percentage of endurance used in the Solid State
Device Statistics log rather than in the SMART attribute table. Enable
`--smartctl.ata-ssd-statistics` to request this page with `--log=devstat,7`:

```sh
smartctl_exporter --smartctl.ata-ssd-statistics
```

The existing device-statistics collector exposes the values reported by
supported devices, for example:

```promql
smartctl_device_statistics{statistic_table="Solid State Device Statistics",statistic_name="Percentage Used Endurance Indicator"}
```

This option is disabled by default. It requests only ATA device-statistics
page 7; it does not enable `--xall` or request additional self-test or SCT logs.
The configured `--smartctl.powermode-check` and device-discovery command are
unchanged. The endurance-used indicator is a device-reported estimate and may
exceed 100; it is not calculated from vendor-specific SMART attributes.

## Linux packages (deb/rpm)

Fork releases include `.deb` and `.rpm` packages for `amd64` and `arm64`. Both
formats use the same `smartctl-exporter-<version>.linux.<arch>` naming:

```sh
sudo dpkg -i smartctl-exporter-0.15.3.linux.amd64.deb
sudo rpm -i smartctl-exporter-0.15.3.linux.amd64.rpm
```

The packages install the binary to `/usr/bin/smartctl_exporter`, the systemd
unit to `/usr/lib/systemd/system/smartctl_exporter.service`, and defaults to
`/etc/default/smartctl_exporter`. They declare a `smartmontools >= 7.0`
dependency and, like normal distribution packages, do **not** enable or start
the service. Enable it explicitly:

```sh
sudo systemctl daemon-reload
sudo systemctl enable --now smartctl_exporter
```

The unit runs as `root` with `Restart=always` and reads its arguments from
`/etc/default/smartctl_exporter`, which defaults to
`--smartctl.path=/usr/sbin/smartctl --smartctl.ata-ssd-statistics --web.listen-address=:9633`.
Edit that file to change the smartctl location or listen address.

The binaries are built with `CGO_ENABLED=0`, so there is no glibc dependency;
the practical kernel floor is whatever the Go toolchain supports. Go 1.24 and
later require Linux kernel 3.2 or newer on amd64; arm64 needs a kernel that
supports the architecture (Linux 3.7 was the first arm64 release). The host
also needs systemd to run the packaged unit.

## Windows installation (MSI)

The fork publishes a per-machine MSI in addition to the portable zip. The MSI
installs `smartctl_exporter.exe` under
`%ProgramFiles%\smartctl_exporter\`, registers the `smartctl_exporter` service
with start type *Automatic* (it starts on boot) under `LocalSystem`, starts it
immediately after installation, and removes it on uninstall. Upgrades are
handled by a major upgrade.

The installer is interactive: it uses the WiX `WixUI_Minimal` dialog set, so
it ends on the *Completed* page and waits for the user to press Finish. That
page has an **Open http://localhost:9633/** check box (shown as
`打开 http://localhost:9633/`); when it is selected, Finish opens the exporter
endpoint in the default browser through `WixShellExec`. The welcome page shows
the Apache-2.0 licence.

The service runs with:

```text
--service
--smartctl.path="C:\Program Files\smartmontools\bin\smartctl.exe"
--smartctl.ata-ssd-statistics
--web.listen-address=:9633
```

`--service` makes the binary talk to the Service Control Manager, which is what
lets the service reach `SERVICE_RUNNING`; without it the SCM would time out and
the MSI would fail with Error 1920. Run the binary without `--service` to use
the normal console mode.

`smartctl` itself is not bundled; install smartmontools first. If it lives
elsewhere, pass the path at install time (the MSI exposes it as the
`SMARTCTL_PATH` property):

```powershell
msiexec /i smartctl_exporter-0.15.3.windows-amd64.msi SMARTCTL_PATH="D:\tools\smartmontools\bin\smartctl.exe"
```

Silent install and uninstall are unaffected by the UI:

```powershell
msiexec /i smartctl_exporter-0.15.3.windows-amd64.msi /qn
msiexec /x smartctl_exporter-0.15.3.windows-amd64.msi /qn
```

Build the MSI locally (the script downloads a pinned WiX v3 toolset when it is
not already present, builds the windows/amd64 binary with `-s -w`, and can
validate the package without installing it):

```powershell
.\scripts\build-msi.ps1 -Validate
```

`-Validate` performs an administrative install (`msiexec /a`) and queries the
MSI tables for the service, file, and property rows, plus the UI itself
(`InstallUISequence`, the `ExitDialog` row, its optional check box control,
`WIXUI_EXITDIALOGOPTIONALCHECKBOXTEXT`, `WixShellExecTarget` and the
`LaunchBrowser` action). It never runs `msiexec /i`, so it does not touch the
machine's services. The same script runs in the tagged release workflow on a
Windows runner and uploads the MSI plus its `.sha256` to the GitHub release.

## TLS and basic authentication

This exporter supports TLS and basic authentication.

To use TLS and/or basic authentication, you need to pass a configuration file
using the `--web.config.file` parameter. The format of the file is described
[in the exporter-toolkit repository](https://github.com/prometheus/exporter-toolkit/blob/master/docs/web-configuration.md).

## Example of running in Docker

Minimal functional `docker-compose.yml`:
```yaml
version: "3"

services:
  smartctl-exporter:
    image: prometheuscommunity/smartctl-exporter
    privileged: true
    user: root
    ports:
      - "9633:9633"
```

# Troubleshooting
## Troubleshooting data inconsistencies
`smartmon_exporter` uses the JSON output from `smartctl` to provide the data to
Prometheus. If the data is incorrect, look at the data from `smartctl` to
determine if the issue should be reported upstream to smartmontools or to this
repo. In general, the `smartctl_exporter` should not modify the data in flight.
If the data is missing from `smartctl`, it should not be in `smartctl_exporter`.
If the data from `smartctl` is incorrect, it should be reported upstream.
Requests for `smartctl_exporter` to "fix" incorrect data where `smartctl` is
reporting incorrect data will be closed. The grey area is when invalid or
missing data from smartctl is causing multiple invalid or incorrect data
in `smartctl_exporter`. This could happen if the data is used in a calculation
for other data. This will need to be researched on a case by case basis.

| -                         | smartctl valid              | smartctl missing                                | smartctl invalid/incorrect       |
|---------------------------|-----------------------------|-------------------------------------------------|----------------------------------|
| smartctl_exporter valid   | all good                    | N/A                                             | N/A                              |
| smartctl_exporter missing | issue for smartctl_exporter | report upstream to smartmontools                | report upstream to smartmontools |
| smartctl_exporter invalid | issue for smartctl_exporter | issue for smartctl_exporter and report upstream | report upstream to smartmontools |

### smartctl output vs smartctl_exporter output

The S.M.A.R.T. attributes are mapped in
[smartctl.go](https://github.com/prometheus-community/smartctl_exporter/blob/master/smartctl.go).
Each function has a `prometheus.MustNewConstMetric` or similar function with the
first parameter being the metric name. Find the metric name in
[metrics.go](https://github.com/prometheus-community/smartctl_exporter/blob/master/metrics.go)
to see how the exporter displays the information. This may sound technical, but
it's crucial for understanding how data flows from `smartctl` to
`smartctl_exporter` to Prometheus.

If the data looks incorrect, check the
[Smartmontools Frequently Asked Questions (FAQ)](https://www.smartmontools.org/wiki/FAQ).
It's likely your question may already have an answer. If you still have
questions, open an [issue]().

## Gathering smartctl data
Follow these steps to gather smartctl data for troubleshooting purposes. If you
have unique drives/data/edge cases and would like to "donate" the data, open a
PR with the redacted JSON files.

1. Run `scripts/collect-smartctl-json.sh` to export all drives to a
   `smartctl-data` directory (created in the current directory).
2. Run `scripts/redact_fake_json.py` to redact sensitive data.
3. Provide the JSON file for the drive in question.

```bash
cd scripts
./collect-smartctl-json.sh
./redact-fake-json.py smartctl-data/*.json
```

## Run smartctl_exporter using JSON data
The `smartctl_exporter` can be run using local JSON data. The device names are
pulled from actual devices in the machine while the data is redirected to the
`debug` directory. Save the JSON data in the `debug` directory using the actual
device names using a 1:1 ratio. If you have 3 devices, `sda`, `sdb` and `sdc`,
the `smartctl_exporter` will expect 3 files: `debug/sda.json`, `debug/sdb.json`
and `debug/sdc.json`.

Once the "fake devices" (JSON files) are in place, run the exporter passing the
hidden `--smartctl.fake-data` switch on the command line. The port is specified
to prevent conflicts with an existing `smartctl_exporter` on the default port.

```bash
smartctl_exporter --web.listen-address 127.0.0.1:19633 --smartctl.fake-data
```

# FAQ
## How do I run `smartctl_exporter` against a JSON file?

If you're helping someone else, request the output of the `smartctl` command
above. Feed this into the `smartctl_exporter` using the
hidden `--smartctl.fake-data` flag. If a `smartctl_exporter` is already running,
use a different port; in this case, it's `19633`. Run `collect_fake_json.sh`
first to collect the JSON files for **your** devices. Copy the requested JSON
file into one of the fake files. After starting the exporter, you can query it
to see the data generated.

```bash
# Dump the JSON files for your devices into debug/
./collect_fake_json.sh

# copy the test JSON into one of the files in debug/
cp extracted-from-above-sda.json debug/sda.json

# Make sure you have the latest version
go build
# Use a different port in case smartctl_exporter is already running
sudo ./smartctl_exporter --web.listen-address=127.0.0.1:19633 --log.level=debug --smartctl.fake-data

# Use curl with grep
curl --silent 127.0.0.1:19633/metrics | grep -i nvme
# Or xh with ripgrep
xh --body :19633/metrics | rg nvme
```

## Why is root required? Can't I add a user to the "disk" group?

A blogger had the same question and opened a ticket on smartmontools. This is
their response. `smartctl` needs to be run as root.

[RFE: add O_RDRW mode for sat/scsi/ata devices](https://www.smartmontools.org/ticket/1064)

> According to function `blk_verify_command()` from current kernel sources
> (see [​block/scsi_ioctl.c](https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/tree/block/scsi_ioctl.c)),
> O_RDONLY or O_RDWR make no difference if device was opened as root (or with
> CAP_SYS_RAWIO).
>
> The SCSI commands listed in function `blk_set_cmd_filter_defaults()` show
> that some of the `smartctl -d scsi` functionality might work with O_RDONLY
> for non-root users. Some more might work with O_RDWR.
>
> But `smartctl -d sat` (to access SATA devices) won't work at all because the
> SCSI commands ATA_12 and ATA_16
> (see [​scsi_proto.h](https://git.kernel.org/pub/scm/linux/kernel/git/torvalds/linux.git/tree/include/scsi/scsi_proto.h))
> are **always blocked for non-root users**.

## What about my NVMe drive?
From the smartmontools FAQ: [My NVMe drive is not in the smartctl/smartd database](https://www.smartmontools.org/wiki/FAQ#MyNVMedriveisnotinthesmartctlsmartddatabase)
> SCSI/SAS and NVMe drives do not provide ATA/SATA-like SMART Attributes.
> Therefore the drive database does not contain any entries for these drives.
> This may change in the future as some drives provide similar info via vendor
> specific commands (see ticket #870).

smartmontools also has a [wiki page for NVMe](https://www.smartmontools.org/wiki/NVMe_Support) devices.

## How do I report upstream to smartmontools?
Check their FAQ: [How to create a bug report](https://www.smartmontools.org/wiki/FAQ#Howtocreateabugreport).
