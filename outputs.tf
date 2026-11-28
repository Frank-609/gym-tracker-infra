output "app_url" {
  description = "Public address of the website."
  value       = "https://${azurerm_linux_web_app.main.default_hostname}"
}

output "resource_group_name" {
  description = "Resource group holding every resource of this environment."
  value       = azurerm_resource_group.main.name
}

output "acr_name" {
  description = "Container registry that stores the app image."
  value       = azurerm_container_registry.main.name
}

output "key_vault_name" {
  description = "Key Vault holding the sheet-url and admin-token secrets."
  value       = azurerm_key_vault.main.name
}

output "storage_account_name" {
  description = "Storage account with the blobs, the queue and the table."
  value       = azurerm_storage_account.main.name
}

output "dashboard_url" {
  description = "Azure portal dashboard."
  value       = "https://portal.azure.com/#@${data.azurerm_client_config.current.tenant_id}/dashboard/arm${azurerm_portal_dashboard.main.id}"
}

# Repository variables of the app repository's CD workflow (none of them is a secret)
output "github_variables" {
  description = "Values to set as GitHub repository variables in the app repository."
  value = {
    ACR_NAME              = azurerm_container_registry.main.name
    AZURE_CLIENT_ID       = azurerm_user_assigned_identity.deploy.client_id
    AZURE_TENANT_ID       = data.azurerm_client_config.current.tenant_id
    AZURE_SUBSCRIPTION_ID = data.azurerm_client_config.current.subscription_id
    RESOURCE_GROUP        = azurerm_resource_group.main.name
    WEBAPP_NAME           = azurerm_linux_web_app.main.name
    WORKER_JOBS           = "${azurerm_container_app_job.sync.name} ${azurerm_container_app_job.drain.name}"
  }
}
