# One storage account, three storage services:
#   Blob   raw-snapshots  every downloaded copy of the sheet (lifecycle: Cool after 7 days, deleted after 90)
#          reports        latest.json read by the dashboard, plus one Markdown report per week
#   Queue  sync-requests  "Sync now" button -> worker (sync-requests-poison keeps failed requests)
#   Table  sets           one row per logged set, partitioned by week
# Replication: LRS. The Google Sheet is the source of truth, so everything here can be rebuilt
# by running a sync; paying for a second zone or region would not protect anything unique.
# Network: the firewall only lets in the two subnets of the VNet (service endpoints), and the
# queue has a private endpoint as well.

locals {
  containers = ["raw-snapshots", "reports"]
  queues     = ["sync-requests", "sync-requests-poison"]
}

resource "azurerm_storage_account" "main" {
  name                             = "st${local.compact}${local.suffix}"
  location                         = azurerm_resource_group.main.location
  resource_group_name              = azurerm_resource_group.main.name
  account_kind                     = "StorageV2"
  account_tier                     = "Standard"
  account_replication_type         = "LRS"
  access_tier                      = "Hot"
  min_tls_version                  = "TLS1_2"
  https_traffic_only_enabled       = true
  shared_access_key_enabled        = false # managed identities only, no keys to leak
  default_to_oauth_authentication  = true
  allow_nested_items_to_be_public  = false
  public_network_access_enabled    = true # the firewall below decides who gets in
  cross_tenant_replication_enabled = false
  tags                             = local.tags

  network_rules {
    default_action             = "Deny"
    virtual_network_subnet_ids = [azurerm_subnet.app.id, azurerm_subnet.worker.id]
    bypass                     = ["AzureServices"]
  }

  blob_properties {
    delete_retention_policy {
      days = 7
    }
    container_delete_retention_policy {
      days = 7
    }
  }
}

resource "azurerm_storage_container" "container" {
  for_each              = toset(local.containers)
  name                  = each.value
  storage_account_id    = azurerm_storage_account.main.id
  container_access_type = "private"
}

resource "azurerm_storage_queue" "queue" {
  for_each           = toset(local.queues)
  name               = each.value
  storage_account_id = azurerm_storage_account.main.id
}

# azurerm reads a table's settings through the data plane, which is private here,
# so the table is declared with azapi, which only talks to Azure Resource Manager.
resource "azapi_resource" "sets_table" {
  type      = "Microsoft.Storage/storageAccounts/tableServices/tables@2023-05-01"
  name      = "sets"
  parent_id = "${azurerm_storage_account.main.id}/tableServices/default"
  body      = {}
}

resource "azurerm_storage_management_policy" "main" {
  storage_account_id = azurerm_storage_account.main.id

  rule {
    name    = "raw-snapshots-cool-then-delete"
    enabled = true
    filters {
      blob_types   = ["blockBlob"]
      prefix_match = ["raw-snapshots/"]
    }
    actions {
      base_blob {
        tier_to_cool_after_days_since_modification_greater_than = 7  # rarely read after a week
        delete_after_days_since_modification_greater_than       = 90 # Cool has a 30-day minimum
      }
      version {
        delete_after_days_since_creation = 7
      }
    }
  }
}

# The queue also gets a private endpoint: KEDA checks the queue length from the Container Apps
# platform, outside snet-worker, so the firewall above would refuse it.
resource "azurerm_private_endpoint" "queue" {
  name                = "pe-${azurerm_storage_account.main.name}-queue"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  subnet_id           = azurerm_subnet.data.id
  tags                = local.tags

  private_service_connection {
    name                           = "psc-queue"
    private_connection_resource_id = azurerm_storage_account.main.id
    subresource_names              = ["queue"]
    is_manual_connection           = false
  }

  private_dns_zone_group {
    name                 = "default"
    private_dns_zone_ids = [azurerm_private_dns_zone.queue.id]
  }
}
