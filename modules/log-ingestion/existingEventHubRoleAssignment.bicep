/*
  This Bicep template grants the CrowdStrike service principal access to an existing (customer-provided) Event Hub.
  The role assignments are scoped to the Event Hub itself, not its namespace or resource group, since the
  Event Hub may live outside the registration scope.
  Copyright (c) 2025 CrowdStrike, Inc.
*/

@description('Name of the existing Event Hub namespace. Must be in the resource group this module is deployed to.')
param eventHubNamespaceName string

@description('Name of the existing Event Hub instance that CrowdStrike reads logs from.')
param eventHubName string

@description('Principal ID of the CrowdStrike application registered in Entra ID.')
param azurePrincipalId string

var roleDefinitionIds = [
  'acdd72a7-3385-48ef-bd42-f606fba81ae7' // Reader: health checks read the Event Hub and its consumer group via ARM
  'a638d3c7-ab3a-418d-83e6-5f17a39d4fde' // Azure Event Hubs Data Receiver: receive events over AMQP
]

resource eventHubNamespace 'Microsoft.EventHub/namespaces@2024-01-01' existing = {
  name: eventHubNamespaceName
}

resource eventHub 'Microsoft.EventHub/namespaces/eventhubs@2024-01-01' existing = {
  name: eventHubName
  parent: eventHubNamespace
}

resource roleAssignments 'Microsoft.Authorization/roleAssignments@2022-04-01' = [
  for roleDefinitionId in roleDefinitionIds: {
    // 'eventhub-scope' keeps the name distinct from the resource group scoped assignment that earlier versions
    // created, since ARM rejects reusing a role assignment name at a different scope.
    name: guid(azurePrincipalId, roleDefinitionId, eventHub.id, 'eventhub-scope')
    scope: eventHub
    properties: {
      roleDefinitionId: resourceId('Microsoft.Authorization/roleDefinitions', roleDefinitionId)
      principalId: azurePrincipalId
      principalType: 'ServicePrincipal'
    }
  }
]
