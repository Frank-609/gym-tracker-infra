output "resource_group_name" {
  description = "Resource group holding every resource of this environment."
  value       = azurerm_resource_group.main.name
}
