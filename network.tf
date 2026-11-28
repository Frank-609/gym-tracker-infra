# One VNet, three subnets:
#   snet-app     10.20.1.0/24  outbound traffic of the web app (App Service VNet integration)
#   snet-worker  10.20.2.0/24  Container Apps environment that runs the worker jobs
#   snet-data    10.20.4.0/24  private endpoint of the storage queue
# snet-app and snet-worker have service endpoints for Storage and Key Vault. The firewalls of
# Storage and Key Vault only accept traffic that comes from these two subnets: requests from
# anywhere else are refused, even with a valid identity.
# The queue also has a private endpoint, because KEDA (which starts the drain job when a
# message arrives) runs on the Container Apps platform and not inside snet-worker.
# The public entry point is the web app's HTTPS address.
#
# A private endpoint costs about 0.22 EUR a day, so only the queue has one. Service endpoints
# are free.

locals {
  address_space = "10.20.0.0/16"
  subnets = {
    app    = "10.20.1.0/24"
    worker = "10.20.2.0/24"
    data   = "10.20.4.0/24"
  }
  service_endpoints = ["Microsoft.Storage", "Microsoft.KeyVault"]
}

resource "azurerm_virtual_network" "main" {
  name                = "vnet-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  address_space       = [local.address_space]
  tags                = local.tags
}

resource "azurerm_subnet" "app" {
  name                 = "snet-app"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = [local.subnets.app]
  service_endpoints    = local.service_endpoints

  delegation {
    name = "app-service"
    service_delegation {
      name    = "Microsoft.Web/serverFarms"
      actions = ["Microsoft.Network/virtualNetworks/subnets/action"]
    }
  }
}

resource "azurerm_subnet" "worker" {
  name                 = "snet-worker"
  resource_group_name  = azurerm_resource_group.main.name
  virtual_network_name = azurerm_virtual_network.main.name
  address_prefixes     = [local.subnets.worker]
  service_endpoints    = local.service_endpoints

  delegation {
    name = "container-apps"
    service_delegation {
      name    = "Microsoft.App/environments"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_subnet" "data" {
  name                              = "snet-data"
  resource_group_name               = azurerm_resource_group.main.name
  virtual_network_name              = azurerm_virtual_network.main.name
  address_prefixes                  = [local.subnets.data]
  private_endpoint_network_policies = "Enabled" # without this, NSG rules are ignored for private endpoints
}

# ------------------------------------------------------------------ NSGs (least privilege)
# Regional service tags keep the rules narrow: Storage.BelgiumCentral is only the storage
# service of our region, not the whole internet.

resource "azurerm_network_security_group" "app" {
  name                = "nsg-${local.name}-app"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags

  security_rule {
    name                       = "allow-https-to-queue"
    description                = "Web app sends Sync now requests to the queue's private endpoint"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = local.subnets.app
    source_port_range          = "*"
    destination_address_prefix = local.subnets.data
    destination_port_range     = "443"
  }

  security_rule {
    name                       = "allow-https-to-storage"
    description                = "Web app reads reports and sets"
    priority                   = 110
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = local.subnets.app
    source_port_range          = "*"
    destination_address_prefix = "Storage.BelgiumCentral"
    destination_port_range     = "443"
  }

  security_rule {
    name                       = "allow-https-to-key-vault"
    description                = "Web app reads the admin token"
    priority                   = 120
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = local.subnets.app
    source_port_range          = "*"
    destination_address_prefix = "AzureKeyVault.BelgiumCentral"
    destination_port_range     = "443"
  }

  security_rule {
    name                       = "allow-https-to-monitor"
    description                = "Web app sends its logs and traces to Application Insights"
    priority                   = 130
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = local.subnets.app
    source_port_range          = "*"
    destination_address_prefix = "AzureMonitor"
    destination_port_range     = "443"
  }

  security_rule {
    name                       = "deny-other-internet-outbound"
    description                = "The web app has no reason to call anything else"
    priority                   = 4000
    direction                  = "Outbound"
    access                     = "Deny"
    protocol                   = "*"
    source_address_prefix      = "*"
    source_port_range          = "*"
    destination_address_prefix = "Internet"
    destination_port_range     = "*"
  }

  security_rule {
    name                       = "deny-inbound-from-internet"
    description                = "Nothing enters through this subnet; users reach the app on its HTTPS address"
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_address_prefix      = "Internet"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "*"
  }
}

resource "azurerm_network_security_group" "worker" {
  name                = "nsg-${local.name}-worker"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags

  security_rule {
    name                       = "allow-https-to-queue"
    description                = "Worker reads and deletes queue messages through the private endpoint"
    priority                   = 100
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = local.subnets.worker
    source_port_range          = "*"
    destination_address_prefix = local.subnets.data
    destination_port_range     = "443"
  }

  security_rule {
    name                       = "allow-https-to-storage"
    description                = "Worker writes snapshots, reports and sets"
    priority                   = 110
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = local.subnets.worker
    source_port_range          = "*"
    destination_address_prefix = "Storage.BelgiumCentral"
    destination_port_range     = "443"
  }

  security_rule {
    name                       = "allow-https-to-key-vault"
    description                = "Worker reads the sheet link"
    priority                   = 120
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = local.subnets.worker
    source_port_range          = "*"
    destination_address_prefix = "AzureKeyVault.BelgiumCentral"
    destination_port_range     = "443"
  }

  security_rule {
    name                       = "allow-https-to-internet"
    description                = "Google Sheets download, container registry, Entra ID and Azure Monitor"
    priority                   = 200
    direction                  = "Outbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefix      = local.subnets.worker
    source_port_range          = "*"
    destination_address_prefix = "Internet"
    destination_port_range     = "443"
  }

  security_rule {
    name                       = "deny-other-internet-outbound"
    description                = "No plain HTTP or other ports to the internet"
    priority                   = 4000
    direction                  = "Outbound"
    access                     = "Deny"
    protocol                   = "*"
    source_address_prefix      = "*"
    source_port_range          = "*"
    destination_address_prefix = "Internet"
    destination_port_range     = "*"
  }

  security_rule {
    name                       = "deny-inbound-from-internet"
    description                = "The jobs have no ingress"
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_address_prefix      = "Internet"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "*"
  }
}

resource "azurerm_network_security_group" "data" {
  name                = "nsg-${local.name}-data"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags

  security_rule {
    name                       = "allow-https-from-app-and-worker"
    description                = "Only the two compute subnets may reach the queue's private endpoint"
    priority                   = 100
    direction                  = "Inbound"
    access                     = "Allow"
    protocol                   = "Tcp"
    source_address_prefixes    = [local.subnets.app, local.subnets.worker]
    source_port_range          = "*"
    destination_address_prefix = local.subnets.data
    destination_port_range     = "443"
  }

  security_rule {
    name                       = "deny-other-vnet-inbound"
    description                = "Overrides the default rule that allows all traffic inside the VNet"
    priority                   = 4000
    direction                  = "Inbound"
    access                     = "Deny"
    protocol                   = "*"
    source_address_prefix      = "VirtualNetwork"
    source_port_range          = "*"
    destination_address_prefix = "*"
    destination_port_range     = "*"
  }
}

resource "azurerm_subnet_network_security_group_association" "app" {
  subnet_id                 = azurerm_subnet.app.id
  network_security_group_id = azurerm_network_security_group.app.id
}

resource "azurerm_subnet_network_security_group_association" "worker" {
  subnet_id                 = azurerm_subnet.worker.id
  network_security_group_id = azurerm_network_security_group.worker.id
}

resource "azurerm_subnet_network_security_group_association" "data" {
  subnet_id                 = azurerm_subnet.data.id
  network_security_group_id = azurerm_network_security_group.data.id
}

# Inside the VNet, <account>.queue.core.windows.net resolves to the private endpoint's IP
resource "azurerm_private_dns_zone" "queue" {
  name                = "privatelink.queue.core.windows.net"
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "queue" {
  name                  = "link-queue"
  resource_group_name   = azurerm_resource_group.main.name
  private_dns_zone_name = azurerm_private_dns_zone.queue.name
  virtual_network_id    = azurerm_virtual_network.main.id
  tags                  = local.tags
}
