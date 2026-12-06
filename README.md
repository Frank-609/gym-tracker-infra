# Gym Tracker: infrastructure

Terraform code for the Azure resources that run
[gym-tracker-app](https://github.com/Frank-609/gym-tracker-app), a progressive-overload
gym tracker. The app has a website (the web app) and a background program (the worker)
that reads a Google Sheet every 15 minutes. Both are built from one Docker image.

Every Azure resource is created by this code. The only manual step is the storage account
that holds the Terraform state (see "Deploy from scratch").

The website is at https://app-gym-tracker-prod-uor6.azurewebsites.net.

The Azure resources will be destroyed on 9 December 2026 to stay under our spending limit. After
that day the website no longer answers, and the steps below create everything again.

The full report is in [docs/report.pdf](docs/report.pdf), with its Word version and the draw.io
diagrams next to it. Every command run against Azure outside Terraform is listed, with its
reason, in [docs/operations-log.md](docs/operations-log.md).

## What gets created

Everything lives in the resource group `rg-gym-tracker-prod`, in Belgium Central.

| File | Resources |
|---|---|
| `network.tf` | VNet `10.20.0.0/16` with the subnets `snet-app`, `snet-worker` and `snet-data`, one NSG per subnet, service endpoints, a private DNS zone |
| `storage.tf` | Storage account (LRS) with 2 blob containers, 2 queues and 1 table, a lifecycle rule, a firewall, a private endpoint for the queue |
| `security.tf` | Managed identities, Key Vault, role assignments, Azure Policy assignments |
| `compute.tf` | Container registry, App Service plan and web app, Container Apps environment with two worker jobs |
| `monitoring.tf` | Log Analytics, Application Insights, a web test, alerts, budget, portal dashboard |
| `main.tf` | Names, tags, resource group |
| `variables.tf`, `outputs.tf` | Inputs and outputs |
| `environments/prod.tfvars` | Settings of the prod environment (no secrets) |
| `environments/prod.backend.hcl` | Where the state is stored |
| `scripts/bootstrap-state.sh` | Creates the state storage account (run once) |

## Rules followed

- **Tags:** every resource has `owner`, `project` and `environment`. An Azure Policy adds
  them to resources that Azure creates by itself.
- **No secrets in the repository.** The Google Sheet link and the admin token live in Key
  Vault. Terraform never sees them. The apps reach Storage and Key Vault with managed
  identities, and storage account keys are turned off.
- **Closed data.** Storage and Key Vault refuse every request that does not come from the
  two subnets. Only the website is public.

## Deploy from scratch

You need the Azure CLI, logged in with `az login`. You also need Terraform 1.9 or newer
and Docker.

1. Create the state storage account. This writes `environments/prod.backend.hcl`.

   ```bash
   ./scripts/bootstrap-state.sh
   ```

2. Create the container registry first, then push a first image to it, so the web app and
   the jobs find an image when they start.

   ```bash
   terraform init -backend-config=environments/prod.backend.hcl
   terraform apply -var-file=environments/prod.tfvars -target=azurerm_container_registry.main
   az acr login --name <acr_name>
   docker buildx build --platform linux/amd64 -t <acr_name>.azurecr.io/gym-tracker:bootstrap --push ../gym-tracker-app
   ```

3. Create everything else. The alert email is personal data, so it is passed as an
   environment variable and never written in a file.

   ```bash
   export TF_VAR_alert_email='you@example.com'
   terraform apply -var-file=environments/prod.tfvars
   ```

4. Set the two secrets. Key Vault only accepts the two subnets, so let your own IP address
   in for a moment, set the secrets, then close it again.

   ```bash
   terraform apply -var-file=environments/prod.tfvars -var operator_ip=$(curl -s https://api.ipify.org)
   az keyvault secret set --vault-name <key_vault_name> --name sheet-url --value '<published .xlsx link>'
   az keyvault secret set --vault-name <key_vault_name> --name admin-token --value "$(openssl rand -hex 16)"
   terraform apply -var-file=environments/prod.tfvars
   ```

5. Copy the values of `terraform output github_variables` into the app repository's
   variables (Settings, then Secrets and variables, then Actions, then Variables). From now
   on every merge to `main` in the app repository builds and deploys a new image.

## Destroy

```bash
terraform destroy -var-file=environments/prod.tfvars
az lock delete --name keep-terraform-state --resource-group rg-gym-tracker-tfstate \
  --resource-name <state account> --resource-type Microsoft.Storage/storageAccounts
az group delete --name rg-gym-tracker-tfstate
```

The state storage account has a delete lock, so it has to be removed on purpose first.

## Branches and CI

`main` is protected. Changes go through a pull request, and the "Terraform fmt and validate"
check must pass before merging. Terraform is applied from a workstation by the project owner.
