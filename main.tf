locals {
  name = "${var.project}-${var.environment}"

  # Mandatory on every resource (brief: governance)
  tags = {
    owner       = var.owner
    project     = var.project
    environment = var.environment
  }
}

resource "azurerm_resource_group" "main" {
  name     = "rg-${local.name}"
  location = var.location
  tags     = local.tags
}
