terraform {
  required_version = ">= 1.9"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }

  # Remote state in an Azure Storage account; the blob lease provides state locking.
  # The account is the one resource created by hand (bootstrap), so its name is passed
  # at init time: terraform init -backend-config=environments/prod.backend.hcl
  backend "azurerm" {}
}

provider "azurerm" {
  features {}
  storage_use_azuread = true # data-plane access with Entra ID, no storage account keys
}
