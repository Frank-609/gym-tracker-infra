# Identities, Key Vault, least-privilege RBAC and Azure Policy.
#
# Each component signs in with its own user-assigned managed identity (no passwords, no keys):
#   id-...-web     web app: reads reports and sets, sends "Sync now" messages, reads the admin token
#   id-...-worker  sync jobs: writes snapshots, reports and sets, handles the queue, reads the sheet link
#   id-...-deploy  GitHub Actions (OIDC): pushes images and points the web app and the jobs at them

resource "azurerm_user_assigned_identity" "web" {
  name                = "id-${local.name}-web"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_user_assigned_identity" "worker" {
  name                = "id-${local.name}-worker"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_user_assigned_identity" "deploy" {
  name                = "id-${local.name}-deploy"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

# GitHub Actions of the app repository, running in its "prod" environment, may sign in as
# id-...-deploy. No secret is stored in GitHub: the workflow presents a short-lived OIDC token.
resource "azurerm_federated_identity_credential" "github" {
  name      = "github-${replace(var.github_repository, "/", "-")}-prod"
  parent_id = azurerm_user_assigned_identity.deploy.id
  issuer    = "https://token.actions.githubusercontent.com"
  audience  = ["api://AzureADTokenExchange"]
  subject   = "repo:${var.github_repository}:environment:prod"
}

# ------------------------------------------------------------------ Key Vault
# Holds the two secrets: sheet-url (published link of the Google Sheet) and admin-token
# (protects the Sync button). They are set with `az keyvault secret set`, never by Terraform,
# so they appear neither in the code nor in the state.

resource "azurerm_key_vault" "main" {
  name                       = "kv-${local.name}-${local.suffix}"
  location                   = azurerm_resource_group.main.location
  resource_group_name        = azurerm_resource_group.main.name
  tenant_id                  = data.azurerm_client_config.current.tenant_id
  sku_name                   = "standard"
  rbac_authorization_enabled = true
  purge_protection_enabled   = false # lets the vault be deleted for good after grading
  soft_delete_retention_days = 7
  tags                       = local.tags

  # Private by default. While secrets are being set, operator_ip opens it to that one address.
  public_network_access_enabled = var.operator_ip != null
  network_acls {
    default_action = "Deny"
    bypass         = "AzureServices"
    ip_rules       = var.operator_ip == null ? [] : [var.operator_ip]
  }
}

resource "azurerm_private_endpoint" "vault" {
  name                = "pe-${azurerm_key_vault.main.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  subnet_id           = azurerm_subnet.data.id
  tags                = local.tags

  private_service_connection {
    name                           = "psc-vault"
    private_connection_resource_id = azurerm_key_vault.main.id
    subresource_names              = ["vault"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [azurerm_private_dns_zone.zone["vault"].id]
  }
}

# ------------------------------------------------------------------ RBAC (least privilege)
# Storage roles are given on the single container, queue or table that is needed.

locals {
  sa_id = azurerm_storage_account.main.id
  scope = {
    raw     = "${local.sa_id}/blobServices/default/containers/raw-snapshots"
    reports = "${local.sa_id}/blobServices/default/containers/reports"
    queue   = "${local.sa_id}/queueServices/default/queues/sync-requests"
    poison  = "${local.sa_id}/queueServices/default/queues/sync-requests-poison"
    sets    = "${local.sa_id}/tableServices/default/tables/sets"
  }
  web    = azurerm_user_assigned_identity.web.principal_id
  worker = azurerm_user_assigned_identity.worker.principal_id
  deploy = azurerm_user_assigned_identity.deploy.principal_id

  role_assignments = {
    web-acr-pull        = { principal = local.web, role = "AcrPull", scope = azurerm_container_registry.main.id }
    web-reports-read    = { principal = local.web, role = "Storage Blob Data Reader", scope = local.scope.reports }
    web-sets-read       = { principal = local.web, role = "Storage Table Data Reader", scope = local.scope.sets }
    web-queue-send      = { principal = local.web, role = "Storage Queue Data Message Sender", scope = local.scope.queue }
    web-secrets-read    = { principal = local.web, role = "Key Vault Secrets User", scope = azurerm_key_vault.main.id }
    worker-acr-pull     = { principal = local.worker, role = "AcrPull", scope = azurerm_container_registry.main.id }
    worker-raw-write    = { principal = local.worker, role = "Storage Blob Data Contributor", scope = local.scope.raw }
    worker-reports      = { principal = local.worker, role = "Storage Blob Data Contributor", scope = local.scope.reports }
    worker-sets-write   = { principal = local.worker, role = "Storage Table Data Contributor", scope = local.scope.sets }
    worker-queue        = { principal = local.worker, role = "Storage Queue Data Contributor", scope = local.scope.queue }
    worker-poison       = { principal = local.worker, role = "Storage Queue Data Contributor", scope = local.scope.poison }
    worker-secrets-read = { principal = local.worker, role = "Key Vault Secrets User", scope = azurerm_key_vault.main.id }
    deploy-acr-push     = { principal = local.deploy, role = "AcrPush", scope = azurerm_container_registry.main.id }
    deploy-webapp       = { principal = local.deploy, role = "Website Contributor", scope = azurerm_linux_web_app.main.id }
    deploy-environment  = { principal = local.deploy, role = "Reader", scope = azurerm_container_app_environment.main.id }
    # Updating a job re-sends its identity, which needs the "assign" permission on that identity
    deploy-worker-id = { principal = local.deploy, role = "Managed Identity Operator", scope = azurerm_user_assigned_identity.worker.id }
    # The person running Terraform sets the two secrets
    operator-secrets = { principal = data.azurerm_client_config.current.object_id, role = "Key Vault Secrets Officer", scope = azurerm_key_vault.main.id }
  }
}

resource "azurerm_role_assignment" "main" {
  for_each             = local.role_assignments
  principal_id         = each.value.principal
  role_definition_name = each.value.role
  scope                = each.value.scope
}

# Kept apart because the jobs themselves wait for the roles above (they pull with AcrPull)
resource "azurerm_role_assignment" "deploy_jobs" {
  for_each = {
    sync  = azurerm_container_app_job.sync.id
    drain = azurerm_container_app_job.drain.id
  }
  principal_id         = local.deploy
  role_definition_name = "Contributor" # on this one job only: CD changes its image
  scope                = each.value
}

# ------------------------------------------------------------------ Azure Policy

# Deny: nothing may be created outside the chosen region (global resources such as DNS zones are exempt)
resource "azurerm_resource_group_policy_assignment" "allowed_locations" {
  name                 = "allowed-locations"
  display_name         = "Allowed locations: ${var.location} only"
  resource_group_id    = azurerm_resource_group.main.id
  policy_definition_id = "/providers/Microsoft.Authorization/policyDefinitions/e56962a6-4747-49cd-b67b-bf8b01975c4c"
  parameters = jsonencode({
    listOfAllowedLocations = { value = [var.location] }
  })
}

# Modify: every resource gets the owner, project and environment tags of its resource group,
# including resources Azure creates by itself (private endpoint network cards, alert rules...)
resource "azurerm_resource_group_policy_assignment" "inherit_tag" {
  for_each             = local.tags
  name                 = "inherit-tag-${each.key}"
  display_name         = "Inherit the ${each.key} tag from the resource group"
  resource_group_id    = azurerm_resource_group.main.id
  policy_definition_id = "/providers/Microsoft.Authorization/policyDefinitions/ea3f2387-9b95-492a-a190-fcdc54f7b070"
  location             = azurerm_resource_group.main.location
  parameters = jsonencode({
    tagName = { value = each.key }
  })

  identity {
    type = "SystemAssigned" # used by remediation tasks on resources that already exist
  }
}

resource "azurerm_role_assignment" "policy_tags" {
  for_each             = azurerm_resource_group_policy_assignment.inherit_tag
  principal_id         = each.value.identity[0].principal_id
  role_definition_name = "Tag Contributor" # can change tags and nothing else
  scope                = azurerm_resource_group.main.id
}
