data "azurerm_client_config" "current" {}

# Storage accounts, Key Vaults, registries and web apps need globally unique names
resource "random_string" "suffix" {
  length  = 4
  upper   = false
  special = false
}

locals {
  name    = "${var.project}-${var.environment}" # gym-tracker-prod
  compact = replace(local.name, "-", "")        # gymtrackerprod, for names without dashes
  suffix  = random_string.suffix.result
  image   = "${azurerm_container_registry.main.login_server}/${var.project}:bootstrap"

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
