# WAF Deployment: Container App Network Topology

This document explains the network architecture for Container App-based accelerators when deployed with the WAF (Web Application Firewall) deployment option (`networkIsolation = true`), and describes the implementation added to enforce backend Container App security.

## Overview

When the WAF deployment option is selected (`networkIsolation = true`), all backend Container App API endpoints are secured with internal-only access. External users cannot directly call backend Container App APIs from outside the network boundary.

### Architecture Diagram

```
Internet
    │
    ▼
┌─────────────────────┐
│  Application Gateway │  (AppGateway Subnet)
│  / WAF               │
└─────────┬───────────┘
          │
          ▼
┌─────────────────────┐
│  Frontend            │  App Service (Foundry) or
│  (Public via WAF)    │  Container App (external: true in CAE)
└─────────┬───────────┘
          │  (VNet-internal traffic)
          ▼
┌──────────────────────────────────────────┐
│  Container Apps Environment (Internal)    │
│  ┌────────────────────────────────────┐  │
│  │  Backend Container Apps             │  │
│  │  (internal-only ingress)            │  │
│  │  - Orchestrator                     │  │
│  │  - Other backend services           │  │
│  └────────────────────────────────────┘  │
│  ACA Environment Subnet                  │
│  (NSG: Deny Internet Inbound)            │
└──────────────────────────────────────────┘
```

## Security Layers

The WAF deployment implements defense-in-depth with multiple security layers:

### 1. Container Apps Environment (Internal Mode)

When `networkIsolation = true`, the AI Landing Zone submodule should create the Container Apps Environment with:
- `internal: true` — uses an internal load balancer with no public IP
- VNet integration via the ACA environment subnet (`aca-environment-subnet`)

> **Important:** The CAE `internal` property is **immutable after creation**. It must be set correctly at provisioning time by the AI Landing Zone. If an existing CAE was deployed with `internal: false`, it must be recreated to change this setting. The `enforce_waf_container_security.ps1` postprovision hook will warn if the CAE is not in internal mode.

### 2. Container App Ingress (Internal-Only) — Enforced at Two Levels

When `networkIsolation = true`, backend Container Apps are locked to internal-only ingress:

**Level A — Parameter declaration (`infra/main.bicepparam`):**  
Each backend Container App in `containerAppsList` has `external: false`, instructing the AI Landing Zone to create the app with internal-only ingress. The `containerAppRole: 'backend'` field tags the resource for enforcement script identification.

**Level B — Post-provision enforcement (`scripts/automationScripts/enforce_waf_container_security.ps1`):**  
A postprovision hook (added to `azure.yaml`) scans all Container Apps in the resource group and:
- Leaves apps tagged `containerAppRole: frontend` unchanged (these are WAF targets)
- Enforces `az containerapp ingress update --type internal` on all backend apps
- Verifies the CAE internal mode and warns if it is not correctly configured

This dual-layer approach ensures that even if the AI Landing Zone default changes, backend endpoints remain protected.

### 3. Network Security Groups (NSGs) — Bicep-Enforced

The `infra/modules/acaSubnetNsg.bicep` module is called from `infra/main.bicep` when `networkIsolation = true && deployNsgs = true`. It adds the following rules to the pre-existing ACA environment subnet NSG:

| Priority | Name | Direction | Access | Source | Destination | Purpose |
|----------|------|-----------|--------|--------|-------------|---------|
| 3800 | AllowAzureLoadBalancerInbound | Inbound | Allow | AzureLoadBalancer | * | Azure infrastructure health probes |
| 3900 | AllowVNetInbound | Inbound | Allow | VirtualNetwork | VirtualNetwork | Internal VNet communication |
| 4000 | DenyInternetInbound | Inbound | Deny | Internet | * | Block all direct internet access |

> **Note:** Rules 3800 and 3900 are required for Azure Container Apps to function correctly. Without them, the Azure-managed infrastructure traffic and health probes would be blocked, breaking the environment.

## Accelerator-Specific Details

### Deploy Your AI Application

| Component | Type | Ingress | Access |
|-----------|------|---------|--------|
| Frontend | App Service (published from Foundry) | N/A | Public via WAF / Application Gateway |
| Orchestrator | Container App (`containerAppRole: backend`) | `external: false` | Internal-only (within CAE / VNet) |

### Container Migration / Content Processing / Code Modernization

| Component | Type | Ingress | Access |
|-----------|------|---------|--------|
| Frontend | Container App (`containerAppRole: frontend`) | `external: true` | Public via WAF / Application Gateway |
| Backend | Container App (`containerAppRole: backend`) | `external: false` | Internal-only (within CAE / VNet) |

## Configuration Parameters

| Parameter | Value (WAF) | Value (Non-WAF) | Description |
|-----------|------------|-----------------|-------------|
| `networkIsolation` | `true` | `false` | Master toggle for WAF deployment |
| `acaEnvironmentNsgName` | `nsg-aca-environment-subnet` | (unused) | NSG name for ACA subnet; override if AI LZ uses a different naming scheme |
| CAE `internal` | `true` (set by AI LZ) | `false` | Container Apps Environment internal load balancer mode |
| Container App `external` | `false` (forced by param + hook) | Per-app config | Individual app ingress visibility |
| `containerAppRole` tag | `backend` / `frontend` | (unused) | Identifies backend vs frontend Container Apps for the enforcement script |

## Implementation Files

| File | Purpose |
|------|---------|
| `infra/modules/acaSubnetNsg.bicep` | Adds WAF NSG rules (3800/3900/4000) to the ACA subnet NSG |
| `infra/main.bicep` | Calls `acaSubnetNsg` module when `networkIsolation && deployNsgs` |
| `infra/main.bicepparam` | Sets `networkIsolation = true`, `external: false`, `containerAppRole: backend` on orchestrator |
| `scripts/automationScripts/enforce_waf_container_security.ps1` | Post-provision enforcement: sets internal ingress on backend Container Apps, verifies CAE mode |
| `azure.yaml` | Runs enforcement script as the first postprovision hook |

## Verification

After deployment, verify the security posture:

1. **Container Apps Environment**: Confirm `internal` is `true` and public network access is disabled in the Azure Portal under the CAE resource > Networking.

2. **Container App Ingress**: Confirm each backend Container App has `Ingress` > `Accepting traffic from` set to **Traffic from within the Container Apps Environment only**.

3. **NSG Rules**: Confirm the ACA environment subnet NSG (`nsg-aca-environment-subnet`) has the `DenyInternetInbound` rule at priority 4000.

4. **External Access Test**: Attempt to reach a backend Container App FQDN from outside the VNet — the connection should fail (connection timeout or TCP reset).

5. **Enforcement Script Log**: Review the `enforce_waf_container_security.ps1` output in the `azd up` logs. All backend apps should show `✓ ingress is already internal-only`.

## Troubleshooting

### Container App not reachable from the App Service frontend

With `external: false`, the Container App is reachable from:
- Other Container Apps in the same CAE (via internal FQDN or Dapr)
- Resources in the same VNet when the CAE uses `internal: true` (VNet-integrated load balancer)

If the App Service frontend cannot reach the backend Container App, verify:
1. The App Service has VNet integration enabled pointing to the same VNet
2. The CAE was deployed with `internal: true`
3. DNS resolution for the Container App internal FQDN works from within the VNet

### Enforcement script reports `internal VNet mode is DISABLED`

The CAE `internal` property cannot be changed after creation. To fix:
1. Delete and recreate the Container Apps Environment with `internal: true`
2. Or redeploy the full AI Landing Zone with the corrected `networkIsolation = true` parameter

The NSG `DenyInternetInbound` rule still blocks direct internet traffic even when the CAE is not in internal mode, providing a secondary layer of defence.

### Dapr communication between Container Apps

Dapr service-to-service invocation works regardless of the `external` setting because Dapr uses the internal sidecar network within the CAE.

## References

- [Azure Container Apps networking overview](https://learn.microsoft.com/azure/container-apps/networking)
- [Container Apps Environment internal mode](https://learn.microsoft.com/azure/container-apps/vnet-custom-internal)
- [Azure Well-Architected Framework - Security](https://learn.microsoft.com/azure/well-architected/security/)
