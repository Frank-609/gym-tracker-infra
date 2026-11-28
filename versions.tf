terraform {
  required_version = ">= 1.9"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    azapi = {
      source  = "azure/azapi"
      version = "~> 2.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
  }

  # Remote state in an Azure Storage account; the blob lease provides state locking.
  # The account is the one resource created by hand (scripts/bootstrap-state.sh), so its
  # name is passed at init time: terraform init -backend-config=environments/prod.backend.hcl
  backend "azurerm" {}
}

provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy = true # `terraform destroy` frees the vault name right away
    }
    storage {
      # Storage and Key Vault have no public endpoint, so Terraform only talks to
      # Azure Resource Manager and never to their data plane.
      data_plane_available = false
    }
    resource_group {
      # Azure adds a few resources by itself (for example the App Insights smart detection
      # rule); let `terraform destroy` remove them with the resource group.
      prevent_deletion_if_contains_resources = false
    }
  }
  storage_use_azuread = true # Entra ID instead of storage account keys
}
