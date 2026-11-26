# Gym Tracker – infrastructure

Terraform code for the Azure resources that run
[gym-tracker-app](https://github.com/Frank-609/gym-tracker-app), a progressive-overload
gym tracker: a web app and a sync worker built from one Docker image.

Every Azure resource is created by this code. The only manual step is the one-time
bootstrap of the storage account that holds the Terraform state.

## Layout

| Path | Contents |
|---|---|
| `versions.tf` | Terraform and provider versions, remote-state backend |
| `variables.tf` | Input variables (project, environment, owner, region) |
| `main.tf` | Naming, mandatory tags, resource group |
| `outputs.tf` | Values the app repository's CD workflow needs |
| `environments/prod.tfvars` | Non-secret settings for the prod environment |
| `.github/workflows/terraform.yml` | CI: `terraform fmt` and `terraform validate` on every pull request |

Each domain gets its own file as it is added: `network.tf`, `storage.tf`, `compute.tf`,
`security.tf`, `monitoring.tf`.

## Conventions

- **Tags:** every resource carries `owner`, `project` and `environment`.
- **Names:** `<type>-gym-tracker-prod`, for example `rg-gym-tracker-prod`.
- **No secrets** in the code or in `*.tfvars`: secrets live in Key Vault, and storage
  is reached with managed identities and Entra ID instead of account keys.

## Branches

`main` is protected: changes go through a pull request, and the CI check must pass
before merging.
