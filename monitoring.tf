# Logs, traces, alerts, budget and dashboard.
#   Log Analytics          logs of the web app, the Container Apps environment and Key Vault
#   Application Insights   requests, exceptions and logs sent by the app (OpenTelemetry)
#   Alerts                 site unreachable, server errors, slow responses, failed syncs,
#                          data not refreshed (all metric alerts), budget

resource "azurerm_log_analytics_workspace" "main" {
  name                = "log-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
  daily_quota_gb      = 1 # cost guard
  tags                = local.tags
}

resource "azurerm_application_insights" "main" {
  name                = "appi-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  workspace_id        = azurerm_log_analytics_workspace.main.id
  application_type    = "web"
  tags                = local.tags
}

# ------------------------------------------------------------------ Diagnostic settings

resource "azurerm_monitor_diagnostic_setting" "webapp" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_linux_web_app.main.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  enabled_log { category = "AppServiceHTTPLogs" }
  enabled_log { category = "AppServiceConsoleLogs" }
  enabled_log { category = "AppServicePlatformLogs" }
  enabled_metric { category = "AllMetrics" }
}

resource "azurerm_monitor_diagnostic_setting" "vault" {
  name                       = "to-log-analytics"
  target_resource_id         = azurerm_key_vault.main.id
  log_analytics_workspace_id = azurerm_log_analytics_workspace.main.id

  enabled_log { category = "AuditEvent" } # who read which secret, and when
}

# ------------------------------------------------------------------ Alerts

resource "azurerm_monitor_action_group" "main" {
  name                = "ag-${local.name}"
  resource_group_name = azurerm_resource_group.main.name
  short_name          = "gymtracker"
  tags                = local.tags

  dynamic "email_receiver" {
    for_each = var.alert_email == null ? [] : [var.alert_email]
    content {
      name                    = "owner"
      email_address           = email_receiver.value
      use_common_alert_schema = true
    }
  }
}

# Availability: Azure calls /health every 5 minutes from 5 European locations
resource "azurerm_application_insights_standard_web_test" "health" {
  name                    = "webtest-${local.name}-health"
  location                = azurerm_resource_group.main.location
  resource_group_name     = azurerm_resource_group.main.name
  application_insights_id = azurerm_application_insights.main.id
  frequency               = 300
  timeout                 = 30
  retry_enabled           = true
  geo_locations           = ["emea-nl-ams-azr", "emea-gb-db3-azr", "emea-fr-pra-edge", "emea-ch-zrh-edge", "emea-se-sto-edge"]
  tags                    = local.tags

  request {
    url = "https://${azurerm_linux_web_app.main.default_hostname}/health"
  }

  validation_rules {
    expected_status_code        = 200
    ssl_check_enabled           = true
    ssl_cert_remaining_lifetime = 7
  }
}

resource "azurerm_monitor_metric_alert" "availability" {
  name                = "alert-${local.name}-availability"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_application_insights_standard_web_test.health.id, azurerm_application_insights.main.id]
  description         = "The website does not answer from at least 2 of the 5 test locations."
  severity            = 1
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = local.tags

  application_insights_web_test_location_availability_criteria {
    web_test_id           = azurerm_application_insights_standard_web_test.health.id
    component_id          = azurerm_application_insights.main.id
    failed_location_count = 2
  }

  action {
    action_group_id = azurerm_monitor_action_group.main.id
  }
}

resource "azurerm_monitor_metric_alert" "http_5xx" {
  name                = "alert-${local.name}-http-5xx"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_linux_web_app.main.id]
  description         = "More than 5 server errors (HTTP 5xx) in 5 minutes."
  severity            = 2
  frequency           = "PT1M"
  window_size         = "PT5M"
  tags                = local.tags

  criteria {
    metric_namespace = "Microsoft.Web/sites"
    metric_name      = "Http5xx"
    aggregation      = "Total"
    operator         = "GreaterThan"
    threshold        = 5
  }

  action {
    action_group_id = azurerm_monitor_action_group.main.id
  }
}

resource "azurerm_monitor_metric_alert" "latency" {
  name                = "alert-${local.name}-slow-responses"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_linux_web_app.main.id]
  description         = "Average response time above 2 seconds over 15 minutes."
  severity            = 3
  frequency           = "PT5M"
  window_size         = "PT15M"
  tags                = local.tags

  criteria {
    metric_namespace = "Microsoft.Web/sites"
    metric_name      = "HttpResponseTime"
    aggregation      = "Average"
    operator         = "GreaterThan"
    threshold        = 2
  }

  action {
    action_group_id = azurerm_monitor_action_group.main.id
  }
}

# Failed syncs: the worker logs every failure as an exception, under the role name "overload-worker".
# (Log query alerts are not offered in Belgium Central, so this uses the Application Insights metric.)
resource "azurerm_monitor_metric_alert" "sync_failures" {
  name                = "alert-${local.name}-sync-failures"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_application_insights.main.id]
  description         = "The worker reported an exception: a sync failed."
  severity            = 2
  frequency           = "PT5M"
  window_size         = "PT15M"
  tags                = local.tags

  criteria {
    metric_namespace = "microsoft.insights/components"
    metric_name      = "exceptions/count"
    aggregation      = "Count"
    operator         = "GreaterThan"
    threshold        = 0

    dimension {
      name     = "cloud/roleName"
      operator = "Include"
      values   = ["overload-worker"]
    }
  }

  action {
    action_group_id = azurerm_monitor_action_group.main.id
  }
}

# Stale data: /health/data answers 503 when the last successful sync is over an hour old
resource "azurerm_application_insights_standard_web_test" "data" {
  name                    = "webtest-${local.name}-data"
  location                = azurerm_resource_group.main.location
  resource_group_name     = azurerm_resource_group.main.name
  application_insights_id = azurerm_application_insights.main.id
  frequency               = 900
  timeout                 = 30
  retry_enabled           = true
  geo_locations           = ["emea-nl-ams-azr", "emea-gb-db3-azr", "emea-fr-pra-edge"]
  tags                    = local.tags

  request {
    url = "https://${azurerm_linux_web_app.main.default_hostname}/health/data"
  }

  validation_rules {
    expected_status_code = 200
  }
}

resource "azurerm_monitor_metric_alert" "stale_data" {
  name                = "alert-${local.name}-stale-data"
  resource_group_name = azurerm_resource_group.main.name
  scopes              = [azurerm_application_insights_standard_web_test.data.id, azurerm_application_insights.main.id]
  description         = "No successful sync in the last hour: the dashboard shows old data."
  severity            = 3
  frequency           = "PT5M"
  window_size         = "PT15M"
  tags                = local.tags

  application_insights_web_test_location_availability_criteria {
    web_test_id           = azurerm_application_insights_standard_web_test.data.id
    component_id          = azurerm_application_insights.main.id
    failed_location_count = 2
  }

  action {
    action_group_id = azurerm_monitor_action_group.main.id
  }
}

resource "azurerm_consumption_budget_resource_group" "main" {
  name              = "budget-${local.name}"
  resource_group_id = azurerm_resource_group.main.id
  amount            = var.monthly_budget
  time_grain        = "Monthly"

  time_period {
    start_date = "2026-11-01T00:00:00Z"
  }

  notification {
    enabled        = true
    threshold      = 80
    operator       = "GreaterThanOrEqualTo"
    threshold_type = "Actual"
    contact_groups = [azurerm_monitor_action_group.main.id]
    contact_roles  = ["Owner"]
  }

  notification {
    enabled        = true
    threshold      = 100
    operator       = "GreaterThanOrEqualTo"
    threshold_type = "Forecasted"
    contact_groups = [azurerm_monitor_action_group.main.id]
    contact_roles  = ["Owner"]
  }

  lifecycle {
    ignore_changes = [time_period] # the start date cannot move once the budget exists
  }
}

# ------------------------------------------------------------------ Dashboard

locals {
  web_metric_chart = {
    for name, m in {
      requests = { metric = "Requests", aggregation = 1, title = "Requests" } # 1 = sum
      errors   = { metric = "Http5xx", aggregation = 1, title = "Server errors (HTTP 5xx)" }
      latency  = { metric = "HttpResponseTime", aggregation = 4, title = "Response time (s)" } # 4 = average
      } : name => {
      metrics = [{
        resourceMetadata    = { id = azurerm_linux_web_app.main.id }
        name                = m.metric
        aggregationType     = m.aggregation
        namespace           = "microsoft.web/sites"
        metricVisualization = { displayName = m.title }
      }]
      title         = m.title
      titleKind     = 2
      visualization = { chartType = 2 }
      timespan      = { relative = { duration = 86400000 }, showUTCTime = false, grain = 1 }
    }
  }

  chart_part = { for name, chart in local.web_metric_chart : name => {
    metadata = {
      type     = "Extension/HubsExtension/PartType/MonitorChartPart"
      inputs   = [{ name = "options", isOptional = true }, { name = "sharedTimeRange", isOptional = true }]
      settings = { content = { options = { chart = chart } } }
    }
  } }
}

resource "azurerm_portal_dashboard" "main" {
  name                = "dash-${local.name}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = merge(local.tags, { "hidden-title" = "Gym Tracker (prod)" })

  dashboard_properties = jsonencode({
    lenses = {
      "0" = {
        order = 0
        parts = {
          "0" = {
            position = { x = 0, y = 0, colSpan = 6, rowSpan = 4 }
            metadata = {
              type   = "Extension/HubsExtension/PartType/MarkdownPart"
              inputs = []
              settings = { content = { settings = {
                title    = "Gym Tracker"
                subtitle = "prod, ${var.location}"
                content  = "**Website:** https://${azurerm_linux_web_app.main.default_hostname}\n\nThe worker syncs the Google Sheet every 15 minutes. Alerts go to the action group ${azurerm_monitor_action_group.main.name}."
              } } }
            }
          }
          "1" = merge(local.chart_part.requests, { position = { x = 6, y = 0, colSpan = 6, rowSpan = 4 } })
          "2" = merge(local.chart_part.errors, { position = { x = 0, y = 4, colSpan = 6, rowSpan = 4 } })
          "3" = merge(local.chart_part.latency, { position = { x = 6, y = 4, colSpan = 6, rowSpan = 4 } })
          "4" = {
            position = { x = 0, y = 8, colSpan = 12, rowSpan = 4 }
            metadata = {
              type   = "Extension/HubsExtension/PartType/MonitorChartPart"
              inputs = [{ name = "options", isOptional = true }, { name = "sharedTimeRange", isOptional = true }]
              settings = { content = { options = { chart = {
                metrics = [{
                  resourceMetadata    = { id = azurerm_application_insights.main.id }
                  name                = "availabilityResults/availabilityPercentage"
                  aggregationType     = 4
                  namespace           = "microsoft.insights/components"
                  metricVisualization = { displayName = "Availability (%)" }
                }]
                title         = "Availability of /health (%)"
                titleKind     = 2
                visualization = { chartType = 2 }
                timespan      = { relative = { duration = 86400000 }, showUTCTime = false, grain = 1 }
              } } } }
            }
          }
        }
      }
    }
    metadata = {
      model = {
        timeRange = {
          type  = "MsPortalFx.Composition.Configuration.ValueTypes.TimeRange"
          value = { relative = { duration = 24, timeUnit = 1 } }
        }
      }
    }
  })
}
