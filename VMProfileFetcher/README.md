# Azure VM Profile Fetcher

## Overview

Collect a readable profile of the Azure VM on which the script runs using
[Azure Instance Metadata Service (IMDS)](https://learn.microsoft.com/azure/virtual-machines/instance-metadata-service).
The report includes VM identity and placement, OS and image information,
compute settings, disks, and network interfaces.

Supports both **Linux and Windows Azure VMs** with Python and Requests installed.
The additional guest-side discovery of local NVMe temporary disks is Linux-only;
Windows reports the metadata supplied by IMDS.

This is an inventory report for support and troubleshooting, not a health
assessment or a complete export of the Azure resource configuration.

## Prerequisites

- Run **inside the target Azure VM**. IMDS is not accessible from your workstation
  or Cloud Shell for inspecting a different VM.
- Python 3 and Requests (`requests>=2.32.5,<3`).
- Access to IMDS at `169.254.169.254` using the VM's primary NIC and primary IP.
  DHCP must be enabled as required by IMDS.
- Write permission to the destination directory when using `--output`.

No Azure sign-in, Azure CLI, Azure RBAC role, managed identity, or root/admin
privileges are required to query this instance metadata endpoint.

### Installation

Download and review [`azurevmprofile.py`](azurevmprofile.py), or clone this
repository. Install Requests in a virtual environment rather
than changing the VM's system Python packages.

Linux, from the repository root:

```bash
cd VMProfileFetcher
python3 -m venv .venv
source .venv/bin/activate
python -m pip install "requests>=2.32.5,<3"
```

Windows PowerShell, from the repository root:

```powershell
cd VMProfileFetcher
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install "requests>=2.32.5,<3"
```

Some Linux distributions require an additional OS package to create virtual
environments. Follow your distribution's Python installation guidance if needed.
After installing dependencies, report generation requires no internet access;
it only queries the local IMDS endpoint.

## Usage

With the Linux virtual environment activated:

```bash
python azurevmprofile.py
python azurevmprofile.py --output myvmprofile.txt
python azurevmprofile.py --help
```

On Windows, use the virtual environment's interpreter:

```powershell
.\.venv\Scripts\python.exe azurevmprofile.py
.\.venv\Scripts\python.exe azurevmprofile.py --output myvmprofile.txt
```

### Parameters

| Name | Description | Required | Default |
| --- | --- | --- | --- |
| `--output <filename>` | Append a plain-text report to this UTF-8 file instead of printing it. | No | Color console output |
| `-h`, `--help` | Display usage and exit without querying IMDS. | No | N/A |

Relative output paths are resolved from the current working directory. Existing
files are **appended to, not overwritten**; missing parent directories are not
created. A failed request may leave an empty newly created output file.

## Output

Without `--output`, the script prints an ANSI-colored report to standard output,
including when redirected. With `--output`, it appends the report to the selected
file without color escape codes and prints no report to the console. Errors go
to standard error in either mode. Empty fields and sections with no populated
fields are omitted to keep the report compact. Meaningful `false` and `0` values
remain visible.

The following is a shortened, **synthetic** example with color omitted. It is
not output from a real customer or lab VM.

```text
========================================
VM Details
========================================
vmId: 00000000-0000-0000-0000-000000000001
subscriptionId: 00000000-0000-0000-0000-000000000002
resourceGroupName: example-rg
resourceId: /subscriptions/00000000-0000-0000-0000-000000000002/resourceGroups/example-rg/providers/Microsoft.Compute/virtualMachines/example-vm
name: example-vm
vmSize: Standard_D2s_v5
location: eastus
...
========================================
VM Network
========================================
Interface 1 MAC: 001122334455
  IPv4: 192.0.2.10
  Subnet: 192.0.2.0/24
```

### Interpreting the report

- Empty strings, empty lists/objects, and absent values are hidden. Their omission
  means IMDS provided no value, not necessarily that the feature is disabled.
- Fields vary by VM configuration. Dedicated hosts, scale sets, marketplace
  plans, gallery images, data disks, and temporary disks may not apply.
- Metadata strings such as `"false"` are displayed as returned by IMDS.
- `userData`, when present, remains Base64 encoded. Encoding is not encryption.
- The script uses API version `2025-04-07`, covering the newer fields it displays,
  including physical zones, host information, security type, and gallery images.
- Disk `ADE enabled` reports only `encryptionSettings.enabled` for Azure Disk
  Encryption. It does **not** indicate the overall encryption state. Encryption
  at host is reported separately as `Security encryptionAtHost`; Azure managed
  disks also have server-side encryption at rest.
- `IMDS Resource Disk Size (kB)` is the value returned by IMDS, not a complete
  temporary-storage inventory. In particular, zero does not rule out local NVMe
  temporary disks.
- On Linux, the script additionally reads `/sys/block` to list temporary NVMe
  disks identified by the `Microsoft NVMe Direct Disk` model. Their guest-visible
  capacity is reported in GiB, separately from IMDS. This read-only discovery
  requires no sudo, external command, or additional dependency. It skips
  inaccessible devices; no result does not prove that no temporary disks exist.
  Windows guest NVMe discovery is not implemented.

## Data handling

**Reports are not automatically redacted.** They can contain subscription and VM
IDs, resource names and paths, administrator usernames, IP and MAC addresses,
SSH public keys, tags, and `userData`. Tags and provisioning data may themselves
contain sensitive information.

Review and sanitize reports before attaching them to issues, PRs, documentation,
or other public locations. Never publish real customer output. Store and share
support reports using your organization's approved handling and retention rules.
The output file uses normal OS file permissions; the script does not restrict
access on your behalf.

The script performs a read-only HTTP GET to the local IMDS instance endpoint
and, on Linux, reads local sysfs disk information.
It does not upload reports, call Azure management APIs, retrieve managed identity
tokens, change VM configuration, or write files unless `--output` is supplied.

## Errors and limitations

- HTTP requests explicitly ignore environment/system proxy settings and do not
  follow redirects, as IMDS must be reached directly.
- The connection timeout is 3.05 seconds and the read timeout is 10 seconds.
  These are Requests timeouts, not a total wall-clock deadline. There are no
  automatic retries.
- Connectivity, timeout, non-200 HTTP, invalid JSON, unexpected top-level metadata
  structure, and file I/O failures produce concise errors without a traceback.
- HTTP errors such as 400, 429, and 500 include the status code. Check connectivity
  and API version support; for throttling or transient service errors, retry later.
- Some terminals do not render ANSI colors. Use `--output` for plain-text logs.
- An output write failure can leave a partial report; inspect the exit code before
  treating the file as a successful collection.

| Exit code | Meaning |
| --- | --- |
| `0` | Report completed successfully, or help was displayed. |
| `1` | Metadata retrieval or output-file operation failed. |
| `2` | Invalid command-line arguments. |

## Verification

Verified on 2026-12-18:

| Environment | Python | Requests | Scope |
| --- | --- | --- | --- |
| Windows workstation | 3.12.10 | 2.34.2 | Regression tests with mocked IMDS |
| Azure Linux 4.0 (Cloud Variant) VM | 3.14.10 | 2.33.1 | Regression tests and live IMDS execution |

The contributor also reports successful execution on Windows Azure VMs with
Python installed. OS, Python, and Requests versions were not recorded for those
runs; they are separate from the recorded checks above.

Live VM checks covered console output, repeated plain-text file appends,
deliberately invalid proxy settings, missing/unwritable output directories, and
an unreachable IMDS endpoint in an isolated network namespace. Regression tests
also cover timeout, HTTP, invalid JSON, invalid response structure, and write/close
failures.
Additional checks cover suppression of empty fields and sections, preservation
of false/zero values, explicit ADE labeling, and separate Linux NVMe capacity
reporting.

The regression tests remain in the
[source project](https://github.com/samatild/azvmprofilefetcher/blob/main/test_azurevmprofile.py);
this contribution includes only the script and this README.

## License and feedback

Originally developed in
[`samatild/azvmprofilefetcher`](https://github.com/samatild/azvmprofilefetcher).
The original copyright and MIT license are preserved in the script's header.
As with the rest of this repository, the script is provided as-is and without
warranty.

Report problems or suggestions in this repository's
[Issues](https://github.com/Azure/azure-support-scripts/issues).
