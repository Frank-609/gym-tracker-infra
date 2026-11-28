# Two compute components, one Docker image:
#   Web app (App Service, Linux B1)       always-on website: dashboard, API, "Sync now" button
#   Worker  (Container Apps jobs)          short batch runs: download the sheet, analyse, store
#     job-...-sync   every 15 minutes (schedule trigger)
#     job-...-drain  when a message lands on the sync-requests queue (event trigger, KEDA)
# The jobs scale to zero between runs, so the worker costs nothing while idle.
#
# Terraform creates the apps with the "bootstrap" image tag. After that the app repository's
# CD workflow deploys each commit, so Terraform ignores later image changes.

resource "azurerm_container_registry" "main" {
  name                   = "acr${local.compact}${local.suffix}"
  location               = azurerm_resource_group.main.location
  resource_group_name    = azurerm_resource_group.main.name
  sku                    = "Basic"
  admin_enabled          = false # pulls and pushes use Entra ID identities only
  anonymous_pull_enabled = false
  tags                   = local.tags
}

locals {
  app_settings = {
    STORAGE_BACKEND                       = "azure"
    STORAGE_ACCOUNT_NAME                  = azurerm_storage_account.main.name
    KEY_VAULT_URL                         = azurerm_key_vault.main.vault_uri
    PROGRAM_START                         = var.program_start
    BODYWEIGHT_KG                         = tostring(var.bodyweight_kg)
    APPLICATIONINSIGHTS_CONNECTION_STRING = azurerm_application_insights.main.connection_string
  }
}

# ------------------------------------------------------------------ Web app

resource "azurerm_service_plan" "main" {
  name                = "asp-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  os_type             = "Linux"
  sku_name            = "B1"
  tags                = local.tags
}

resource "azurerm_linux_web_app" "main" {
  name                      = "app-${local.name}-${local.suffix}"
  location                  = azurerm_resource_group.main.location
  resource_group_name       = azurerm_resource_group.main.name
  service_plan_id           = azurerm_service_plan.main.id
  https_only                = true
  virtual_network_subnet_id = azurerm_subnet.app.id # outbound traffic leaves through snet-app
  client_affinity_enabled   = false                 # stateless: any instance can answer

  ftp_publish_basic_authentication_enabled       = false
  webdeploy_publish_basic_authentication_enabled = false
  tags                                           = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.web.id]
  }

  site_config {
    always_on                                     = true
    vnet_route_all_enabled                        = true # so Storage and Key Vault see the call coming from snet-app
    health_check_path                             = "/health"
    health_check_eviction_time_in_min             = 2
    minimum_tls_version                           = "1.2"
    ftps_state                                    = "Disabled"
    http2_enabled                                 = true
    container_registry_use_managed_identity       = true
    container_registry_managed_identity_client_id = azurerm_user_assigned_identity.web.client_id

    application_stack {
      docker_image_name   = "${var.project}:bootstrap"
      docker_registry_url = "https://${azurerm_container_registry.main.login_server}"
    }
  }

  app_settings = merge(local.app_settings, {
    WEBSITES_ENABLE_APP_SERVICE_STORAGE = "false" # the container keeps no files; set by CD too
    WEBSITES_PORT                       = "8000"
    AZURE_CLIENT_ID                     = azurerm_user_assigned_identity.web.client_id
  })

  lifecycle {
    ignore_changes = [site_config[0].application_stack[0].docker_image_name] # owned by CD
  }
}

# ------------------------------------------------------------------ Worker

resource "azurerm_container_app_environment" "main" {
  name                               = "cae-${local.name}"
  location                           = azurerm_resource_group.main.location
  resource_group_name                = azurerm_resource_group.main.name
  infrastructure_subnet_id           = azurerm_subnet.worker.id
  infrastructure_resource_group_name = "rg-${local.name}-cae" # created and managed by Azure
  internal_load_balancer_enabled     = true                   # the jobs have no ingress
  logs_destination                   = "log-analytics"
  log_analytics_workspace_id         = azurerm_log_analytics_workspace.main.id
  tags                               = local.tags

  workload_profile {
    name                  = "Consumption"
    workload_profile_type = "Consumption"
  }

  lifecycle {
    ignore_changes = [infrastructure_resource_group_name]
  }
}

locals {
  worker_env = merge(local.app_settings, {
    AZURE_CLIENT_ID = azurerm_user_assigned_identity.worker.client_id
  })
}

resource "azurerm_container_app_job" "sync" {
  depends_on                   = [azurerm_role_assignment.main] # the worker identity must be able to pull the image
  name                         = "job-${local.name}-sync"
  location                     = azurerm_resource_group.main.location
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.main.id
  workload_profile_name        = "Consumption"
  replica_timeout_in_seconds   = 300
  replica_retry_limit          = 1
  tags                         = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.worker.id]
  }

  registry {
    server   = azurerm_container_registry.main.login_server
    identity = azurerm_user_assigned_identity.worker.id
  }

  schedule_trigger_config {
    cron_expression          = var.sync_schedule
    parallelism              = 1
    replica_completion_count = 1
  }

  template {
    container {
      name    = "worker"
      image   = local.image
      cpu     = 0.25
      memory  = "0.5Gi"
      command = ["python", "-m", "overload.worker", "sync"]

      dynamic "env" {
        for_each = local.worker_env
        content {
          name  = env.key
          value = env.value
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [template[0].container[0].image] # owned by CD
  }
}

resource "azurerm_container_app_job" "drain" {
  depends_on                   = [azurerm_role_assignment.main] # the worker identity must be able to pull the image
  name                         = "job-${local.name}-drain"
  location                     = azurerm_resource_group.main.location
  resource_group_name          = azurerm_resource_group.main.name
  container_app_environment_id = azurerm_container_app_environment.main.id
  workload_profile_name        = "Consumption"
  replica_timeout_in_seconds   = 300
  replica_retry_limit          = 1
  tags                         = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.worker.id]
  }

  registry {
    server   = azurerm_container_registry.main.login_server
    identity = azurerm_user_assigned_identity.worker.id
  }

  event_trigger_config {
    parallelism              = 1
    replica_completion_count = 1

    scale {
      min_executions              = 0
      max_executions              = 1
      polling_interval_in_seconds = 30

      rules {
        name             = "sync-requests"
        custom_rule_type = "azure-queue"
        identity_id      = azurerm_user_assigned_identity.worker.id # KEDA reads the queue length with the worker identity
        metadata = {
          accountName = azurerm_storage_account.main.name
          queueName   = "sync-requests"
          queueLength = "1"
        }
      }
    }
  }

  template {
    container {
      name    = "worker"
      image   = local.image
      cpu     = 0.25
      memory  = "0.5Gi"
      command = ["python", "-m", "overload.worker", "drain"]

      dynamic "env" {
        for_each = local.worker_env
        content {
          name  = env.key
          value = env.value
        }
      }
    }
  }

  lifecycle {
    ignore_changes = [template[0].container[0].image] # owned by CD
  }
}
