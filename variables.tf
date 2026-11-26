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
