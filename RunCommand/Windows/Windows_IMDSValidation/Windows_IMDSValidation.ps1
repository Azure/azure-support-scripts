<# 
Disclaimer:
    The sample scripts are not supported under any Microsoft standard support program or service.
    The sample scripts are provided AS IS without warranty of any kind.
    Microsoft further disclaims all implied warranties including, without limitation, any implied warranties of merchantability
    or of fitness for a particular purpose.
    The entire risk arising out of the use or performance of the sample scripts and documentation remains with you.
    In no event shall Microsoft, its authors, or anyone else involved in the creation, production,
    or delivery of the scripts be liable for any damages whatsoever (including, without limitation,
    damages for loss of business profits, business interruption, loss of business information, or other pecuniary loss)
    arising out of the use of or inability to use the sample scripts or documentation,
    even if Microsoft has been advised of the possibility of such damages.

    For more details, see: https://aka.ms/AzVmIMDSValidation

.SYNOPSIS
    Validates Azure Instance Metadata Service (IMDS) attestation and certificate chain on Azure VMs.

.DESCRIPTION
    This script performs the following checks:
    Phase 1 - Verifies the IMDS endpoint (169.254.169.254) is reachable
    Phase 2 - Fetches the attested document and extracts the signing certificate
    Phase 3 - Builds the certificate chain and identifies the EXACT certificate
              that is missing or invalid (not just the leaf cert issuer)
    Phase 4 - Inventories the local certificate stores for all IMDS-relevant certs
    Phase 5 - Tests TCP connectivity to AIA, CRL, and OCSP endpoints
    Phase 6 - Provides an actionable summary with specific download URLs

.NOTES
    Requires administrator privileges.
    Tested on Windows Server 2016, 2019, 2022, 2025.
    Run via Azure Run Command or locally in an elevated PowerShell session.

.EXAMPLE
    Run as administrator:
    PS> .\Windows_IMDSValidation.ps1

.EXAMPLE
    Run with auto-fix (downloads and installs missing certificates, then re-validates):
    PS> .\Windows_IMDSValidation.ps1 -AutoFix

.PARAMETER AutoFix
    When specified, the script attempts to install missing certificates from its
    fingerprint allowlist via HTTPS, then re-validates the chain.
    Default is diagnostic-only (no changes).
#>

param(
    [switch]$AutoFix = $false
)

# ---- Display banner ----------------------------------------------------------
Write-Host "=====================================================" -ForegroundColor Cyan
Write-Host " Azure IMDS Attestation Certificate Chain Validator"   -ForegroundColor Cyan
Write-Host " Reference: https://aka.ms/AzVmIMDSValidation"        -ForegroundColor Cyan
Write-Host "=====================================================" -ForegroundColor Cyan

# ---- Safety checks -----------------------------------------------------------
function Assert-Admin {
    $isAdmin = ([Security.Principal.WindowsPrincipal] `
        [Security.Principal.WindowsIdentity]::GetCurrent()
    ).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    if (-not $isAdmin) {
        Write-Host "[FAIL] Please run this script as Administrator." -ForegroundColor Red
        exit 1
    }
}
Assert-Admin

# ---- Known IMDS Attestation Certificate Chain --------------------------------
# Keep the SHA-256 catalog in sync with Linux_IMDSValidation.sh. Both scripts run standalone.
$RootPins = @{
    RSA = 'DF3C24F9BFD666761B268073FE06D1CC8D4F82A4 CB3CCBB76031E5E0138F8DD39A23F9DE47FFC35E43C1144CEA27D46A5AB1CB5F'
    ECC = '7E04DE896A3E666D00E687D33FFAD93BE83D349E 31AD6648F8104138C738F39EA4320133393E3A18CC02296EF97C2AC9EF6731D0'
}
$CrossSignPins = @{
    RSA = 'B5EE89E77326AB2BF1775BD99C19A28947FF8184 DDCD1E8A20638D4AAFF7201BB1D56452ACD2C759F1686BDC38F73DD15732BDC2'
    ECC = '7FA05ACF9B4AABB0DE0CFAFA297DDF92FDC5F3F5 61799E3594F6FA6C9F619031E4A3C9F643FDA38C083704A5075E5709A21B1AB7'
}
$OcspPins = @{
    'RSA-02' = 'F8A408B8FBEEA077B75738658641BE77154720EB EA7A25255D111FC3CE4CB8FABE3ADF9C27BBE6DB203F955066BAB4C5A71F3D08'
    'RSA-04' = 'DA6D0400641B45AECC595D24E5037AA6BC09C358 AC8EA9F2874FD368A3E778B1A0B165EE898DB9B9687C17EDCDC76908AB58C82C'
    'RSA-06' = '88283C78D08489718F78CD2B797333765164E911 16B74B335C6F9801CFC499E39CC292F6D13C5191BE87126226403819DA4AD213'
    'RSA-08' = 'DDBD3DA5C09386CC36CFEC4680F17084BA7A5628 885451307A4ABF298BB28ADD793EC7826629B057ECA79E6F51DC51F42CD64A2D'
    'RSA-10' = 'B663D8413CA35F3F22643CCBC2D3250700916B1A 6EBFF927297A5B3AAF5EAE672252C36A5158473FA5BBF0E29508D5528358F83B'
    'RSA-12' = 'D3089DF9F47490887045B91D3FDEF6ED87F02F52 D9280DDA01FCDFE208955CC7FBEF27C3909C0A05D2C2E24E27DBB33C3BE5889C'
    'RSA-14' = '55D9B33BDC16DDB3B663F1771F96D4324C118073 B2ABE84672548695C111FF9A9D6D8D55EABABF2FC311D02ECF86A93CD7FCE361'
    'RSA-16' = '27E6663299D340DFE54571CECCEC01BE74495DC6 38D895F5105BC2545822C17A2444F4B0EA3D298D2C15A38296AA7295A3D85CE9'
    'ECC-02' = '336D3E5451315294F6E1E7CFDA84E51C8B1E4054 8A7B34C8E82EFB3B5B416671230729FAD2E26279383FB2993ED2920BD6E21241'
    'ECC-04' = '5BFF3CC51FB9C1CCE0D52F754427347545E583C5 36A52BC5A51CA90DF18A1BAFF92982301582A54C2BBE4F8D618D96D2E830A501'
    'ECC-06' = '9BC57546ACBDB29E388CD1791B43DE4F659B844B 27B122BC1DBE12C88B1ACBEBC33030BDBCCF4DE724EC8E82266513D0797C097A'
    'ECC-08' = 'F1C0A1828C10B43F9C651FDFC494832174BE8D07 C72C4B58522EE034B49A26EE822BC4D67C8D348756C5BB373B6A2D7B821A97B0'
}

function New-ImdsCatalogEntry {
    param($Name, $Pins, $Type, $Store, $Url)
    $thumbprint, $sha256 = $Pins -split ' '
    [PSCustomObject]@{
        CN = $Name; Thumbprint = $thumbprint; Sha256 = $sha256; Type = $Type
        Store = $Store; Location = 'LocalMachine'; DownloadUrl = $Url
    }
}

function Get-ImdsRepairChain {
    param([string]$IssuerName)

    if ($IssuerName -cmatch '^Microsoft TLS G2 (RSA|ECC) CA OCSP ([0-9]{2})$') {
        $family = $Matches[1]
        $variant = $Matches[2]
        $key = "$family-$variant"
        if ($OcspPins.ContainsKey($key)) {
            $root = if ($family -eq 'RSA') { 'G2' } else { 'G3' }
            $base = 'https://www.microsoft.com/pkiops/certs/'
            New-ImdsCatalogEntry $IssuerName $OcspPins[$key] 'OCSP Intermediate' 'CA' `
                "${base}Microsoft%20TLS%20G2%20${family}%20CA%20OCSP%20${variant}.crt"
            New-ImdsCatalogEntry "Microsoft TLS $family Root G2" $CrossSignPins[$family] 'Cross-signed intermediate' 'CA' `
                "${base}Microsoft%20TLS%20${family}%20Root%20G2%20-%20xsign.crt"
            New-ImdsCatalogEntry "DigiCert Global Root $root" $RootPins[$family] 'Root CA' 'Root' `
                "https://cacerts.digicert.com/DigiCertGlobalRoot${root}.crt"
        }
    }
}

# ---- Phase 1: IMDS Reachability ---------------------------------------------
Write-Host "`n[Phase 1] IMDS Endpoint Reachability" -ForegroundColor Cyan
Write-Host "-------------------------------------" -ForegroundColor Cyan
try {
    $tcp = Test-NetConnection -ComputerName 169.254.169.254 -Port 80 -WarningAction SilentlyContinue
    if ($tcp.TcpTestSucceeded) {
        Write-Host "  [PASS] 169.254.169.254:80 is reachable" -ForegroundColor Green
    } else {
        Write-Host "  [FAIL] 169.254.169.254:80 is NOT reachable" -ForegroundColor Red
        Write-Host "  Action: Check routing table, firewall, and proxy settings." -ForegroundColor Yellow
        Write-Host "  Reference: https://learn.microsoft.com/troubleshoot/azure/virtual-machines/windows/windows-vm-imds-connection" -ForegroundColor Yellow
        Write-Host "`nScript cannot continue without IMDS connectivity." -ForegroundColor Red
        exit 1
    }
} catch {
    Write-Host "  [FAIL] Network test error: $($_.Exception.Message)" -ForegroundColor Red
    exit 1
}

# ---- Phase 2: Attestation Fetch ---------------------------------------------
Write-Host "`n[Phase 2] IMDS Attested Document" -ForegroundColor Cyan
Write-Host "--------------------------------" -ForegroundColor Cyan
try {
    $attestedDoc = Invoke-RestMethod -Headers @{"Metadata"="true"} -Method GET `
        -Uri http://169.254.169.254/metadata/attested/document?api-version=2018-10-01
    $signature = [System.Convert]::FromBase64String($attestedDoc.signature)
    $cert = [System.Security.Cryptography.X509Certificates.X509Certificate2]($signature)

    Write-Host "  [PASS] Attested document retrieved successfully" -ForegroundColor Green
    Write-Host "  Leaf Subject   : $($cert.Subject)"
    Write-Host "  Leaf Issuer    : $($cert.Issuer)"
    Write-Host "  Leaf Thumbprint: $($cert.Thumbprint)"
    Write-Host "  Valid          : $($cert.NotBefore.ToString('yyyy-MM-dd')) to $($cert.NotAfter.ToString('yyyy-MM-dd'))"
} catch {
    Write-Host "  [FAIL] Cannot retrieve attested document: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host "  Action: Verify IMDS endpoint connectivity and VM configuration." -ForegroundColor Yellow
    Write-Host "  Reference: https://aka.ms/AzVmIMDSValidation" -ForegroundColor Yellow
    exit 1
}

# ---- Phase 3: Certificate Chain Validation -----------------------------------
Write-Host "`n[Phase 3] Certificate Chain Validation" -ForegroundColor Cyan
Write-Host "--------------------------------------" -ForegroundColor Cyan

$chain = New-Object System.Security.Cryptography.X509Certificates.X509Chain
$chain.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::Online
$chainBuilt = $chain.Build($cert)

$chainErrors = @()

Write-Host "`n  Chain Elements ($($chain.ChainElements.Count) certificates found):"
for ($i = 0; $i -lt $chain.ChainElements.Count; $i++) {
    $element = $chain.ChainElements[$i]
    $elCert = $element.Certificate
    $elStatus = $element.ChainElementStatus

    if ($elStatus.Count -eq 0) {
        Write-Host "  [$i] [OK]   $($elCert.Subject)" -ForegroundColor Green
        Write-Host "             Thumbprint: $($elCert.Thumbprint)"
    } else {
        Write-Host "  [$i] [FAIL] $($elCert.Subject)" -ForegroundColor Red
        Write-Host "             Thumbprint: $($elCert.Thumbprint)"
        Write-Host "             Issuer    : $($elCert.Issuer)"
        foreach ($s in $elStatus) {
            $statusInfo = "$($s.StatusInformation)".Trim()
            Write-Host "             Status    : $($s.Status) - $statusInfo" -ForegroundColor Yellow
        }

        # Identify which cert is ACTUALLY missing by checking the issuer
        $issuerCN = ($elCert.Issuer -replace 'CN=','').Split(',')[0].Trim()
        $knownIssuer = $KnownCerts | Where-Object { $_.CN -eq $issuerCN }
        if ($knownIssuer) {
            Write-Host "             >> The issuer certificate may be missing:" -ForegroundColor Red
            Write-Host "                Name    : $($knownIssuer.CN)" -ForegroundColor Yellow
            Write-Host "                Type    : $($knownIssuer.Type)" -ForegroundColor Yellow
            Write-Host "                Download: $($knownIssuer.DownloadUrl)" -ForegroundColor Yellow
            Write-Host "                Store   : $($knownIssuer.Location)\$($knownIssuer.Store)" -ForegroundColor Yellow
        }

        $chainErrors += [PSCustomObject]@{
            Index   = $i
            Subject = $elCert.Subject
            Issuer  = $elCert.Issuer
            Status  = ($elStatus | ForEach-Object { $_.Status }) -join ', '
        }
    }
}

if ($chain.ChainStatus.Count -gt 0) {
    Write-Host "`n  Overall chain status:" -ForegroundColor Yellow
    foreach ($s in $chain.ChainStatus) {
        $statusInfo = "$($s.StatusInformation)".Trim()
        Write-Host "    $($s.Status): $statusInfo" -ForegroundColor Yellow
    }
}

if ($chainBuilt -and $chainErrors.Count -eq 0) {
    Write-Host "`n  [PASS] Certificate chain validated successfully." -ForegroundColor Green
} else {
    Write-Host "`n  [FAIL] Certificate chain validation failed." -ForegroundColor Red
}

# ---- Phase 4: Certificate Store Inventory ------------------------------------
Write-Host "`n[Phase 4] Certificate Store Inventory" -ForegroundColor Cyan
Write-Host "-------------------------------------" -ForegroundColor Cyan

# Build the check list from actual chain certs and the selected catalog chain.
# IMDS rotates OCSP intermediates (02, 04, 06, 08, 10, 12, 14, 16), so we check
# whatever the VM is actually using, not just hardcoded thumbprints.
$issuerName = $cert.GetNameInfo([System.Security.Cryptography.X509Certificates.X509NameType]::SimpleName, $true)
$KnownCerts = @(Get-ImdsRepairChain -IssuerName $issuerName)
$certsToCheck = @()

# Add certs discovered in the actual chain (skip the leaf at index 0)
if ($chain.ChainElements.Count -gt 1) {
    for ($ci = 1; $ci -lt $chain.ChainElements.Count; $ci++) {
        $ec = $chain.ChainElements[$ci].Certificate
        $cn = ($ec.Subject -replace 'CN=','').Split(',')[0].Trim()

        # Determine expected store
        $expectedStore = "CA"
        if ($ec.Subject -eq $ec.Issuer) {
            $expectedStore = "Root"
        }
        $knownMatch = $KnownCerts | Where-Object { $_.Thumbprint -eq $ec.Thumbprint }
        if ($knownMatch) {
            $expectedStore = $knownMatch.Store
        }

        $certsToCheck += [PSCustomObject]@{
            CN          = $cn
            Thumbprint  = $ec.Thumbprint
            Type        = if ($knownMatch) { $knownMatch.Type } else { "Chain intermediate (detected)" }
            Store       = $expectedStore
            Location    = "LocalMachine"
            DownloadUrl = if ($knownMatch) { $knownMatch.DownloadUrl } else { "See https://learn.microsoft.com/azure/security/fundamentals/azure-ca-details" }
            Source      = "chain"
        }
    }
}

# Add any known certs not already in the list (covers certs that weren't in this chain)
foreach ($known in $KnownCerts) {
    if (-not ($certsToCheck | Where-Object { $_.Thumbprint -eq $known.Thumbprint })) {
        $certsToCheck += [PSCustomObject]@{
            CN          = $known.CN
            Thumbprint  = $known.Thumbprint
            Type        = $known.Type
            Store       = $known.Store
            Location    = $known.Location
            DownloadUrl = $known.DownloadUrl
            Source      = "known"
        }
    }
}

Write-Host "  Checking $($certsToCheck.Count) certificates (from chain + known list):`n"

$missingCerts = @()

foreach ($chk in $certsToCheck) {
    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store($chk.Store, $chk.Location)
    $store.Open("ReadOnly")
    $found = $store.Certificates | Where-Object { $_.Thumbprint -eq $chk.Thumbprint }
    $store.Close()

    $wrongStores = @()
    foreach ($checkStore in @("Root","CA","My","AuthRoot")) {
        if ($checkStore -eq $chk.Store) { continue }
        $s2 = New-Object System.Security.Cryptography.X509Certificates.X509Store($checkStore, $chk.Location)
        $s2.Open("ReadOnly")
        $inWrong = $s2.Certificates | Where-Object { $_.Thumbprint -eq $chk.Thumbprint }
        $s2.Close()
        if ($inWrong) { $wrongStores += "$($chk.Location)\$checkStore" }
    }

    $disStore = New-Object System.Security.Cryptography.X509Certificates.X509Store("Disallowed", $chk.Location)
    $disStore.Open("ReadOnly")
    $inDisallowed = $disStore.Certificates | Where-Object { $_.Thumbprint -eq $chk.Thumbprint }
    $disStore.Close()

    $label = if ($chk.Source -eq "chain") { "(active chain)" } else { "(known)" }

    if ($found) {
        Write-Host "  [OK]   $($chk.CN) $label" -ForegroundColor Green
        Write-Host "         Store: $($chk.Location)\$($chk.Store) (correct)"
        Write-Host "         Type : $($chk.Type)"
        if ($wrongStores.Count -gt 0) {
            Write-Host "         [WARN] Also found in: $($wrongStores -join ', ')" -ForegroundColor Yellow
        }
        if ($inDisallowed) {
            Write-Host "         [WARN] Certificate is in the DISALLOWED store!" -ForegroundColor Red
        }
    } else {
        $autoNote = ""
        if ($chainBuilt -and $chk.Source -eq "chain") {
            $autoNote = " (was auto-downloaded via AIA during chain build)"
        }
        Write-Host "  [MISS] $($chk.CN) $label$autoNote" -ForegroundColor $(if ($chk.Source -eq "chain") { "Yellow" } else { "Red" })
        Write-Host "         Expected store: $($chk.Location)\$($chk.Store)"
        Write-Host "         Type          : $($chk.Type)"
        Write-Host "         Download      : $($chk.DownloadUrl)" -ForegroundColor Yellow
        if ($wrongStores.Count -gt 0) {
            Write-Host "         [WARN] Found in WRONG store: $($wrongStores -join ', ')" -ForegroundColor Yellow
        }
        if ($inDisallowed) {
            Write-Host "         [WARN] Certificate is in the DISALLOWED store!" -ForegroundColor Red
        }
        $missingCerts += $chk
    }
}

# Note about auto-download if chain passed but certs missing
if ($chainBuilt -and $missingCerts.Count -gt 0) {
    $autoDownloaded = $missingCerts | Where-Object { $_.Source -eq "chain" }
    if ($autoDownloaded.Count -gt 0) {
        Write-Host "`n  [NOTE] Chain validation PASSED but $($autoDownloaded.Count) cert(s) are not permanently" -ForegroundColor Yellow
        Write-Host "         installed. They were auto-downloaded via AIA at runtime." -ForegroundColor Yellow
        Write-Host "         Use AutoFix for approved certificates; verify fingerprints before any manual import." -ForegroundColor Yellow
    }
}

# ---- Phase 5: Connectivity Check --------------------------------------------
Write-Host "`n[Phase 5] AIA / CRL / OCSP Endpoint Connectivity" -ForegroundColor Cyan
Write-Host "-------------------------------------------------" -ForegroundColor Cyan

$tcpTargets = [ordered]@{
    "AIA (certificate download)" = @(
        "cacerts.digicert.com",
        "cacerts.digicert.cn",
        "cacerts.geotrust.com",
        "caissuers.microsoft.com",
        "www.microsoft.com"
    )
    "CRL (revocation lists)" = @(
        "crl3.digicert.com",
        "crl4.digicert.com",
        "crl.digicert.cn",
        "www.microsoft.com"
    )
    "OCSP (online validation)" = @(
        "ocsp.digicert.com",
        "ocsp.digicert.cn",
        "oneocsp.microsoft.com"
    )
}

$unreachableCount = 0
foreach ($category in $tcpTargets.Keys) {
    Write-Host "`n  $category" -ForegroundColor Magenta
    foreach ($targetHost in $tcpTargets[$category]) {
        try {
            $result = Test-NetConnection -ComputerName $targetHost -Port 80 -WarningAction SilentlyContinue
            if ($result.TcpTestSucceeded) {
                Write-Host "    [+] $targetHost" -ForegroundColor Green
            } else {
                $unreachableCount++
                Write-Host "    [-] $targetHost - BLOCKED" -ForegroundColor Red
            }
        } catch {
            $unreachableCount++
            Write-Host "    [!] $targetHost - ERROR: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }
}

# ---- Phase 6: Clock Skew Detection ------------------------------------------
Write-Host "`n[Phase 6] System Clock Validation" -ForegroundColor Cyan
Write-Host "---------------------------------" -ForegroundColor Cyan
$clockSkewDetected = $false
try {
    $w32tmOutput = w32tm /stripchart /computer:time.windows.com /dataonly /samples:1 2>&1
    $offsetLine = $w32tmOutput | Where-Object { $_ -match '[+-]\d+\.\d+s' } | Select-Object -Last 1
    if ($offsetLine -match '([+-]?\d+\.\d+)s') {
        $offsetSeconds = [math]::Abs([double]$Matches[1])
        if ($offsetSeconds -gt 300) {
            Write-Host "  [FAIL] Clock offset: $([math]::Round($offsetSeconds))s from time.windows.com" -ForegroundColor Red
            Write-Host "         Certs may appear expired or not-yet-valid due to clock skew." -ForegroundColor Yellow
            Write-Host "         Fix: w32tm /resync /force" -ForegroundColor Yellow
            $clockSkewDetected = $true
        } elseif ($offsetSeconds -gt 60) {
            Write-Host "  [WARN] Clock offset: $([math]::Round($offsetSeconds))s from time.windows.com" -ForegroundColor Yellow
        } else {
            Write-Host "  [PASS] Clock offset: $([math]::Round($offsetSeconds))s (within tolerance)" -ForegroundColor Green
        }
    } else {
        Write-Host "  [WARN] Could not parse w32tm output" -ForegroundColor Yellow
    }
} catch {
    Write-Host "  [WARN] Clock check failed: $($_.Exception.Message)" -ForegroundColor Yellow
}

# ---- Phase 7: Certificate Expiry Check --------------------------------------
Write-Host "`n[Phase 7] Certificate Expiry Check" -ForegroundColor Cyan
Write-Host "----------------------------------" -ForegroundColor Cyan
$expiringCerts = @()
$expiredCerts = @()
$now = [DateTime]::UtcNow
$warningDays = 60

foreach ($chk in $certsToCheck) {
    $store = New-Object System.Security.Cryptography.X509Certificates.X509Store($chk.Store, $chk.Location)
    $store.Open("ReadOnly")
    $found = $store.Certificates | Where-Object { $_.Thumbprint -eq $chk.Thumbprint }
    $store.Close()

    if ($found) {
        $daysLeft = ($found.NotAfter - $now).Days
        if ($daysLeft -lt 0) {
            Write-Host "  [FAIL] $($chk.CN) - EXPIRED ($($found.NotAfter.ToString('yyyy-MM-dd')))" -ForegroundColor Red
            Write-Host "         Download fresh: $($chk.DownloadUrl)" -ForegroundColor Yellow
            $expiredCerts += $chk
        } elseif ($daysLeft -lt $warningDays) {
            Write-Host "  [WARN] $($chk.CN) - expires in $daysLeft days - $($found.NotAfter.ToString('yyyy-MM-dd'))" -ForegroundColor Yellow
            Write-Host "         Download fresh: $($chk.DownloadUrl)" -ForegroundColor Yellow
            $expiringCerts += $chk
        } else {
            Write-Host "  [OK]   $($chk.CN) - valid until $($found.NotAfter.ToString('yyyy-MM-dd')) - $daysLeft days remaining" -ForegroundColor Green
        }
    }
}

if ($unreachableCount -gt 0 -and ($expiringCerts.Count -gt 0 -or $expiredCerts.Count -gt 0)) {
    Write-Host "`n  [ALERT] AIA is blocked AND certificates are expiring/expired." -ForegroundColor Red
    Write-Host "          This VM cannot auto-download replacements." -ForegroundColor Red
    Write-Host "          For manual repair, verify fingerprints against an approved source before importing." -ForegroundColor Yellow
}

# ---- Phase 8: TLS 1.2 Check (Windows-specific) ------------------------------
Write-Host "`n[Phase 8] TLS 1.2 Configuration" -ForegroundColor Cyan
Write-Host "-------------------------------" -ForegroundColor Cyan
$tls12Issue = $false

$currentProtocol = [Net.ServicePointManager]::SecurityProtocol
Write-Host "  Current SecurityProtocol: $currentProtocol"

if ($currentProtocol -notmatch 'Tls12') {
    Write-Host "  [WARN] TLS 1.2 not in SecurityProtocol - HTTPS cert downloads may fail" -ForegroundColor Yellow
    $tls12Issue = $true
}

$regPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\SecurityProviders\SCHANNEL\Protocols\TLS 1.2\Client'
if (Test-Path $regPath) {
    $enabled = (Get-ItemProperty -Path $regPath -Name 'Enabled' -ErrorAction SilentlyContinue).Enabled
    $disabled = (Get-ItemProperty -Path $regPath -Name 'DisabledByDefault' -ErrorAction SilentlyContinue).DisabledByDefault
    if ($enabled -eq 0 -or $disabled -eq 1) {
        Write-Host "  [FAIL] TLS 1.2 is disabled in SCHANNEL registry" -ForegroundColor Red
        Write-Host "         HTTPS cert downloads (OCSP intermediates) will fail." -ForegroundColor Yellow
        Write-Host "         Fix: Enable TLS 1.2 in registry and restart." -ForegroundColor Yellow
        $tls12Issue = $true
    } else {
        Write-Host "  [PASS] TLS 1.2 enabled in SCHANNEL registry" -ForegroundColor Green
    }
} else {
    # No explicit registry setting = OS default (usually enabled on 2016+)
    $osVersion = [System.Environment]::OSVersion.Version
    if ($osVersion.Major -eq 6 -and $osVersion.Minor -le 3) {
        # Windows Server 2012 R2 or older - TLS 1.2 may not be default
        Write-Host "  [WARN] No explicit TLS 1.2 registry setting on $([System.Environment]::OSVersion.VersionString)" -ForegroundColor Yellow
        Write-Host "         Older OS versions may not have TLS 1.2 enabled by default." -ForegroundColor Yellow
        $tls12Issue = $true
    } else {
        Write-Host "  [PASS] TLS 1.2 (OS default - no explicit override)" -ForegroundColor Green
    }
}

# ---- Phase 9: Proxy & CryptoAPI Cache Check ----------------------------------
Write-Host "`n[Phase 9] Proxy & Cache Check" -ForegroundColor Cyan
Write-Host "-----------------------------" -ForegroundColor Cyan

# Proxy detection
$proxyDetected = $false
try {
    $proxyOutput = netsh winhttp show proxy 2>&1
    if ($proxyOutput -match 'Proxy Server') {
        $proxyLine = ($proxyOutput | Where-Object { $_ -match 'Proxy Server' }) -join ''
        Write-Host "  [INFO] WinHTTP proxy configured: $($proxyLine.Trim())" -ForegroundColor Yellow
        Write-Host "         If AIA endpoints are blocked, add them to bypass list." -ForegroundColor Yellow
        $proxyDetected = $true
    } else {
        Write-Host "  [OK]   No WinHTTP proxy configured" -ForegroundColor Green
    }
} catch {
    Write-Host "  [WARN] Could not check proxy: $($_.Exception.Message)" -ForegroundColor Yellow
}

# CryptoAPI cache check - look for OCSP certs in CurrentUser\CA that differ from chain
if ($chain.ChainElements.Count -gt 1) {
    $cuStore = New-Object System.Security.Cryptography.X509Certificates.X509Store("CA", "CurrentUser")
    $cuStore.Open("ReadOnly")
    $staleCerts = @()
    foreach ($el in $chain.ChainElements) {
        $chainCert = $el.Certificate
        if ($chainCert.Subject -match "OCSP") {
            $cachedOCSP = $cuStore.Certificates | Where-Object {
                $_.Subject -match "OCSP" -and $_.Thumbprint -ne $chainCert.Thumbprint
            }
            foreach ($stale in $cachedOCSP) {
                $staleCerts += $stale
                Write-Host "  [WARN] Stale OCSP in CurrentUser\CA: $($stale.Subject)" -ForegroundColor Yellow
                Write-Host "         Thumbprint: $($stale.Thumbprint) (chain uses $($chainCert.Thumbprint))" -ForegroundColor Yellow
            }
        }
    }
    $cuStore.Close()
    if ($staleCerts.Count -eq 0) {
        Write-Host "  [OK]   No stale OCSP certs in CryptoAPI cache" -ForegroundColor Green
    }
}

# ---- Phase 10: Summary & Recommendations ------------------------------------
Write-Host "`n=====================================================" -ForegroundColor Cyan
Write-Host "[Summary]" -ForegroundColor Cyan
Write-Host "=====================================================" -ForegroundColor Cyan

if ($chainBuilt -and $chainErrors.Count -eq 0 -and $missingCerts.Count -eq 0 -and $unreachableCount -eq 0 -and -not $clockSkewDetected -and $expiredCerts.Count -eq 0 -and -not $tls12Issue) {
    Write-Host "  ALL CHECKS PASSED" -ForegroundColor Green
    Write-Host "  IMDS attestation certificate chain is healthy." -ForegroundColor Green
} else {
    if ($missingCerts.Count -gt 0) {
        Write-Host "`n  MISSING CERTIFICATES ($($missingCerts.Count)):" -ForegroundColor Red
        foreach ($mc in $missingCerts) {
            Write-Host "    - $($mc.CN) ($($mc.Type))" -ForegroundColor Yellow
            Write-Host "      Download : $($mc.DownloadUrl)"
            Write-Host "      Install  : $($mc.Location)\$($mc.Store)"
        }
        Write-Host "`n  Verify fingerprints against an approved source before manually installing certificates." -ForegroundColor Yellow
        Write-Host "`n  After installing certificates:" -ForegroundColor Yellow
        Write-Host "    1. Run: fclip.exe  (from C:\Windows\System32)" -ForegroundColor Yellow
        Write-Host "    2. Restart the VM or sign out and sign back in" -ForegroundColor Yellow
        Write-Host "    Reference: https://learn.microsoft.com/azure/security/fundamentals/azure-ca-details?tabs=certificate-authority-chains" -ForegroundColor Yellow
    }

    if (-not $chainBuilt -and $missingCerts.Count -eq 0) {
        Write-Host "`n  CHAIN VALIDATION FAILED (all known certs present):" -ForegroundColor Red
        Write-Host "    Possible causes:" -ForegroundColor Yellow
        Write-Host "      - Certificate in the wrong store (check Phase 4 warnings)" -ForegroundColor Yellow
        Write-Host "      - Certificate is expired" -ForegroundColor Yellow
        Write-Host "      - Certificate is in the Disallowed store" -ForegroundColor Yellow
        Write-Host "      - A newer OCSP intermediate is in use (cert rotation)" -ForegroundColor Yellow
        Write-Host "    Reference: https://aka.ms/AzVmIMDSValidation" -ForegroundColor Yellow
    }

    if ($unreachableCount -gt 0) {
        Write-Host "`n  CONNECTIVITY ISSUES ($unreachableCount endpoint(s) blocked):" -ForegroundColor Red
        Write-Host "    Configure firewall/proxy to allow port 80 outbound to" -ForegroundColor Yellow
        Write-Host "    AIA, CRL, and OCSP endpoints listed above." -ForegroundColor Yellow
        Write-Host "    Reference: https://learn.microsoft.com/azure/security/fundamentals/azure-ca-details#certificate-downloads-and-revocation-lists" -ForegroundColor Yellow
    }
}

if ($KnownCerts.Count -eq 3) {
    Write-Host "`nExpected chain: $($KnownCerts[2].CN) > $($KnownCerts[1].CN) (cross-sign) > $($KnownCerts[0].CN) > Leaf" -ForegroundColor Cyan
}
Write-Host "Additional Information: https://aka.ms/AzVmIMDSValidation" -ForegroundColor Cyan
# ---- AutoFix Phase: Download, Verify, Install, Re-validate ------------------
function Get-ImdsCertificateSha256 {
    param([System.Security.Cryptography.X509Certificates.X509Certificate2]$Certificate)
    $sha256 = [System.Security.Cryptography.SHA256]::Create()
    try {
        [BitConverter]::ToString($sha256.ComputeHash($Certificate.RawData)).Replace('-', '')
    } finally {
        $sha256.Dispose()
    }
}

function Get-VerifiedImdsIntermediate {
    param($Approved)

    if ($Approved.Store -ne 'CA' -or ([uri]$Approved.DownloadUrl).Scheme -ne 'https') {
        throw "No approved HTTPS download or fingerprint; use the documented manual remediation path."
    }
    $reply = Invoke-WebRequest -Uri $approved.DownloadUrl -UseBasicParsing -TimeoutSec 15 `
        -MaximumRedirection 0 -ErrorAction Stop
    if ([int]$reply.StatusCode -ne 200) {
        throw "Expected HTTP 200 from the approved HTTPS endpoint."
    }
    $bytes = [IO.MemoryStream]::new()
    try {
        $reply.RawContentStream.CopyTo($bytes)
        $newCert = [System.Security.Cryptography.X509Certificates.X509Certificate2]::new($bytes.ToArray())
    } finally {
        $bytes.Dispose()
    }

    if ((Get-ImdsCertificateSha256 $newCert) -ne $Approved.Sha256) {
        $newCert.Dispose()
        throw "Downloaded certificate fingerprint did not match the approved SHA-256 fingerprint."
    }
    $newCert
}

function Repair-ImdsIntermediates {
    param($Leaf, $ExpectedChain)

    if ($ExpectedChain.Count -ne 3) {
        throw "No approved chain for the detected issuer; certificate stores unchanged."
    }
    $rootStore = [System.Security.Cryptography.X509Certificates.X509Store]::new('Root', 'LocalMachine')
    $disallowed = [System.Security.Cryptography.X509Certificates.X509Store]::new('Disallowed', 'LocalMachine')
    $targetStore = [System.Security.Cryptography.X509Certificates.X509Store]::new('CA', 'LocalMachine')
    $preflight = [System.Security.Cryptography.X509Certificates.X509Chain]::new($true)
    $staged = @()
    try {
        $rootStore.Open('ReadOnly')
        $disallowed.Open('ReadOnly')
        $targetStore.Open('ReadOnly')
        $rootPresent = $rootStore.Certificates | Where-Object {
            $_.Thumbprint -eq $ExpectedChain[2].Thumbprint -and
                (Get-ImdsCertificateSha256 $_) -eq $ExpectedChain[2].Sha256
        }
        if (-not $rootPresent) {
            throw "Expected root is not in the local machine trust store; certificate stores unchanged."
        }
        $blocked = $disallowed.Certificates | Where-Object { $_.Thumbprint -in $ExpectedChain.Thumbprint }
        if ($blocked) {
            throw "An expected certificate is in the Disallowed store; certificate stores unchanged."
        }

        foreach ($entry in $ExpectedChain[0..1]) {
            $installed = $targetStore.Certificates | Where-Object {
                $_.Thumbprint -eq $entry.Thumbprint -and (Get-ImdsCertificateSha256 $_) -eq $entry.Sha256
            } | Select-Object -First 1
            if ($installed) {
                [void]$preflight.ChainPolicy.ExtraStore.Add($installed)
            } else {
                $candidate = Get-VerifiedImdsIntermediate $entry
                $staged += $candidate
                [void]$preflight.ChainPolicy.ExtraStore.Add($candidate)
            }
        }
        $preflight.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::Online
        if (-not $preflight.Build($Leaf) -or $preflight.ChainElements.Count -ne 4) {
            throw "The selected IMDS chain did not validate; certificate stores unchanged."
        }
        for ($i = 0; $i -lt $ExpectedChain.Count; $i++) {
            if ((Get-ImdsCertificateSha256 $preflight.ChainElements[$i + 1].Certificate) -ne $ExpectedChain[$i].Sha256) {
                throw "The validated chain did not match the approved chain; certificate stores unchanged."
            }
        }
        if ($staged.Count -eq 0) { return 0 }

        $targetStore.Close()
        $targetStore.Open('ReadWrite')
        $added = @()
        try {
            foreach ($candidate in $staged) {
                $targetStore.Add($candidate)
                $added += $candidate
            }
        } catch {
            foreach ($candidate in $added) { $targetStore.Remove($candidate) }
            throw
        }
        $added.Count
    } finally {
        $preflight.Dispose()
        $targetStore.Dispose()
        $disallowed.Dispose()
        $rootStore.Dispose()
        foreach ($candidate in $staged) { $candidate.Dispose() }
    }
}

if ($AutoFix) {
    Write-Host "`n=============================================" -ForegroundColor Magenta
    Write-Host " AutoFix: Attempting remediation" -ForegroundColor Magenta
    Write-Host "=============================================" -ForegroundColor Magenta

    $fixedCount = 0
    $failedCount = 0

    # Fix clock skew first (affects all cert validation)
    if ($clockSkewDetected) {
        Write-Host "`n  Fixing clock skew..." -ForegroundColor Cyan
        try {
            $resyncOutput = w32tm /resync /force 2>&1
            Write-Host "  [OK] Clock resynced" -ForegroundColor Green
            $fixedCount++
        } catch {
            Write-Host "  [FAIL] Clock resync failed: $($_.Exception.Message)" -ForegroundColor Red
            $failedCount++
        }
    }

    # An expired certificate's fingerprint cannot identify its replacement.
    if ($expiredCerts.Count -gt 0) {
        Write-Host "  [INFO] Review expired certificates after clock resync. Replacements require separately approved fingerprints." -ForegroundColor Yellow
    }
    try {
        $installedCount = Repair-ImdsIntermediates -Leaf $cert -ExpectedChain $KnownCerts
        Write-Host "  [OK] Installed $installedCount verified intermediate(s)." -ForegroundColor Green
        $fixedCount += $installedCount
    } catch {
        Write-Host "  [FAIL] $($_.Exception.Message)" -ForegroundColor Red
        $failedCount++
    }

    # Re-validate the chain
    Write-Host "`n  Re-validating certificate chain..." -ForegroundColor Cyan
    $chain2 = New-Object System.Security.Cryptography.X509Certificates.X509Chain
    $chain2.ChainPolicy.RevocationMode = [System.Security.Cryptography.X509Certificates.X509RevocationMode]::Online
    $chain2Built = $chain2.Build($cert)

    if ($chain2Built) {
        Write-Host "  [PASS] Certificate chain now validates successfully!" -ForegroundColor Green
    } else {
        Write-Host "  [FAIL] Certificate chain still fails after remediation." -ForegroundColor Red
        Write-Host "         Review Phase 3 output above for remaining issues." -ForegroundColor Yellow
    }

    # Run fclip.exe if chain now passes
    if ($chain2Built -and (Test-Path "$env:SystemRoot\System32\fclip.exe")) {
        Write-Host "`n  Running fclip.exe to clear activation watermark..." -ForegroundColor Cyan
        try {
            & "$env:SystemRoot\System32\fclip.exe" 2>$null
            Write-Host "  [OK] fclip.exe completed. Sign out and sign back in to clear the watermark." -ForegroundColor Green
        } catch {
            Write-Host "  [WARN] fclip.exe failed: $($_.Exception.Message)" -ForegroundColor Yellow
        }
    }

    Write-Host "`n  AutoFix Summary: $fixedCount fixed, $failedCount failed/skipped" -ForegroundColor Cyan
} elseif ($AutoFix) {
    Write-Host "`n  [INFO] AutoFix: No issues to fix." -ForegroundColor Green
}
Write-Host "Script completed.`n" -ForegroundColor Cyan
