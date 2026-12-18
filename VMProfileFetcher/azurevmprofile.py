"""
Profile Fetcher for Azure VM
GitHub Repository: https://github.com/samatild/azvmprofilefetcher

MIT License

Copyright (c) 2023 Samuel Matildes

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
"""

import argparse
from pathlib import Path
import sys

import requests

IMDS_API_VERSION = '2025-04-07'
IMDS_URL = (
    'http://169.254.169.254/metadata/instance'
    f'?api-version={IMDS_API_VERSION}'
)
IMDS_TIMEOUT = (3.05, 10)

HEADER = '\033[96m'  # Cyan
OKBLUE = '\033[94m'
OKGREEN = '\033[92m'
WARNING = '\033[93m'
FAIL = '\033[91m'
ENDC = '\033[0m'
BOLD = '\033[1m'
UNDERLINE = '\033[4m'
WHITE = '\033[97m'  # Bright white

USE_COLOR = True


class MetadataError(Exception):
    """An IMDS request failed or returned an invalid response."""


def color(code):
    return code if USE_COLOR else ''


def replace_empty_strings(obj):
    if isinstance(obj, dict):
        return {k: replace_empty_strings(v) for k, v in obj.items()}
    elif isinstance(obj, list):
        return [replace_empty_strings(e) for e in obj]
    elif obj == '':
        return 'N/A'
    else:
        return obj


def fetch_vm_metadata():
    headers = {'Metadata': 'true'}
    try:
        with requests.Session() as session:
            session.trust_env = False
            response = session.get(
                IMDS_URL, headers=headers, timeout=IMDS_TIMEOUT,
                allow_redirects=False
            )
    except requests.Timeout as exc:
        raise MetadataError(
            'IMDS request timed out. Run inside an Azure VM and check '
            'connectivity to 169.254.169.254.'
        ) from exc
    except requests.RequestException as exc:
        raise MetadataError(
            'Could not retrieve IMDS metadata. Run inside an Azure VM and '
            'check connectivity to 169.254.169.254.'
        ) from exc

    if response.status_code != 200:
        raise MetadataError(
            f'IMDS returned HTTP {response.status_code}. Check IMDS '
            'connectivity and API version support.'
        )
    try:
        metadata = response.json()
    except ValueError as exc:
        raise MetadataError('IMDS returned invalid JSON.') from exc
    if (
        not isinstance(metadata, dict)
        or not isinstance(metadata.get('compute'), dict)
        or not isinstance(metadata.get('network'), dict)
    ):
        raise MetadataError(
            'IMDS returned an unexpected metadata structure; expected '
            'compute and network objects.'
        )
    return replace_empty_strings(metadata)


def get_arg_parser():
    parser = argparse.ArgumentParser(description="Azure VM Profile Fetcher")
    parser.add_argument(
        '--output',
        type=str,
        help='Append output to this file instead of printing to console'
    )
    return parser


# Global output file handle
_output_file = None


def set_output_file(filename):
    global _output_file, USE_COLOR
    if filename:
        _output_file = open(
            filename, 'a', encoding='utf-8'
        )
        USE_COLOR = False
    else:
        _output_file = None
        USE_COLOR = True


def close_output_file():
    global _output_file
    if _output_file:
        output_file = _output_file
        _output_file = None
        output_file.close()


def print_out(text):
    global _output_file
    if _output_file:
        _output_file.write(text + '\n')
    else:
        print(text)


def print_section_header(title):
    line = f"{color(HEADER)}{color(BOLD)}{'=' * 40}{color(ENDC)}"
    print_out(line)
    print_out(f"{color(HEADER)}{color(BOLD)}{title}{color(ENDC)}")
    print_out(line)


def print_field(name, value):
    if not has_value(value):
        return
    if isinstance(value, str) and value.lower().startswith('error'):
        color_code = color(FAIL)
    else:
        color_code = color(OKGREEN)
    line = (
        f"{color(WHITE)}{name}: {color(ENDC)}"
        f"{color_code}{value}{color(ENDC)}"
    )
    print_out(line)


def has_value(value):
    if value is None:
        return False
    if isinstance(value, str):
        return value.strip() not in ('', 'N/A')
    if isinstance(value, dict):
        return any(has_value(item) for item in value.values())
    if isinstance(value, list):
        return any(has_value(item) for item in value)
    return True


def print_section(title, fields):
    fields = [(name, value) for name, value in fields if has_value(value)]
    if fields:
        print_section_header(title)
        for name, value in fields:
            print_field(name, value)


def format_disk(disk):
    details = []
    for label, value in [
        ('Size', (
            f"{disk['diskSizeGB']} GB"
            if has_value(disk.get('diskSizeGB')) else None
        )),
        ('Caching', disk.get('caching')),
        ('Write Accelerator', disk.get('writeAcceleratorEnabled')),
        ('ADE enabled', disk.get('encryptionSettings', {}).get('enabled')),
        ('Ultra', disk.get('isUltraDisk')),
        ('LUN', disk.get('lun')),
    ]:
        if has_value(value):
            details.append(f'{label}: {value}')
    name = disk.get('name')
    if has_value(name):
        return f"{name} ({', '.join(details)})" if details else name
    return ', '.join(details)


def get_local_nvme_disks():
    if sys.platform != 'linux':
        return []
    try:
        devices = sorted(Path('/sys/block').glob('nvme*'))
    except OSError:
        return []
    disks = []
    for device in devices:
        try:
            model = (device / 'device' / 'model').read_text().strip()
            if not model.startswith('Microsoft NVMe Direct Disk'):
                continue
            # Linux sysfs reports capacity in 512-byte sectors.
            size_bytes = int((device / 'size').read_text()) * 512
            if size_bytes > 0:
                disks.append((device.name, size_bytes))
        except (OSError, ValueError):
            continue
    return disks


def display_summary(metadata):
    compute_data = metadata.get('compute', {})
    network_data = metadata.get('network', {})

    detail_fields = [
        'vmId', 'subscriptionId', 'resourceGroupName', 'resourceId',
        'name', 'vmSize', 'location', 'azEnvironment', 'osType',
        'physicalZone', 'placementGroupId', 'zone', 'provider',
        'version', 'priority', 'evictionPolicy',
        'isHostCompatibilityLayerVm', 'licenseType', 'tags',
        'tagsList', 'userData'
    ]
    print_section("VM Details", (
        (field, compute_data.get(field)) for field in detail_fields
    ))

    for key, title, fields in [
        ('plan', 'VM Plan', ['name', 'product', 'publisher']),
        ('extendedLocation', 'Extended Location', ['type', 'name']),
        ('hostGroup', 'Host Group', ['id']),
        ('host', 'Host', ['id']),
    ]:
        section = compute_data.get(key, {})
        if isinstance(section, dict):
            print_section(title, (
                (field, section.get(field)) for field in fields
            ))

    addcaps = compute_data.get('additionalCapabilities', {})
    print_section("Additional Capabilities", addcaps.items())
    os_profile = compute_data.get('osProfile', {})
    print_section("OS Profile", os_profile.items())

    storage_profile = compute_data.get('storageProfile', {})
    image_ref = storage_profile.get('imageReference', {})
    image_fields = [
        'publisher', 'offer', 'sku', 'version', 'id',
        'communityGalleryImageId', 'sharedGalleryImageId', 'exactVersion'
    ]
    print_section("Image Reference", (
        (field, image_ref.get(field)) for field in image_fields
    ))

    compute_fields = []
    for field in [
        'vmScaleSetName',
        'virtualMachineScaleSet',
        'zone',
        'platformFaultDomain',
        'platformSubFaultDomain',
        'platformUpdateDomain',
        'publicKeys',
        'publisher',
        'offer',
        'sku',
        'plan',
        'securityProfile'
    ]:
        value = compute_data.get(field)
        if field == 'publicKeys' and isinstance(value, list):
            for i, key in enumerate(value):
                parts = [
                    str(key[name]) for name in ('path', 'keyData')
                    if has_value(key.get(name))
                ]
                compute_fields.append((f"Public Key {i+1}", ': '.join(parts)))
        elif field == 'securityProfile' and isinstance(value, dict):
            for k, v in value.items():
                compute_fields.append((f"Security {k}", v))
        elif field == 'plan' and isinstance(value, dict):
            for k, v in value.items():
                compute_fields.append((f"Plan {k}", v))
        elif field == 'virtualMachineScaleSet' and isinstance(value, dict):
            compute_fields.append(('Scale Set ID', value.get('id')))
        else:
            compute_fields.append((field, value))
    print_section("VM Compute", compute_fields)

    os_disk = storage_profile.get('osDisk', {})
    data_disks = storage_profile.get('dataDisks', [])
    resource_disk = storage_profile.get('resourceDisk', {})
    storage_fields = [('OS Disk', format_disk(os_disk))]
    for i, disk in enumerate(data_disks):
        storage_fields.append((f"Data Disk {i+1}", format_disk(disk)))
    resource_size = resource_disk.get('size')
    if resource_size in ('0', 0):
        resource_size = '0 (does not rule out local NVMe temp disks)'
    storage_fields.append(('IMDS Resource Disk Size (kB)', resource_size))
    for i, (name, size_bytes) in enumerate(get_local_nvme_disks()):
        storage_fields.append((
            f"Local NVMe Temp Disk {i+1}",
            f"{name} (Size: {size_bytes / 1024**3:g} GiB, Source: guest OS)"
        ))
    print_section("VM Storage", storage_fields)

    network_fields = []
    interfaces = network_data.get('interface', [])
    for i, interface in enumerate(interfaces):
        network_fields.append((
            f"Interface {i+1} MAC", interface.get('macAddress')
        ))
        ipv4 = interface.get('ipv4', {})
        for ip in ipv4.get('ipAddress', []):
            private = ip.get('privateIpAddress')
            public = ip.get('publicIpAddress')
            address = str(private) if has_value(private) else ''
            if has_value(public):
                address = (
                    f"{address} (Public: {public})"
                    if address else f"Public: {public}"
                )
            network_fields.append(("  IPv4", address))
        for subnet in ipv4.get('subnet', []):
            address = subnet.get('address')
            prefix = subnet.get('prefix')
            if has_value(address) and has_value(prefix):
                address = f"{address}/{prefix}"
            elif has_value(prefix):
                address = f"Prefix: {prefix}"
            network_fields.append(("  Subnet", address))
        ipv6 = interface.get('ipv6', {})
        for ip in ipv6.get('ipAddress', []):
            network_fields.append(("  IPv6", ip.get('privateIpAddress')))
    print_section("VM Network", network_fields)


def main(argv=None):
    parser = get_arg_parser()
    args = parser.parse_args(argv)
    try:
        try:
            set_output_file(args.output)
            metadata = fetch_vm_metadata()
            display_summary(metadata)
        finally:
            close_output_file()
    except MetadataError as exc:
        print(f'Error: {exc}', file=sys.stderr)
        return 1
    except OSError as exc:
        print(f'Error: Could not write profile output: {exc}', file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
