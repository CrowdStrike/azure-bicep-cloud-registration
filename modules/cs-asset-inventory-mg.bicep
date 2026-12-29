import { maxAssetInventoryBatchSize } from 'asset-inventory/assetInventorySubBatch.bicep'

targetScope = 'managementGroup'

/*
  This Bicep template deploys infrastructure to enable CrowdStrike Asset Inventory
  Copyright (c) 2025 CrowdStrike, Inc.
*/

@description('Optional prefix added to all resource names for organization and identification purposes.')
param resourceNamePrefix string

@description('Optional suffix added to all resource names for organization and identification purposes.')
param resourceNameSuffix string

@description('List of Azure management group IDs to monitor. These management groups will be configured for CrowdStrike monitoring.')
param managementGroupIds array

@description('List of Azure subscription IDs to monitor. These subscriptions will be configured for CrowdStrike monitoring.')
param subscriptionIds array

@description('Principal ID of the CrowdStrike application registered in Entra ID. This service principal will be granted necessary permissions.')
param azurePrincipalId string

@description('Environment label (e.g., prod, stag, dev) used for resource naming and tagging. Helps distinguish between different deployment environments.')
param env string

@description('Maximum number of subscriptions per batch for Asset Inventory role assignment deployment. Capped at maxAssetInventoryBatchSize.')
@minValue(1)
param batchSize int

@description('Controls whether to assign the Cognitive Services Data Reader role.')
param enableCognitiveServicesDataReader bool

var environment = length(env) > 0 ? '-${env}' : env
var shouldDeployForSubs = !contains(managementGroupIds, tenant().tenantId)
var assetInventoryBatchSize = min(batchSize, maxAssetInventoryBatchSize)
var numberOfBatches = (length(subscriptionIds) + assetInventoryBatchSize - 1) / assetInventoryBatchSize

module deploymentForSubs 'asset-inventory/assetInventorySubBatch.bicep' = [
  for i in range(0, numberOfBatches): if (shouldDeployForSubs) {
    name: '${resourceNamePrefix}cs-inv-batch-${i}${environment}${resourceNameSuffix}'
    scope: subscription(subscriptionIds[i * assetInventoryBatchSize])
    params: {
      subscriptionIds: take(skip(subscriptionIds, i * assetInventoryBatchSize), assetInventoryBatchSize)
      azurePrincipalId: azurePrincipalId
      resourceNamePrefix: resourceNamePrefix
      resourceNameSuffix: resourceNameSuffix
      env: env
      enableDataReader: enableCognitiveServicesDataReader
      batchNumber: i
    }
  }
]

/* Define required permissions at Azure Management Group scope */
module deploymentForMGs 'asset-inventory/assetInventoryForMgmtGroup.bicep' = [
  for mgmtGroupId in managementGroupIds: {
    name: '${resourceNamePrefix}cs-inv-deployment-mg-${uniqueString(mgmtGroupId)}${environment}${resourceNameSuffix}'
    scope: managementGroup(mgmtGroupId)
    params: {
      azurePrincipalId: azurePrincipalId
      resourceNamePrefix: resourceNamePrefix
      resourceNameSuffix: resourceNameSuffix
      env: env
      enableDataReader: enableCognitiveServicesDataReader
    }
  }
]

output customRoleNameForSubs array = [
  for (sub, i) in subscriptionIds: shouldDeployForSubs
    ? deploymentForSubs[i / assetInventoryBatchSize]!.outputs.customRoleNames[i % assetInventoryBatchSize]
    : ''
]
output customRoleNameForMGs array = [
  for (mgmtGroupId, i) in managementGroupIds: deploymentForMGs[i].outputs.customRoleName
]
