variable "project" {
  description = "Project name, used in resource names and the project tag."
  type        = string
}

variable "environment" {
  description = "Environment name, used in resource names and the environment tag."
  type        = string

  validation {
    condition     = contains(["dev", "prod"], var.environment)
    error_message = "environment must be dev or prod."
  }
}

variable "owner" {
  description = "Person responsible for the resources (owner tag)."
  type        = string
}

variable "location" {
  description = "Azure region. Azure for Students only allows a few regions."
  type        = string
}

variable "github_repository" {
  description = "App repository (owner/name) whose GitHub Actions may deploy, through OIDC."
  type        = string
}

variable "github_ids" {
  description = "Numeric IDs of the repository owner and of the app repository (gh api repos/OWNER/NAME)."
  type = object({
    owner      = number
    repository = number
  })
}

variable "program_start" {
  description = "Date of week 1, day 1 of the training program (app setting PROGRAM_START)."
  type        = string
}

variable "bodyweight_kg" {
  description = "Bodyweight added to the load of bodyweight exercises (app setting BODYWEIGHT_KG)."
  type        = number
}

variable "sync_schedule" {
  description = "Cron expression (UTC) of the scheduled sync job."
  type        = string
  default     = "*/15 * * * *"
}

variable "monthly_budget" {
  description = "Monthly budget of the resource group, in the subscription's currency."
  type        = number
  default     = 15
}

variable "alert_email" {
  description = "Email address that receives alerts. Personal data: pass it with TF_VAR_alert_email, never commit it."
  type        = string
  default     = null
}

variable "operator_ip" {
  description = "Public IP allowed to reach Key Vault while setting secrets. Leave null to keep Key Vault private."
  type        = string
  default     = null
}
