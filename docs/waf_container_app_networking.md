# WAF Deployment: Container App Network Topology

This document explains the network architecture for Container App-based accelerators when deployed with the WAF (Web Application Firewall) deployment option (`networkIsolation = true`).

## Overview

When the WAF deployment option is selected, all backend Container App API endpoints are secured with internal-only access. External users cannot directly call backend Container App APIs from outside the network boundary.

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

When `networkIsolation = true`:
- The Container Apps Environment is deployed with `internal: true`
- `publicNetworkAccess` is set to `Disabled`
- The environment is integrated into the VNet via the ACA environment subnet
- No public IP is allocated to the environment's load balancer

### 2. Container App Ingress (Internal-Only)

When `networkIsolation = true`:
- All backend Container Apps are configured with `ingressExternal: false`
- This means they are only accessible from within the Container Apps Environment
- Intra-environment communication (via Dapr or internal FQDNs) continues to work
- No Container App endpoint is reachable from outside the CAE, even from within the VNet

### 3. Network Security Groups (NSGs)

The ACA environment subnet NSG includes the following rules when network isolation is enabled:

| Priority | Name | Direction | Access | Source | Destination | Purpose |
|----------|------|-----------|--------|--------|-------------|---------|
| 3800 | AllowAzureLoadBalancerInbound | Inbound | Allow | AzureLoadBalancer | * | Azure infrastructure health probes |
| 3900 | AllowVNetInbound | Inbound | Allow | VirtualNetwork | VirtualNetwork | Internal VNet communication |
| 4000 | DenyInternetInbound | Inbound | Deny | Internet | * | Block all direct internet access |

> **Note:** Azure Container Apps requires certain infrastructure traffic to function. The `AllowAzureLoadBalancerInbound` and `AllowVNetInbound` rules ensure Azure-managed infrastructure traffic is not disrupted.

## Accelerator-Specific Details

### Deploy Your AI Application

| Component | Type | Access |
|-----------|------|--------|
| Frontend | App Service (published from Foundry) | Public via WAF |
| Orchestrator | Container App | Internal-only (within CAE) |

### Container Migration / Content Processing / Code Modernization

| Component | Type | Access |
|-----------|------|--------|
| Frontend | Container App | VNet-accessible via internal CAE |
| Backend | Container App | Internal-only (within CAE) |

## Configuration Parameters

| Parameter | Value (WAF) | Value (Non-WAF) | Description |
|-----------|------------|-----------------|-------------|
| `networkIsolation` | `true` | `false` | Master toggle for WAF deployment |
| CAE `internal` | `true` | `false` | Container Apps Environment internal mode |
| CAE `publicNetworkAccess` | `Disabled` | `Enabled` | Public access to CAE |
| Container App `ingressExternal` | `false` (forced) | Per-app config | Individual app ingress visibility |

## Verification

After deployment, verify the security posture:

1. **Container Apps Environment**: Confirm `internal` is `true` and `publicNetworkAccess` is `Disabled` in the Azure Portal under the CAE resource > Networking.

2. **Container App Ingress**: Confirm each backend Container App has `Ingress` > `Accepting traffic from` set to **Traffic from within the Container Apps Environment only**.

3. **NSG Rules**: Confirm the ACA environment subnet NSG has the `DenyInternetInbound` rule active.

4. **External Access Test**: Attempt to reach a backend Container App FQDN from outside the VNet — the connection should fail.

## Troubleshooting

### Container App not reachable from within VNet

When `ingressExternal: false`, the Container App is only reachable from within the CAE. If you need VNet-level access (e.g., from an App Service or other VNet resource), you need a proxy Container App within the same CAE with `external: true`, or use Dapr service invocation.

### Dapr communication between Container Apps

Dapr service-to-service invocation works regardless of the `ingressExternal` setting because Dapr uses the internal sidecar network within the CAE. Backend Container Apps with `ingressExternal: false` are fully reachable via Dapr from other apps in the same environment.

## References

- [Azure Container Apps networking overview](https://learn.microsoft.com/azure/container-apps/networking)
- [Container Apps Environment internal mode](https://learn.microsoft.com/azure/container-apps/vnet-custom-internal)
- [Azure Well-Architected Framework - Security](https://learn.microsoft.com/azure/well-architected/security/)
