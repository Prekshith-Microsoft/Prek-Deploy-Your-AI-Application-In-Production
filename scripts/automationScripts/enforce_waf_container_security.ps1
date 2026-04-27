# enforce_waf_container_security.ps1
# ================================================
# WAF Container Apps Security Enforcement
# ================================================
# Enforces internal-only ingress on backend Container Apps
# when network isolation (WAF mode) is enabled.
#
# This script is a post-provision safety net that ensures
# backend Container Apps cannot be reached directly from the
# public internet, regardless of the AI Landing Zone defaults.
#
# Runs as a postprovision hook (see azure.yaml).
# Skipped automatically when NETWORK_ISOLATION != 'true'.
# ================================================

param(
    [string]$ResourceGroup = $env:AZURE_RESOURCE_GROUP,
    [string]$SubscriptionId = $env:AZURE_SUBSCRIPTION_ID,
    [string]$NetworkIsolation = $env:NETWORK_ISOLATION
)

$ErrorActionPreference = 'Stop'

# ── Helper: resolve azd env values if env vars are absent ─────────────────────
function Get-AzdEnvValue {
    param([string]$Key, [string]$Fallback = '')
    try {
        $val = (& azd env get-value $Key 2>$null).ToString().Trim()
        return [string]::IsNullOrWhiteSpace($val) ? $Fallback : $val
    } catch {
        return $Fallback
    }
}

if ([string]::IsNullOrWhiteSpace($ResourceGroup)) {
    $ResourceGroup = Get-AzdEnvValue 'AZURE_RESOURCE_GROUP'
}
if ([string]::IsNullOrWhiteSpace($SubscriptionId)) {
    $SubscriptionId = Get-AzdEnvValue 'AZURE_SUBSCRIPTION_ID'
}
if ([string]::IsNullOrWhiteSpace($NetworkIsolation)) {
    $NetworkIsolation = Get-AzdEnvValue 'NETWORK_ISOLATION' 'false'
}

Write-Host ""
Write-Host "================================================" -ForegroundColor Cyan
Write-Host " WAF Container Apps Security Enforcement" -ForegroundColor Cyan
Write-Host "================================================" -ForegroundColor Cyan
Write-Host ""

# ── Skip when WAF mode is not enabled ─────────────────────────────────────────
if ($NetworkIsolation -ne 'true') {
    Write-Host "[i] NETWORK_ISOLATION is not 'true' — skipping WAF Container App security enforcement." -ForegroundColor Yellow
    Write-Host "    To enable WAF mode, set 'param networkIsolation = true' in infra/main.bicepparam" -ForegroundColor Yellow
    Write-Host ""
    exit 0
}

if ([string]::IsNullOrWhiteSpace($ResourceGroup)) {
    Write-Host "[X] AZURE_RESOURCE_GROUP is not set. Cannot enforce Container App security." -ForegroundColor Red
    exit 1
}

Write-Host "[i] WAF mode active. Enforcing internal-only ingress on backend Container Apps." -ForegroundColor Cyan
Write-Host "    Resource Group: $ResourceGroup" -ForegroundColor Cyan
Write-Host ""

# ── Set subscription context ───────────────────────────────────────────────────
if (-not [string]::IsNullOrWhiteSpace($SubscriptionId)) {
    & az account set --subscription $SubscriptionId | Out-Null
}

# ── Discover Container Apps in the resource group ─────────────────────────────
Write-Host "[1] Discovering Container Apps in resource group '$ResourceGroup'..." -ForegroundColor Cyan

$appsJson = & az containerapp list --resource-group $ResourceGroup --output json 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "[!] Could not list Container Apps (az containerapp list failed)." -ForegroundColor Yellow
    Write-Host "    Error: $appsJson" -ForegroundColor Yellow
    Write-Host "    Skipping Container App ingress enforcement." -ForegroundColor Yellow
    exit 0
}

$apps = $appsJson | ConvertFrom-Json
if ($null -eq $apps -or $apps.Count -eq 0) {
    Write-Host "    [i] No Container Apps found in resource group. Nothing to enforce." -ForegroundColor Yellow
    exit 0
}

Write-Host "    Found $($apps.Count) Container App(s)." -ForegroundColor Green

# ── Determine which apps should have internal-only ingress ────────────────────
# Backend Container Apps are identified by the 'role' tag (set at creation by
# the AI Landing Zone) or by the absence of an 'external: true' ingress
# designation from the containerAppsList parameter.
#
# Tag convention expected from AI Landing Zone:
#   tags.containerAppRole = 'backend'   → enforce internal ingress
#   tags.containerAppRole = 'frontend'  → leave ingress unchanged (WAF target)
#
# Fallback: if the tag is absent, treat all Container Apps as backend services
# (safest default for the "Deploy Your AI Application" accelerator where the
# frontend is an App Service, not a Container App).

$enforced = 0
$skipped = 0
$failed = 0

foreach ($app in $apps) {
    $appName = $app.name
    $currentExternal = $app.properties.configuration.ingress.external

    # Determine the role of this Container App
    $role = $null
    if ($app.tags -and $app.tags.PSObject.Properties.Name -contains 'containerAppRole') {
        $role = [string]$app.tags.containerAppRole
    }

    # Skip frontend Container Apps that are intentionally external
    if ($role -eq 'frontend') {
        Write-Host "    [→] $appName — tagged as 'frontend', skipping (WAF target)." -ForegroundColor DarkGray
        $skipped++
        continue
    }

    # Skip apps where ingress is disabled entirely (no ingress block means no HTTP traffic)
    if ($null -eq $app.properties.configuration.ingress) {
        Write-Host "    [→] $appName — ingress not configured (likely a background worker), skipping." -ForegroundColor DarkGray
        $skipped++
        continue
    }

    # Already internal — nothing to do
    if ($currentExternal -eq $false) {
        Write-Host "    [✓] $appName — ingress is already internal-only. No change needed." -ForegroundColor Green
        $enforced++
        continue
    }

    # Backend app currently exposed externally — enforce internal ingress
    Write-Host "    [!] $appName — ingress is external. Enforcing internal-only..." -ForegroundColor Yellow

    $updateOutput = & az containerapp ingress update `
        --name $appName `
        --resource-group $ResourceGroup `
        --type internal `
        --output none 2>&1

    if ($LASTEXITCODE -eq 0) {
        Write-Host "    [✓] $appName — ingress updated to internal-only." -ForegroundColor Green
        $enforced++
    } else {
        Write-Host "    [X] $appName — failed to update ingress: $updateOutput" -ForegroundColor Red
        $failed++
    }
}

Write-Host ""
Write-Host "[2] Verifying Container Apps Environment internal mode..." -ForegroundColor Cyan

# ── Verify Container Apps Environment is configured for internal access ────────
$caeJson = & az containerapp env list --resource-group $ResourceGroup --output json 2>&1
if ($LASTEXITCODE -eq 0 -and -not [string]::IsNullOrWhiteSpace($caeJson)) {
    $caes = $caeJson | ConvertFrom-Json
    foreach ($cae in $caes) {
        $caeName = $cae.name
        $isInternal = $cae.properties.vnetConfiguration.internal

        if ($isInternal -eq $true) {
            Write-Host "    [✓] CAE '$caeName' — internal VNet mode is ENABLED." -ForegroundColor Green
        } else {
            Write-Host "    [!] CAE '$caeName' — internal VNet mode is DISABLED." -ForegroundColor Yellow
            Write-Host "        NOTE: The Container Apps Environment 'internal' property is immutable" -ForegroundColor Yellow
            Write-Host "        after creation. To use an internal load balancer, redeploy with" -ForegroundColor Yellow
            Write-Host "        the AI Landing Zone configured to pass 'internal: true' to the CAE." -ForegroundColor Yellow
            Write-Host "        Individual Container Apps with 'external: false' are still protected" -ForegroundColor Yellow
            Write-Host "        from direct internet access by the NSG DenyInternetInbound rule." -ForegroundColor Yellow
        }
    }
} else {
    Write-Host "    [i] Could not list Container Apps Environments. Skipping CAE verification." -ForegroundColor DarkGray
}

# ── Summary ───────────────────────────────────────────────────────────────────
Write-Host ""
Write-Host "================================================" -ForegroundColor Cyan
Write-Host " Enforcement Summary" -ForegroundColor Cyan
Write-Host "================================================" -ForegroundColor Cyan
Write-Host "  Internal / already-compliant : $enforced" -ForegroundColor Green
Write-Host "  Skipped (frontend / no ingress): $skipped" -ForegroundColor DarkGray
if ($failed -gt 0) {
    Write-Host "  Failed to update              : $failed" -ForegroundColor Red
    Write-Host ""
    Write-Host "[!] Some Container Apps could not be updated." -ForegroundColor Red
    Write-Host "    Review the errors above and manually set ingress to 'internal' via:" -ForegroundColor Yellow
    Write-Host "    az containerapp ingress update --name <app> -g $ResourceGroup --type internal" -ForegroundColor Yellow
    exit 1
} else {
    Write-Host ""
    Write-Host "[✓] WAF Container App security enforcement complete." -ForegroundColor Green
}
Write-Host ""
