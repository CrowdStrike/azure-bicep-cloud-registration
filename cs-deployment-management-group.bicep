import { LogIngestionSettings } from 'models/log-ingestion.bicep'
import { DeploymentScriptSettings } from 'models/deployment-script.bicep'
import { DspmAccessScopesInput, resolveDspmAccessScopes } from 'models/scanning-roles.bicep'

targetScope = 'managementGroup'

metadata name = 'CrowdStrike Falcon Cloud Security Integration'
metadata description = 'Deploys CrowdStrike Falcon Cloud Security integration for asset inventory and real-time visibility and detection assessment'
metadata owner = 'CrowdStrike'

/*
  This Bicep template deploys CrowdStrike Falcon Cloud Security integration for
  asset inventory and real-time visibility and detection assessment.

  Copyright (c) 2025 CrowdStrike, Inc.
*/

/* Parameters */
@description('List of Azure management group IDs to monitor. These management groups will be configured for CrowdStrike monitoring.')
param managementGroupIds array = []

@description('List of Azure subscription IDs to monitor. These subscriptions will be configured for CrowdStrike monitoring.')
param subscriptionIds array = []

@description('List of Azure subscription IDs to exclude from deployment. Excluded subscriptions are skipped even if they belong to the specified management groups.')
param excludedSubscriptionIds array = []

@description('Subscription ID where CrowdStrike infrastructure resources will be deployed. This subscription hosts shared resources like event hubs.')
param csInfraSubscriptionId string = ''

@description('Maximum number of subscriptions per batch when deploying per-subscription resources (Activity Log diagnostic settings, asset inventory role assignments, agentless scanning infrastructure). Azure Resource Manager enforces an 800-item limit on template copy loops.')
@minValue(1)
@maxValue(800)
param subscriptionBatchSize int = 750

@description('Principal ID of the CrowdStrike application registered in Entra ID. This ID is used for role assignments and access control.')
param azurePrincipalId string

@description('Base URL of the Falcon API.')
param falconApiFqdn string = ''

@description('Client ID for the Falcon API.')
param falconClientId string = ''

@description('Client secret for the Falcon API.')
@secure()
param falconClientSecret string = ''

@description('List of IP addresses of CrowdStrike Falcon service. For the IP address list for your Falcon region, refer to https://falcon.crowdstrike.com/documentation/page/re07d589/add-crowdstrike-ip-addresses-to-cloud-provider-allowlists-0.')
param falconIpAddresses array = []

@description('Indicates whether this is the initial registration')
param isInitialRegistration bool = true

@description('Azure location (region) where global resources such as role definitions and event hub will be deployed. These tenant-wide resources only need to be created once regardless of how many subscriptions are monitored.')
param location string = deployment().location

@maxLength(4)
@description('Environment label (for example, prod, stag, dev) used for resource naming and tagging. Helps distinguish between different deployment environments.')
param env string = 'prod'

@description('Tags to be applied to all deployed resources. Used for resource organization and governance.')
param tags object = {
  CSTagVendor: 'CrowdStrike'
}

@maxLength(10)
@description('Optional prefix added to all resource names for organization and identification purposes.')
param resourceNamePrefix string = ''

@maxLength(10)
@description('Optional suffix added to all resource names for organization and identification purposes.')
param resourceNameSuffix string = ''

@description('Controls whether to enable real-time visibility and detection, which provides immediate insight into security events and threats across monitored Azure resources.')
param enableRealTimeVisibility bool = false

@description('Configuration settings for the log ingestion module, which enables monitoring of Azure activity and Entra ID logs')
param logIngestionSettings LogIngestionSettings = {
  activityLogSettings: {
    enabled: true
    deployRemediationPolicy: true
    existingEventhub: {
      use: false
      name: ''
      namespaceName: ''
      resourceGroupName: ''
      subscriptionId: ''
      consumerGroupName: ''
    }
  }
  entraIdLogSettings: {
    enabled: true
    existingEventhub: {
      use: false
      name: ''
      namespaceName: ''
      resourceGroupName: ''
      subscriptionId: ''
      consumerGroupName: ''
    }
  }
}

@description('Controls whether to enable DSPM.')
param enableDspm bool = false

@description('Controls whether to enable vulnerability scanning.')
param enableVulnerabilityScanning bool = false

@description('DSPM resource types to apply permissions for. Takes effect only when enableDspm is true. Omitted resource types default to true.')
param dspmAccessScopes DspmAccessScopesInput = {}

@description('Deprecated: Use agentlessScanningLocations instead. Azure locations (regions) where DSPM will be deployed.')
param dspmLocations array = []

@description('Deprecated: Use agentlessScanningLocationsPerSubscription instead. Azure locations (regions) where DSPM will be deployed as subscription ID to locations map.')
param dspmLocationsPerSubscription object = {}

@description('Azure locations (regions) where agentless scanning will be deployed. Replaces dspmLocations.')
param agentlessScanningLocations array = []

@description('Azure locations (regions) where agentless scanning will be deployed as subscription ID to locations map. Replaces dspmLocationsPerSubscription.')
param agentlessScanningLocationsPerSubscription object = {}

@description('Controls whether to deploy NAT Gateway for scanning environment.')
param agentlessScanningDeployNatGateway bool = true

@description('Azure agentless scanning host subscription ID. When set, cross-account scanning method is enabled and scanning infrastructure is deployed only to this subscription.')
param agentlessScanningHostSubscriptionId string = ''

@description('Per-region custom VNet configuration for agentless scanning. Keys are Azure region names; values contain scanners_subnet_id and clones_subnet_id.')
param agentlessScanningCustomVnetConfiguration object = {}

@description('Azure cloud type for this registration. Use "commercial" for standard Azure or "gov" for Azure Government.')
param accountType string = ''

@description('Configuration to use an existing, policy-compliant storage account for deployment scripts instead of the auto-provisioned one.')
param deploymentScriptSettings DeploymentScriptSettings?

/* Variables */
var normalizedExcludedSubscriptionIds = map(excludedSubscriptionIds, id => toLower(id))
var subscriptions = filter(
  union(subscriptionIds, csInfraSubscriptionId == '' ? [] : [csInfraSubscriptionId]),
  id => !contains(normalizedExcludedSubscriptionIds, toLower(id))
) // remove duplicated and excluded values
var managementGroups = union(
  length(managementGroupIds) == 0 && length(subscriptionIds) == 0 ? [tenant().tenantId] : managementGroupIds,
  []
) // remove duplicated values
var environment = length(env) > 0 ? '-${env}' : env
var shouldDeployLogIngestion = enableRealTimeVisibility
var shouldDeployScanningEnvironment = enableDspm || enableVulnerabilityScanning
var shouldResolveDeploymentScope = shouldDeployLogIngestion || shouldDeployScanningEnvironment
/* Input Validation */
// Resolve locations with fallback: new params take precedence, fall back to deprecated dspm params
var resolvedAgentlessScanningLocationsPerSubscription = toObject(
  filter(
    items(!empty(agentlessScanningLocationsPerSubscription)
      ? agentlessScanningLocationsPerSubscription
      : dspmLocationsPerSubscription),
    entry => !contains(normalizedExcludedSubscriptionIds, toLower(entry.key))
  ),
  entry => entry.key,
  entry => entry.value
)
var resolvedAgentlessScanningLocations = !empty(agentlessScanningLocations) ? agentlessScanningLocations : dspmLocations
var validatedFalconClientID = (shouldDeployLogIngestion || shouldDeployScanningEnvironment) && empty(falconClientId)
  ? fail('"falconClientId" is required when real-time visibility and detection is enabled, please specify it in parameters.bicepparam')
  : falconClientId
var validatedFalconClientSecret = (shouldDeployLogIngestion || shouldDeployScanningEnvironment) && empty(falconClientSecret)
  ? fail('"falconClientSecret" is required when real-time visibility and detection is enabled, please specify it to environment variable, "FALCON_CLIENT_SECRET"')
  : falconClientSecret
var validatedResourceNamePrefix = length(resourceNamePrefix) + length(resourceNameSuffix) > 10
  ? fail('Combined prefix and suffix length must not exceed 10 characters')
  : resourceNamePrefix
var validatedResourceNameSuffix = length(resourceNamePrefix) + length(resourceNameSuffix) > 10
  ? fail('Combined prefix and suffix length must not exceed 10 characters')
  : resourceNameSuffix
var validatedDeploymentScriptSettings = (deploymentScriptSettings != null && split(
    deploymentScriptSettings!.storageAccountId,
    '/'
  )[2] != csInfraSubscriptionId)
  ? fail('"deploymentScriptSettings.storageAccountId" must be in the "csInfraSubscriptionId" subscription, since deployment scripts only support an existing storage account from their own subscription')
  : (deploymentScriptSettings.?subnetId != null && split(deploymentScriptSettings!.subnetId!, '/')[2] != csInfraSubscriptionId)
      ? fail('"deploymentScriptSettings.subnetId" must be in the "csInfraSubscriptionId" subscription, since deployment scripts always run there and Azure Container Instances require the delegated subnet to be in the same subscription as the container group')
      : (deploymentScriptSettings != null && deploymentScriptSettings.?subnetId == null && empty(deploymentScriptSettings.?storageAccountKey))
          ? fail('"deploymentScriptSettings.storageAccountKey" is required unless "deploymentScriptSettings.subnetId" is set - Azure Container Instances can only mount an existing storage account without a key when running inside a virtual network')
          : deploymentScriptSettings
var validatedAgentlessScanningLocationsPerSubscription = shouldDeployScanningEnvironment && (empty(resolvedAgentlessScanningLocationsPerSubscription) && empty(resolvedAgentlessScanningLocations))
  ? fail('either "agentlessScanningLocationsPerSubscription" or "agentlessScanningLocations" must be non-empty if DSPM or vulnerability scanning is enabled')
  : resolvedAgentlessScanningLocationsPerSubscription
var validatedAgentlessScanningLocations = shouldDeployScanningEnvironment && (empty(resolvedAgentlessScanningLocationsPerSubscription) && empty(resolvedAgentlessScanningLocations))
  ? fail('either "agentlessScanningLocationsPerSubscription" or "agentlessScanningLocations" must be non-empty if DSPM or vulnerability scanning is enabled')
  : resolvedAgentlessScanningLocations

/* Agentless Cross-Account Validation */
// In cross-account mode with per-subscription locations, target subscriptions must only use regions available on the host subscription
var hostSubscriptionLocationsFromMap = !empty(agentlessScanningHostSubscriptionId) && !empty(validatedAgentlessScanningLocationsPerSubscription) && contains(
    validatedAgentlessScanningLocationsPerSubscription,
    agentlessScanningHostSubscriptionId
  )
  ? validatedAgentlessScanningLocationsPerSubscription[agentlessScanningHostSubscriptionId]
  : []
var subscriptionsWithInvalidLocations = !empty(agentlessScanningHostSubscriptionId) && !empty(validatedAgentlessScanningLocationsPerSubscription)
  ? filter(
      items(validatedAgentlessScanningLocationsPerSubscription),
      entity =>
        entity.key != agentlessScanningHostSubscriptionId && !empty(filter(
          entity.value,
          location => !contains(hostSubscriptionLocationsFromMap, location)
        ))
    )
  : []
var validatedAgentlessScanningLocationsPerSubscriptionMap = !empty(subscriptionsWithInvalidLocations)
  ? fail('In cross-account mode, target subscriptions must only use regions deployed in the host subscription. Invalid subscriptions: ${string(map(subscriptionsWithInvalidLocations, entity => entity.key))}')
  : validatedAgentlessScanningLocationsPerSubscription

/* Agentless Custom VNet Validation */
var allEffectiveAgentlessScanningLocations = !empty(validatedAgentlessScanningLocationsPerSubscriptionMap)
  ? hostSubscriptionLocationsFromMap
  : validatedAgentlessScanningLocations
// If custom VNet config is provided, all agentless scanning locations must be present in it
var missingCustomVnetLocations = !empty(agentlessScanningCustomVnetConfiguration)
  ? filter(
      allEffectiveAgentlessScanningLocations,
      location => !contains(objectKeys(agentlessScanningCustomVnetConfiguration), location)
    )
  : []
// Each entry must have both scanners_subnet_id and clones_subnet_id
var entriesMissingScannersSubnet = !empty(agentlessScanningCustomVnetConfiguration)
  ? filter(
      objectKeys(agentlessScanningCustomVnetConfiguration),
      location =>
        !contains(agentlessScanningCustomVnetConfiguration[location], 'scanners_subnet_id') || empty(string(agentlessScanningCustomVnetConfiguration[location].scanners_subnet_id))
    )
  : []
var entriesMissingClonesSubnet = !empty(agentlessScanningCustomVnetConfiguration)
  ? filter(
      objectKeys(agentlessScanningCustomVnetConfiguration),
      location =>
        !contains(agentlessScanningCustomVnetConfiguration[location], 'clones_subnet_id') || empty(string(agentlessScanningCustomVnetConfiguration[location].clones_subnet_id))
    )
  : []
var incompleteCustomVnetEntries = union(entriesMissingScannersSubnet, entriesMissingClonesSubnet)
// Custom VNet subnets must be in the same subscription as the host subscription
var scannersSubnetsInWrongSubscription = !empty(agentlessScanningCustomVnetConfiguration) && empty(incompleteCustomVnetEntries)
  ? filter(
      objectKeys(agentlessScanningCustomVnetConfiguration),
      location =>
        split(string(agentlessScanningCustomVnetConfiguration[location].scanners_subnet_id), '/')[2] != agentlessScanningHostSubscriptionId
    )
  : []
var clonesSubnetsInWrongSubscription = !empty(agentlessScanningCustomVnetConfiguration) && empty(incompleteCustomVnetEntries)
  ? filter(
      objectKeys(agentlessScanningCustomVnetConfiguration),
      location =>
        split(string(agentlessScanningCustomVnetConfiguration[location].clones_subnet_id), '/')[2] != agentlessScanningHostSubscriptionId
    )
  : []
var customVnetSubnetsInWrongSubscription = union(scannersSubnetsInWrongSubscription, clonesSubnetsInWrongSubscription)
var validatedCustomVnetConfiguration = !empty(agentlessScanningCustomVnetConfiguration) && empty(agentlessScanningHostSubscriptionId)
  ? fail('agentlessScanningCustomVnetConfiguration requires agentlessScanningHostSubscriptionId to be set')
  : !empty(missingCustomVnetLocations)
      ? fail('agentlessScanningCustomVnetConfiguration must include all agentless scanning locations. Missing: ${string(missingCustomVnetLocations)}')
      : !empty(incompleteCustomVnetEntries)
          ? fail('Each entry in agentlessScanningCustomVnetConfiguration must have both scanners_subnet_id and clones_subnet_id. Invalid entries: ${string(incompleteCustomVnetEntries)}')
          : !empty(customVnetSubnetsInWrongSubscription)
              ? fail('Custom VNet subnets must be in the host subscription (${agentlessScanningHostSubscriptionId}). Invalid locations: ${string(customVnetSubnetsInWrongSubscription)}')
              : agentlessScanningCustomVnetConfiguration

/* Resources used across modules
1. Role assignments to the CrowdStrike's app service principal
2. Discover subscriptions of the specified management groups
*/
module assetInventory 'modules/cs-asset-inventory-mg.bicep' = {
  name: '${validatedResourceNamePrefix}cs-inv-mg-deployment${environment}${validatedResourceNameSuffix}'
  params: {
    managementGroupIds: managementGroups
    subscriptionIds: subscriptions
    azurePrincipalId: azurePrincipalId
    resourceNamePrefix: validatedResourceNamePrefix
    resourceNameSuffix: validatedResourceNameSuffix
    env: env
    batchSize: subscriptionBatchSize
  }
}

var resourceGroupName = '${validatedResourceNamePrefix}rg-cs${environment}${validatedResourceNameSuffix}'
module infraResourceGroup 'modules/common/resourceGroup.bicep' = if (shouldDeployLogIngestion || shouldResolveDeploymentScope) {
  name: '${validatedResourceNamePrefix}cs-rg${environment}${validatedResourceNameSuffix}'
  scope: subscription(csInfraSubscriptionId)
  params: {
    resourceGroupName: resourceGroupName
    location: location
    tags: tags
  }
}

module scriptRunnerIdentity 'modules/cs-script-runner-identity-mg.bicep' = if (shouldResolveDeploymentScope) {
  name: '${validatedResourceNamePrefix}cs-script-runner-identity${environment}${validatedResourceNameSuffix}'

  params: {
    csInfraSubscriptionId: csInfraSubscriptionId
    managementGroupIds: managementGroups
    resourceGroupName: resourceGroupName
    resourceNamePrefix: validatedResourceNamePrefix
    resourceNameSuffix: validatedResourceNameSuffix
    env: env
    location: location
    tags: tags
    deploymentScriptSettings: validatedDeploymentScriptSettings
  }

  dependsOn: [
    infraResourceGroup
  ]
}

module deploymentScope 'modules/cs-deployment-scope-mg.bicep' = if (shouldResolveDeploymentScope) {
  name: '${validatedResourceNamePrefix}cs-deployment-scope${environment}${validatedResourceNameSuffix}'
  params: {
    managementGroupIds: managementGroups
    subscriptionIds: subscriptions
    excludedSubscriptionIds: normalizedExcludedSubscriptionIds
    resourceGroupName: resourceGroupName
    scriptRunnerIdentityId: scriptRunnerIdentity!.outputs.id
    csInfraSubscriptionId: csInfraSubscriptionId
    resourceNamePrefix: validatedResourceNamePrefix
    resourceNameSuffix: validatedResourceNameSuffix
    env: env
    location: location
    tags: tags
    deploymentScriptSettings: validatedDeploymentScriptSettings
  }
}

var subscriptionIdsWithResourceGroup = !empty(validatedAgentlessScanningLocationsPerSubscription)
  ? objectKeys(validatedAgentlessScanningLocationsPerSubscription)
  : deploymentScope!!.outputs.allSubscriptions
module perSubscriptionResourceGroups 'modules/cs-resource-groups-mg.bicep' = if (shouldDeployScanningEnvironment) {
  name: '${validatedResourceNamePrefix}cs-per-subscription-rg${environment}${validatedResourceNameSuffix}'
  params: {
    subscriptionIds: subscriptionIdsWithResourceGroup
    ignoredSubscriptionIds: [csInfraSubscriptionId]
    resourceGroupName: resourceGroupName
    resourceNamePrefix: validatedResourceNamePrefix
    resourceNameSuffix: validatedResourceNameSuffix
    env: env
    location: location
    tags: tags
  }
}

module logIngestion 'modules/cs-log-ingestion-mg.bicep' = if (shouldDeployLogIngestion) {
  name: '${validatedResourceNamePrefix}cs-log-mg-deployment${environment}${validatedResourceNameSuffix}'
  params: {
    managementGroupIds: managementGroups
    subscriptionIds: deploymentScope!.outputs.allSubscriptions
    csInfraSubscriptionId: csInfraSubscriptionId
    resourceGroupName: resourceGroupName
    activityLogSettings: logIngestionSettings.?activityLogSettings ?? {
      enabled: true
    }
    entraIdLogSettings: logIngestionSettings.?entraIdLogSettings ?? {
      enabled: true
    }
    falconIpAddresses: falconIpAddresses
    azurePrincipalId: azurePrincipalId
    resourceNamePrefix: validatedResourceNamePrefix
    resourceNameSuffix: validatedResourceNameSuffix
    location: location
    env: env
    tags: tags
    accountType: accountType
    batchSize: subscriptionBatchSize
  }
  dependsOn: [
    infraResourceGroup
  ]
}

/* Agentless Scanning Environment Map */
var scanningEnvironmentLocationsPerSubscriptionMap = !empty(validatedAgentlessScanningLocationsPerSubscriptionMap)
  ? map(items(validatedAgentlessScanningLocationsPerSubscriptionMap), entity => {
      subscriptionId: entity.key
      locations: map(entity.value, location => {
        name: location
        customScannersSubnet: entity.key == agentlessScanningHostSubscriptionId && contains(
            validatedCustomVnetConfiguration,
            location
          )
          ? validatedCustomVnetConfiguration[location].scanners_subnet_id
          : ''
        customClonesSubnet: entity.key == agentlessScanningHostSubscriptionId && contains(
            validatedCustomVnetConfiguration,
            location
          )
          ? validatedCustomVnetConfiguration[location].clones_subnet_id
          : ''
      })
    })
  : map(deploymentScope!!.outputs.allSubscriptions, subscriptionId => {
      subscriptionId: subscriptionId
      locations: map(validatedAgentlessScanningLocations, location => {
        name: location
        customScannersSubnet: subscriptionId == agentlessScanningHostSubscriptionId && contains(
            validatedCustomVnetConfiguration,
            location
          )
          ? validatedCustomVnetConfiguration[location].scanners_subnet_id
          : ''
        customClonesSubnet: subscriptionId == agentlessScanningHostSubscriptionId && contains(
            validatedCustomVnetConfiguration,
            location
          )
          ? validatedCustomVnetConfiguration[location].clones_subnet_id
          : ''
      })
    })

/* Per-management-group subscription mapping from deployment scope */
var subscriptionsByMg = shouldResolveDeploymentScope ? deploymentScope!.outputs.subscriptionsByManagementGroup : []

module scanningEnvironment 'modules/cs-scanning-mg.bicep' = if (shouldDeployScanningEnvironment) {
  name: '${validatedResourceNamePrefix}cs-scanning-mg${environment}${validatedResourceNameSuffix}'
  params: {
    falconClientId: validatedFalconClientID
    falconClientSecret: validatedFalconClientSecret
    scanningPrincipalId: azurePrincipalId
    scanningEnvironmentLocationsPerSubscriptionMap: scanningEnvironmentLocationsPerSubscriptionMap
    subscriptionsByManagementGroup: subscriptionsByMg
    csInfraSubscriptionId: csInfraSubscriptionId
    agentlessScanningDeployNatGateway: agentlessScanningDeployNatGateway
    agentlessScanningHostSubscriptionId: agentlessScanningHostSubscriptionId
    inputEnableDspm: enableDspm
    resolvedDspmAccessScopes: resolveDspmAccessScopes(enableDspm, dspmAccessScopes)
    inputDspmAccessScopes: dspmAccessScopes
    inputEnableVulnerabilityScanning: enableVulnerabilityScanning
    inputAgentlessScanningLocations: validatedAgentlessScanningLocations
    inputAgentlessScanningLocationsPerSubscription: validatedAgentlessScanningLocationsPerSubscription
    inputAgentlessScanningCustomVnetConfiguration: validatedCustomVnetConfiguration
    resourceGroupName: resourceGroupName
    resourceNamePrefix: validatedResourceNamePrefix
    resourceNameSuffix: validatedResourceNameSuffix
    env: env
    tags: tags
    batchSize: subscriptionBatchSize
  }
  dependsOn: [
    infraResourceGroup
    perSubscriptionResourceGroups
  ]
}

module updateRegistration 'modules/cs-update-registration-rg.bicep' = if (shouldDeployLogIngestion) {
  name: '${validatedResourceNamePrefix}cs-update-reg-mg${environment}${validatedResourceNameSuffix}'
  scope: az.resourceGroup(csInfraSubscriptionId, resourceGroupName)
  params: {
    isInitialRegistration: isInitialRegistration
    falconApiFqdn: falconApiFqdn
    falconClientId: validatedFalconClientID
    falconClientSecret: validatedFalconClientSecret
    accountType: accountType
    activityLogEventHubId: logIngestion!.outputs.activityLogEventHubId
    activityLogEventHubConsumerGroupName: logIngestion!.outputs.activityLogEventHubConsumerGroupName
    entraLogEventHubId: logIngestion!.outputs.entraLogEventHubId
    entraLogEventHubConsumerGroupName: logIngestion!.outputs.entraLogEventHubConsumerGroupName
    resourceNamePrefix: validatedResourceNamePrefix
    resourceNameSuffix: validatedResourceNameSuffix
    env: env
    location: location
    tags: tags
    deploymentScriptSettings: validatedDeploymentScriptSettings
    scriptRunnerIdentityId: scriptRunnerIdentity!.outputs.id
  }
}

var eventHubSettings = shouldDeployLogIngestion
  ? concat(
      logIngestion!.outputs.activityLogEventHubId != ''
        ? [
            {
              purpose: 'activity_logs'
              event_hub_id: logIngestion!.outputs.activityLogEventHubId
              consumer_group: logIngestion!.outputs.activityLogEventHubConsumerGroupName
              management_type: logIngestion!.outputs.activityLogEventHubManagementType
            }
          ]
        : [],
      logIngestion!.outputs.entraLogEventHubId != ''
        ? [
            {
              purpose: 'entra_logs'
              event_hub_id: logIngestion!.outputs.entraLogEventHubId
              consumer_group: logIngestion!.outputs.entraLogEventHubConsumerGroupName
              management_type: logIngestion!.outputs.entraLogEventHubManagementType
            }
          ]
        : []
    )
  : []

output customReaderRoleNameForSubs array = assetInventory.outputs.customRoleNameForSubs
output customReaderRoleNameForMGs array = assetInventory.outputs.customRoleNameForMGs
output activityLogEventHubId string = shouldDeployLogIngestion ? logIngestion!.outputs.activityLogEventHubId : ''
output activityLogEventHubConsumerGroupName string = shouldDeployLogIngestion
  ? logIngestion!.outputs.activityLogEventHubConsumerGroupName
  : ''
output entraLogEventHubId string = shouldDeployLogIngestion ? logIngestion!.outputs.entraLogEventHubId : ''
output entraLogEventHubConsumerGroupName string = shouldDeployLogIngestion
  ? logIngestion!.outputs.entraLogEventHubConsumerGroupName
  : ''
output eventHubSettings array = eventHubSettings
