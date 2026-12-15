
# Azure VM IMDS Attestation Certificate Chain Validator (Linux)

This bash script validates the Azure Instance Metadata Service (IMDS) attestation certificate chain on Linux VMs. It detects the OCSP intermediate your VM uses, checks the trust store, tests connectivity to certificate download endpoints, and provides remediation guidance.

## How It Works

The script runs 7 phases:

1. **IMDS Reachability** — Confirms `169.254.169.254` is reachable from the guest OS
2. **Attestation Fetch** — Retrieves the attested document from IMDS and extracts the signing certificate from the PKCS#7 envelope
3. **Chain Validation** — Validates the certificate chain against the system trust store using `openssl verify`
4. **OCSP Detection** — Detects the RSA or ECC family and OCSP intermediate used by your VM
5. **Store Inventory** — Checks the trust store for the expected root and intermediates
6. **Connectivity** — Tests TCP connectivity to AIA, CRL, and OCSP endpoints
7. **Summary** — Provides remediation guidance without printing unverified certificate installation commands

## Certificate Chain

IMDS attestation uses a 4-level certificate chain:

```
DigiCert Global Root G2 (Root CA)
  └── Microsoft TLS RSA Root G2 (cross-signed intermediate, NOT a root)
        └── Microsoft TLS G2 RSA CA OCSP xx (OCSP responder intermediate)
              └── CN=metadata.azure.com (leaf — from IMDS attested endpoint)
```

The example shows the RSA chain. The ECC chain uses DigiCert Global Root G3, the cross-signed Microsoft TLS ECC Root G2, and an ECC OCSP intermediate.

## Supported Distributions

| Distribution | Cert Path | Update Command | Tested |
|---|---|---|---|
| Ubuntu / Debian | `/usr/local/share/ca-certificates/` | `update-ca-certificates` | Ubuntu 22.04 ✅ |
| RHEL / CentOS / Oracle Linux / Azure Linux | `/etc/pki/ca-trust/source/anchors/` | `update-ca-trust` | RHEL 9.7 ✅ |
| SUSE / openSUSE | `/usr/share/pki/trust/anchors/` | `update-ca-certificates` | SUSE 15 SP6 ✅ |

## Prerequisites

- Root/sudo privileges
- `openssl` (installed by default on all Azure Linux images)
- `python3` (for PKCS#7 signature extraction)
- `curl` (for IMDS and connectivity checks)
- Must be executed within an Azure VM

## Usage

Run the script via Azure Run Command:

### Azure CLI

```bash
az vm run-command invoke \
    --resource-group <resource-group> \
    --name <vm-name> \
    --command-id RunShellScript \
    --scripts @Linux_IMDSValidation.sh
```

With auto-fix (downloads and verifies approved intermediates before changing the trust store):

```bash
az vm run-command invoke \
    --resource-group <resource-group> \
    --name <vm-name> \
    --command-id RunShellScript \
    --scripts @Linux_IMDSValidation.sh \
    --parameters "--autofix"
```

### Download and run locally

```bash
# Diagnostic only (default)
curl -sL https://raw.githubusercontent.com/Azure/azure-support-scripts/master/RunCommand/Linux/Linux_IMDSValidation/Linux_IMDSValidation.sh | sudo bash

# With auto-fix
curl -sL https://raw.githubusercontent.com/Azure/azure-support-scripts/master/RunCommand/Linux/Linux_IMDSValidation/Linux_IMDSValidation.sh | sudo bash -s -- --autofix
```

### Run from within the VM

```bash
chmod +x Linux_IMDSValidation.sh
sudo ./Linux_IMDSValidation.sh
```

## Certificate installation safeguards

AutoFix selects only the chain detected on the VM. The allowlist covers RSA variants `02`, `04`, `06`, `08`, `10`, `12`, `14`, and `16`, and ECC variants `02`, `04`, `06`, and `08`. AutoFix requires HTTPS without redirects, checks each downloaded intermediate against its pinned SHA-256 fingerprint, and validates the chain against the expected root already in the system trust bundle. AutoFix never installs a root. If the variant isn't allowlisted, a fingerprint differs, or chain validation fails, it does not install certificates.

For manual remediation, use the [Azure Certificate Authority Details](https://learn.microsoft.com/azure/security/fundamentals/azure-ca-details) and your distro's trust-store guidance. Verify certificate identity against an approved fingerprint source before converting or installing a certificate. DER-to-PEM conversion does not verify its identity.

## References

- [Azure Instance Metadata Service (IMDS)](https://learn.microsoft.com/azure/virtual-machines/instance-metadata-service)
- [IMDS Certificate Chain Issues (Linux)](https://learn.microsoft.com/troubleshoot/azure/virtual-machines/linux/linux-vm-imds-certissues)
- [IMDS Certificate Chain Issues (Windows)](https://learn.microsoft.com/troubleshoot/azure/virtual-machines/windows/windows-vm-imds-certissues)
- [Azure Certificate Authority Details](https://learn.microsoft.com/azure/security/fundamentals/azure-ca-details?tabs=certificate-authority-chains)

## Liability

As described in the [MIT license](../../../LICENSE.txt), these scripts are provided as-is with no warranty or liability associated with their use.

## Provide Feedback

We value your input. If you encounter problems with the scripts or ideas on how they can be improved please file an issue in the [Issues](https://github.com/Azure/azure-support-scripts/issues) section of the project.

## Known Issues
