#!/bin/bash
# Disclaimer:
#   The sample scripts are not supported under any Microsoft standard support
#   program or service. The sample scripts are provided AS IS without warranty
#   of any kind. Microsoft further disclaims all implied warranties including,
#   without limitation, any implied warranties of merchantability or of fitness
#   for a particular purpose. The entire risk arising out of the use or
#   performance of the sample scripts and documentation remains with you.
#
# Synopsis:
#   Validates Azure IMDS attestation certificate chain on Linux VMs.
#
# Description:
#   This script performs the following checks:
#   Phase 1 - Verifies the IMDS endpoint (169.254.169.254) is reachable
#   Phase 2 - Fetches the attested document and extracts the signing certificate
#   Phase 3 - Validates the certificate chain against the system trust store
#   Phase 4 - Detects which OCSP intermediate the VM is using
#   Phase 5 - Checks the trust store for known IMDS certificates
#   Phase 6 - Tests connectivity to AIA, CRL, and OCSP endpoints
#   Phase 7 - Summarizes findings and provides remediation guidance
#
# Notes:
#   Requires root/sudo privileges.
#   Requires openssl and python3.
#   Tested on Ubuntu 22.04, RHEL 9, SUSE 15.
#   Reference: https://aka.ms/AzVmIMDSValidation
#
# Usage:
#   ./Linux_IMDSValidation.sh              # Diagnostic only (default)
#   ./Linux_IMDSValidation.sh --autofix    # Download, install, re-validate

AUTOFIX=false
if [ "${1:-}" = "--autofix" ]; then
    AUTOFIX=true
fi

set -euo pipefail

WORK_DIR=$(mktemp -d)
trap 'rm -rf -- "$WORK_DIR"' EXIT

CA_DETAILS='https://learn.microsoft.com/azure/security/fundamentals/azure-ca-details'
# Keep the SHA-256 catalog in sync with Windows_IMDSValidation.ps1.
declare -A ROOT_SHA256=(
    [RSA]='CB3CCBB76031E5E0138F8DD39A23F9DE47FFC35E43C1144CEA27D46A5AB1CB5F'
    [ECC]='31AD6648F8104138C738F39EA4320133393E3A18CC02296EF97C2AC9EF6731D0'
)
declare -A CROSS_SIGN_SHA256=(
    [RSA]='DDCD1E8A20638D4AAFF7201BB1D56452ACD2C759F1686BDC38F73DD15732BDC2'
    [ECC]='61799E3594F6FA6C9F619031E4A3C9F643FDA38C083704A5075E5709A21B1AB7'
)
declare -A OCSP_SHA256=(
    [RSA-02]='EA7A25255D111FC3CE4CB8FABE3ADF9C27BBE6DB203F955066BAB4C5A71F3D08'
    [RSA-04]='AC8EA9F2874FD368A3E778B1A0B165EE898DB9B9687C17EDCDC76908AB58C82C'
    [RSA-06]='16B74B335C6F9801CFC499E39CC292F6D13C5191BE87126226403819DA4AD213'
    [RSA-08]='885451307A4ABF298BB28ADD793EC7826629B057ECA79E6F51DC51F42CD64A2D'
    [RSA-10]='6EBFF927297A5B3AAF5EAE672252C36A5158473FA5BBF0E29508D5528358F83B'
    [RSA-12]='D9280DDA01FCDFE208955CC7FBEF27C3909C0A05D2C2E24E27DBB33C3BE5889C'
    [RSA-14]='B2ABE84672548695C111FF9A9D6D8D55EABABF2FC311D02ECF86A93CD7FCE361'
    [RSA-16]='38D895F5105BC2545822C17A2444F4B0EA3D298D2C15A38296AA7295A3D85CE9'
    [ECC-02]='8A7B34C8E82EFB3B5B416671230729FAD2E26279383FB2993ED2920BD6E21241'
    [ECC-04]='36A52BC5A51CA90DF18A1BAFF92982301582A54C2BBE4F8D618D96D2E830A501'
    [ECC-06]='27B122BC1DBE12C88B1ACBEBC33030BDBCCF4DE724EC8E82266513D0797C097A'
    [ECC-08]='C72C4B58522EE034B49A26EE822BC4D67C8D348756C5BB373B6A2D7B821A97B0'
)

echo "====================================================="
echo " Azure IMDS Attestation Certificate Chain Validator"
echo " Reference: https://aka.ms/AzVmIMDSValidation"
echo "====================================================="

# ---- Phase 1: IMDS Reachability ----
echo ""
echo "[Phase 1] IMDS Endpoint Reachability"
echo "-------------------------------------"
if curl -s --connect-timeout 5 -H "Metadata:true" "http://169.254.169.254/metadata/instance?api-version=2021-02-01" -o /dev/null; then
    echo "  [PASS] 169.254.169.254 is reachable"
else
    echo "  [FAIL] 169.254.169.254 is NOT reachable"
    echo "  Action: Check firewall rules and network configuration."
    echo "  Note: IMDS uses a link-local address handled by the hypervisor."
    echo "        Guest OS route changes cannot block IMDS; only firewall rules can."
    exit 1
fi

# ---- Phase 2: Attestation Fetch ----
echo ""
echo "[Phase 2] IMDS Attested Document"
echo "--------------------------------"
ATTESTED_JSON=$(curl -s -H "Metadata:true" "http://169.254.169.254/metadata/attested/document?api-version=2018-10-01")
if [ -z "$ATTESTED_JSON" ]; then
    echo "  [FAIL] Cannot retrieve attested document"
    exit 1
fi

python3 -c "
import json, sys, base64
doc = json.loads(sys.argv[1])
sig = base64.b64decode(doc['signature'])
with open(sys.argv[2], 'wb') as f:
    f.write(sig)
print('  [PASS] Attested document retrieved ({} bytes signature)'.format(len(sig)))
" "$ATTESTED_JSON" "$WORK_DIR/imds_sig.der"

# Extract cert from PKCS#7 envelope
openssl pkcs7 -in "$WORK_DIR/imds_sig.der" -inform DER -print_certs -out "$WORK_DIR/imds_cert.pem" 2>/dev/null

LEAF_SUBJECT=$(openssl x509 -in "$WORK_DIR/imds_cert.pem" -noout -subject 2>/dev/null)
LEAF_ISSUER=$(openssl x509 -in "$WORK_DIR/imds_cert.pem" -noout -issuer 2>/dev/null)
LEAF_DATES=$(openssl x509 -in "$WORK_DIR/imds_cert.pem" -noout -dates 2>/dev/null)

echo "  Leaf: $LEAF_SUBJECT"
echo "  Issuer: $LEAF_ISSUER"
echo "  $LEAF_DATES"

# ---- Phase 3: Chain Validation ----
echo ""
echo "[Phase 3] Certificate Chain Validation"
echo "--------------------------------------"
if VERIFY_RESULT=$(openssl verify "$WORK_DIR/imds_cert.pem" 2>&1); then
    echo "  [PASS] Certificate chain validates successfully"
    CHAIN_OK=true
else
    echo "  [FAIL] Certificate chain validation failed"
    echo "  $VERIFY_RESULT"
    CHAIN_OK=false
fi

# ---- Phase 4: OCSP Detection ----
echo ""
echo "[Phase 4] OCSP Intermediate Detection"
echo "--------------------------------------"
OCSP_NUM=unknown
CERT_FAMILY=unknown
ROOT_NAME=unknown
ISSUER_RFC2253=$(openssl x509 -in "$WORK_DIR/imds_cert.pem" -noout -issuer -nameopt RFC2253)
if [[ "$ISSUER_RFC2253" =~ (^issuer=|,)CN=Microsoft\ TLS\ G2\ (RSA|ECC)\ CA\ OCSP\ ([0-9]{2})(,|$) ]]; then
    CERT_FAMILY=${BASH_REMATCH[2]}
    OCSP_NUM=${BASH_REMATCH[3]}
    if [[ "$CERT_FAMILY" == RSA ]]; then ROOT_NAME='DigiCert Global Root G2'; else ROOT_NAME='DigiCert Global Root G3'; fi
fi
echo "  Your VM uses OCSP intermediate: $CERT_FAMILY $OCSP_NUM"
if [ "$OCSP_NUM" = "unknown" ]; then
    echo "  [WARN] Could not detect OCSP number from issuer"
    echo "         Issuer: $LEAF_ISSUER"
else
    echo "  Certificate reference: $CA_DETAILS"
fi

# ---- Phase 5: Trust Store Check ----
echo ""
echo "[Phase 5] Trust Store Inventory"
echo "-------------------------------"

# Detect trust store location
if [ -f /etc/ssl/certs/ca-certificates.crt ]; then
    TRUST_STORE="/etc/ssl/certs/ca-certificates.crt"
elif [ -f /etc/pki/tls/certs/ca-bundle.crt ]; then
    TRUST_STORE="/etc/pki/tls/certs/ca-bundle.crt"
elif [ -f /var/lib/ca-certificates/ca-bundle.pem ]; then
    TRUST_STORE="/var/lib/ca-certificates/ca-bundle.pem"
elif [ -f /etc/ssl/ca-bundle.pem ]; then
    TRUST_STORE="/etc/ssl/ca-bundle.pem"
else
    TRUST_STORE="unknown"
fi
echo "  Trust store: $TRUST_STORE"

if [[ "$TRUST_STORE" != unknown && "$CERT_FAMILY" != unknown ]]; then
    SUBJECTS=$(awk -v cmd='openssl x509 -noout -subject' '/BEGIN/{close(cmd)};{print | cmd}' "$TRUST_STORE" 2>/dev/null)
    for label in "$ROOT_NAME" "Microsoft TLS $CERT_FAMILY Root G2" "Microsoft TLS G2 $CERT_FAMILY CA OCSP $OCSP_NUM"; do
        if grep -Fqi -- "$label" <<< "$SUBJECTS"; then
            echo "  [OK]   $label"
        else
            echo "  [MISS] $label"
        fi
    done
fi

# ---- Phase 6: Connectivity Check ----
echo ""
echo "[Phase 6] AIA / CRL / OCSP Endpoint Connectivity"
echo "-------------------------------------------------"

declare -A TARGETS
TARGETS=(
    ["AIA: cacerts.digicert.com"]="cacerts.digicert.com"
    ["AIA: caissuers.microsoft.com"]="caissuers.microsoft.com"
    ["AIA: www.microsoft.com"]="www.microsoft.com"
    ["CRL: crl3.digicert.com"]="crl3.digicert.com"
    ["CRL: crl4.digicert.com"]="crl4.digicert.com"
    ["OCSP: ocsp.digicert.com"]="ocsp.digicert.com"
    ["OCSP: oneocsp.microsoft.com"]="oneocsp.microsoft.com"
)

BLOCKED=0
for label in "${!TARGETS[@]}"; do
    host="${TARGETS[$label]}"
    if curl -s --connect-timeout 5 -o /dev/null "http://$host" 2>/dev/null; then
        echo "  [+] $label"
    else
        echo "  [-] $label - BLOCKED"
        BLOCKED=$((BLOCKED + 1))
    fi
done

# ---- Phase 7: Clock Skew Detection ----
echo ""
echo "[Phase 7] System Clock Validation"
echo "----------------------------------"
CLOCK_SKEW=false

# Try chrony first, then ntpd, then manual date comparison
if command -v chronyc &>/dev/null; then
    OFFSET=$(chronyc tracking 2>/dev/null | grep "System time" | sed -n 's/.*: \([0-9.]*\) seconds.*/\1/p' || true)
    if [ -n "$OFFSET" ]; then
        OFFSET_INT=$(echo "$OFFSET" | cut -d. -f1)
        if [ "${OFFSET_INT:-0}" -gt 300 ]; then
            echo "  [FAIL] Clock offset: ${OFFSET}s (chrony)"
            echo "         Certs may appear expired or not-yet-valid."
            echo "         Fix: sudo chronyc makestep"
            CLOCK_SKEW=true
        elif [ "${OFFSET_INT:-0}" -gt 60 ]; then
            echo "  [WARN] Clock offset: ${OFFSET}s (chrony)"
        else
            echo "  [PASS] Clock offset: ${OFFSET}s (within tolerance)"
        fi
    else
        echo "  [WARN] Could not parse chrony output"
    fi
elif command -v ntpq &>/dev/null; then
    OFFSET=$(ntpq -p 2>/dev/null | tail -1 | awk '{print $9}')
    if [ -n "$OFFSET" ]; then
        OFFSET_ABS=${OFFSET#-}
        if [ "${OFFSET_ABS%%.*}" -gt 300000 ] 2>/dev/null; then
            echo "  [FAIL] Clock offset: ${OFFSET}ms (ntpd)"
            echo "         Fix: sudo ntpdate time.windows.com"
            CLOCK_SKEW=true
        else
            echo "  [PASS] Clock offset: ${OFFSET}ms (ntpd)"
        fi
    else
        echo "  [WARN] Could not parse ntpq output"
    fi
else
    echo "  [WARN] No NTP client found (chrony/ntpd). Cannot check clock accuracy."
fi

# ---- Phase 8: Certificate Expiry Check ----
echo ""
echo "[Phase 8] Certificate Expiry Check"
echo "-----------------------------------"
EXPIRED_CERTS=0
EXPIRING_CERTS=0
NOW_EPOCH=$(date +%s)
WARN_DAYS=60
WARN_SECS=$((WARN_DAYS * 86400))

check_cert_expiry() {
    local certfile="$1"
    local label="$2"
    if [ -f "$certfile" ]; then
        local enddate
        enddate=$(openssl x509 -in "$certfile" -noout -enddate 2>/dev/null | cut -d= -f2)
        if [ -n "$enddate" ]; then
            local end_epoch
            end_epoch=$(date -d "$enddate" +%s 2>/dev/null)
            if [ -n "$end_epoch" ]; then
                local remaining=$((end_epoch - NOW_EPOCH))
                local days_left=$((remaining / 86400))
                if [ "$remaining" -lt 0 ]; then
                    echo "  [FAIL] $label - EXPIRED ($enddate)"
                    EXPIRED_CERTS=$((EXPIRED_CERTS + 1))
                elif [ "$remaining" -lt "$WARN_SECS" ]; then
                    echo "  [WARN] $label - expires in $days_left days ($enddate)"
                    EXPIRING_CERTS=$((EXPIRING_CERTS + 1))
                else
                    echo "  [OK]   $label - valid until $enddate ($days_left days)"
                fi
            fi
        fi
    fi
}

# Check installed Microsoft TLS certs across distro paths
for certdir in /usr/local/share/ca-certificates /etc/pki/ca-trust/source/anchors /usr/share/pki/trust/anchors; do
    if [ -d "$certdir" ]; then
        for cert in "$certdir"/microsoft-*.crt; do
            [ -f "$cert" ] && check_cert_expiry "$cert" "$(basename "$cert")"
        done
    fi
done

# Also check the leaf cert from IMDS
if [ -f "$WORK_DIR/imds_cert.pem" ]; then
    check_cert_expiry "$WORK_DIR/imds_cert.pem" "IMDS leaf cert (metadata.azure.com)"
fi

if [ "$BLOCKED" -gt 0 ] && [ "$((EXPIRED_CERTS + EXPIRING_CERTS))" -gt 0 ]; then
    echo ""
    echo "  [ALERT] AIA is blocked AND certificates are expiring/expired."
    echo "          This VM cannot auto-download replacements."
fi

# ---- Phase 9: Proxy Check ----
echo ""
echo "[Phase 9] Proxy Configuration"
echo "------------------------------"
PROXY_DETECTED=false
if [ -n "${http_proxy:-}" ] || [ -n "${https_proxy:-}" ] || [ -n "${HTTP_PROXY:-}" ] || [ -n "${HTTPS_PROXY:-}" ]; then
    echo "  [INFO] Proxy detected:"
    [ -n "${http_proxy:-}" ] && echo "         http_proxy=$http_proxy"
    [ -n "${https_proxy:-}" ] && echo "         https_proxy=$https_proxy"
    [ -n "${HTTP_PROXY:-}" ] && echo "         HTTP_PROXY=$HTTP_PROXY"
    [ -n "${HTTPS_PROXY:-}" ] && echo "         HTTPS_PROXY=$HTTPS_PROXY"
    echo "         If AIA endpoints are blocked, add them to no_proxy."
    PROXY_DETECTED=true
else
    echo "  [OK]   No proxy environment variables set"
fi

# ---- Phase 10: Summary and remediation guidance ----
echo ""
echo "====================================================="
echo "[Summary]"
echo "====================================================="

if [ "$CHAIN_OK" = true ] && [ "$BLOCKED" -eq 0 ] && [ "$CLOCK_SKEW" = false ] && [ "$EXPIRED_CERTS" -eq 0 ]; then
    echo "  ALL CHECKS PASSED"
    echo "  IMDS attestation certificate chain is healthy."
else
    if [ "$CHAIN_OK" = false ]; then
        echo ""
        echo "  CERTIFICATE CHAIN FAILED"
        echo "  Use --autofix for supported, fingerprint-verified intermediates."
        echo "  Otherwise consult $CA_DETAILS and your distro's certificate guidance."
        echo "  Verify certificate fingerprints against an approved source before manual installation."
    fi

    if [ "$BLOCKED" -gt 0 ]; then
        echo ""
        echo "  CONNECTIVITY ISSUES ($BLOCKED endpoint(s) blocked):"
        echo "    Configure firewall to allow port 80 outbound to"
        echo "    AIA, CRL, and OCSP endpoints listed above."
        echo "    Reference: https://learn.microsoft.com/azure/security/fundamentals/azure-ca-details#certificate-downloads-and-revocation-lists"
    fi
fi

echo ""
if [[ "$CERT_FAMILY" != unknown ]]; then
    echo "Chain: $ROOT_NAME > Microsoft TLS $CERT_FAMILY Root G2 (cross-sign) > OCSP $CERT_FAMILY $OCSP_NUM > Leaf"
fi
echo "Additional Information: https://aka.ms/AzVmIMDSValidation"

# ---- AutoFix Phase ----
if [ "$AUTOFIX" = true ] && [ "$CHAIN_OK" = false ]; then
    echo ""
    echo "============================================="
    echo " AutoFix: Attempting certificate remediation"
    echo "============================================="

    # Fix clock skew first
    if [ "$CLOCK_SKEW" = true ]; then
        echo ""
        echo "  Fixing clock skew..."
        if command -v chronyc &>/dev/null; then
            chronyc makestep 2>/dev/null && echo "  [OK] Clock resynced (chrony)" || echo "  [FAIL] chronyc makestep failed"
        elif command -v ntpdate &>/dev/null; then
            ntpdate time.windows.com 2>/dev/null && echo "  [OK] Clock resynced (ntpdate)" || echo "  [FAIL] ntpdate failed"
        else
            echo "  [WARN] No NTP client available to fix clock"
        fi
    fi

    # Detect distro for cert install path
    if [ -f /etc/os-release ]; then
        . /etc/os-release
    fi

    case "${ID:-unknown}" in
        ubuntu|debian)
            CERT_DIR=/usr/local/share/ca-certificates
            REFRESH_TRUST=update-ca-certificates
            ;;
        rhel|centos|ol|almalinux|rocky|mariner|azurelinux)
            CERT_DIR=/etc/pki/ca-trust/source/anchors
            REFRESH_TRUST=update-ca-trust
            ;;
        sles|opensuse*)
            CERT_DIR=/usr/share/pki/trust/anchors
            REFRESH_TRUST=update-ca-certificates
            ;;
        *)
            echo "  [FAIL] AutoFix does not support distro: ${ID:-unknown}"
            exit 1
            ;;
    esac

    fetch_verified_cert() {
        local url="$1" expected="$2" output="$3"
        local der="$output.der" fingerprint status
        # Disable curl config and redirects; accept only a successful HTTPS response.
        if ! status=$(curl -q --proto '=https' --fail --silent --show-error \
            --connect-timeout 10 --max-time 30 --output "$der" --write-out '%{http_code}' "$url") ||
            [[ "$status" != 200 ]]; then
            echo "  [FAIL] Certificate download failed: $url" >&2
            return 1
        fi
        if ! openssl x509 -inform DER -in "$der" -out "$output" ||
            ! fingerprint=$(openssl x509 -in "$output" -noout -sha256 -fingerprint); then
            echo "  [FAIL] Unable to read downloaded certificate: $url" >&2
            return 1
        fi
        fingerprint=${fingerprint#*=}
        if [[ "${fingerprint//:/}" != "$expected" ]]; then
            echo "  [FAIL] Certificate fingerprint mismatch: $url" >&2
            return 1
        fi
    }

    OCSP_PIN=${OCSP_SHA256[$CERT_FAMILY-$OCSP_NUM]:-}
    if [[ -z "$OCSP_PIN" ]]; then
        echo "  [FAIL] No approved fingerprint for OCSP intermediate $CERT_FAMILY $OCSP_NUM; trust store unchanged."
        exit 1
    fi
    if [[ $EUID -ne 0 || ! -d "$CERT_DIR" ]] || ! command -v "$REFRESH_TRUST" >/dev/null; then
        echo "  [FAIL] AutoFix requires root and an available distro trust store."
        exit 1
    fi

    CROSS_SIGN_CERT="$WORK_DIR/microsoft-tls-${CERT_FAMILY,,}-root-g2.crt"
    OCSP_CERT="$WORK_DIR/microsoft-tls-g2-${CERT_FAMILY,,}-ca-ocsp-${OCSP_NUM}.crt"
    CROSS_SIGN_URL="https://www.microsoft.com/pkiops/certs/Microsoft%20TLS%20${CERT_FAMILY}%20Root%20G2%20-%20xsign.crt"
    OCSP_URL="https://www.microsoft.com/pkiops/certs/Microsoft%20TLS%20G2%20${CERT_FAMILY}%20CA%20OCSP%20${OCSP_NUM}.crt"
    if ! fetch_verified_cert "$CROSS_SIGN_URL" "${CROSS_SIGN_SHA256[$CERT_FAMILY]}" "$CROSS_SIGN_CERT" ||
        ! fetch_verified_cert "$OCSP_URL" "$OCSP_PIN" "$OCSP_CERT"; then
        echo "  [FAIL] Certificate verification failed; trust store unchanged."
        exit 1
    fi

    cat "$OCSP_CERT" "$CROSS_SIGN_CERT" > "$WORK_DIR/intermediates.pem"
    if [[ "$TRUST_STORE" == unknown ]] || ! python3 - "$TRUST_STORE" "${ROOT_SHA256[$CERT_FAMILY]}" > "$WORK_DIR/root.pem" <<'PY'
import hashlib
import re
import ssl
import sys

with open(sys.argv[1], encoding="ascii", errors="replace") as bundle:
    for cert in re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", bundle.read(), re.S):
        if hashlib.sha256(ssl.PEM_cert_to_DER_cert(cert)).hexdigest().upper() == sys.argv[2]:
            print(cert)
            break
    else:
        sys.exit(1)
PY
    then
        echo "  [FAIL] Expected root is not in the system trust bundle; trust store unchanged."
        exit 1
    fi
    if ! VERIFY2=$(openssl verify -trusted "$WORK_DIR/root.pem" -untrusted "$WORK_DIR/intermediates.pem" "$WORK_DIR/imds_cert.pem" 2>&1) ||
        ! VERIFY2=$(openssl verify -untrusted "$WORK_DIR/intermediates.pem" "$WORK_DIR/imds_cert.pem" 2>&1); then
        echo "  [FAIL] Chain does not validate with the verified intermediates; trust store unchanged."
        echo "  $VERIFY2"
        exit 1
    fi
    if ! install -m 0644 "$CROSS_SIGN_CERT" "$OCSP_CERT" "$CERT_DIR/" || ! "$REFRESH_TRUST"; then
        echo "  [FAIL] Trust store installation or refresh failed; review the output above."
        exit 1
    fi

    if VERIFY2=$(openssl verify "$WORK_DIR/imds_cert.pem" 2>&1); then
        echo "  [PASS] Certificate chain now validates successfully!"
    else
        echo "  [FAIL] Chain still fails after remediation."
        echo "  $VERIFY2"
        exit 1
    fi
elif [ "$AUTOFIX" = true ] && [ "$CHAIN_OK" = true ]; then
    echo ""
    echo "  [INFO] AutoFix: Chain already validates. No action needed."
fi

echo "Script completed."
