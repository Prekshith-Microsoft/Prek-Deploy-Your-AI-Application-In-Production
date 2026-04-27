// ================================================
// ACA Environment Subnet — WAF NSG Security Rules
// ================================================
// Adds defence-in-depth NSG rules to the Container Apps
// Environment subnet when WAF / network isolation mode is
// enabled.  Applied after the AI Landing Zone creates the NSG
// so that the rules are guaranteed to be present regardless of
// what the submodule configures.
//
// Rule set (all Inbound):
//  3800 AllowAzureLoadBalancerInbound  – required ACA infra traffic
//  3900 AllowVNetInbound               – intra-VNet / service communication
//  4000 DenyInternetInbound            – block all direct internet access
// ================================================

@description('Name of the pre-existing NSG attached to the ACA environment subnet.')
param nsgName string

@description('Tags to apply to security rule child resources.')
param tags object = {}

// ── Reference the NSG created by the AI Landing Zone ──────────────────────────
resource acaNsg 'Microsoft.Network/networkSecurityGroups@2024-05-01' existing = {
  name: nsgName
}

// ── Rule 3800: Allow Azure Load Balancer health probes ────────────────────────
// Azure Container Apps requires this rule to keep the managed environment
// healthy.  Without it the platform cannot probe Container App instances.
resource allowAzureLoadBalancerInbound 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = {
  name: 'AllowAzureLoadBalancerInbound'
  parent: acaNsg
  properties: {
    priority: 3800
    direction: 'Inbound'
    access: 'Allow'
    protocol: '*'
    sourcePortRange: '*'
    destinationPortRange: '*'
    sourceAddressPrefix: 'AzureLoadBalancer'
    destinationAddressPrefix: '*'
    description: 'Allow Azure Load Balancer infrastructure health probes (required for ACA)'
  }
}

// ── Rule 3900: Allow VNet-internal communication ──────────────────────────────
// Permits intra-VNet traffic so App Services, Application Gateway, and
// other VNet-integrated resources can reach the Container Apps via the
// CAE internal load balancer.
resource allowVNetInbound 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = {
  name: 'AllowVNetInbound'
  parent: acaNsg
  properties: {
    priority: 3900
    direction: 'Inbound'
    access: 'Allow'
    protocol: '*'
    sourcePortRange: '*'
    destinationPortRange: '*'
    sourceAddressPrefix: 'VirtualNetwork'
    destinationAddressPrefix: 'VirtualNetwork'
    description: 'Allow intra-VNet communication to Container Apps'
  }
  dependsOn: [allowAzureLoadBalancerInbound]
}

// ── Rule 4000: Deny all inbound internet traffic ──────────────────────────────
// This is the primary WAF enforcement rule.  All internet-sourced traffic
// is blocked; external users must traverse the Application Gateway / WAF
// path to reach the frontend, and backend Container Apps are never
// reachable directly from the internet.
resource denyInternetInbound 'Microsoft.Network/networkSecurityGroups/securityRules@2024-05-01' = {
  name: 'DenyInternetInbound'
  parent: acaNsg
  properties: {
    priority: 4000
    direction: 'Inbound'
    access: 'Deny'
    protocol: '*'
    sourcePortRange: '*'
    destinationPortRange: '*'
    sourceAddressPrefix: 'Internet'
    destinationAddressPrefix: '*'
    description: 'Deny direct internet access to backend Container Apps (WAF mode enforcement)'
  }
  dependsOn: [allowVNetInbound]
}

// ── Outputs ───────────────────────────────────────────────────────────────────
@description('Resource ID of the updated NSG.')
output nsgResourceId string = acaNsg.id
