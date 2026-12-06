# Operations log

The brief asks for every Azure resource to be created by code, and for any manual step to be
documented. This log lists every command we ran against Azure outside of `terraform apply`,
with the date and the reason. Read-only commands (listing, showing, querying logs) are only
mentioned when they led to a decision.

Values that are secret or personal are never written here: the Google Sheet link, the admin
token, the alert email address and our public IP address appear as `<...>`.

The Portal was never used to create or change anything.

## 27 November 2026

### 1. Sign in to Azure

```bash
az login
```

The device code sign-in (`az login --use-device-code`) is blocked by the university's
conditional access rules, so we used the normal browser sign-in.

### 2. Choose the region

Azure for Students only allows five regions: Spain Central, Norway East, Germany West Central,
Denmark East and Belgium Central. We needed one region that offers both App Service and
Container Apps, because both connect to the same VNet, and a VNet lives in one region.

First we read which regions offer each service (read-only):

```bash
az provider show --namespace Microsoft.App --query "resourceTypes[?resourceType=='jobs'].locations"
az provider show --namespace Microsoft.Web --query "resourceTypes[?resourceType=='sites'].locations"
```

Container Apps is not offered in Denmark East.

The list does not show quotas, so we then created a throw-away resource group with a B1 App
Service plan in each remaining region, and deleted it straight away:

```bash
az group create --name rg-regiontest-<region> --location <region> --tags owner=... project=gym-tracker environment=test
az appservice plan create --resource-group rg-regiontest-<region> --name plan-regiontest --sku B1 --is-linux --location <region>
az group delete --name rg-regiontest-<region> --yes --no-wait
```

| Region | Result |
|---|---|
| Germany West Central | Refused: the B1 quota of the subscription is 0 there |
| Spain Central | B1 plan created |
| Norway East | B1 plan created |
| Belgium Central | B1 plan created |

We chose Belgium Central. The other services we need (Container Registry, Key Vault,
Log Analytics, Application Insights, private endpoints, managed identities) are offered there.

### 3. Turn on the resource providers

A new Azure for Students subscription does not have every service turned on. Four were
missing:

```bash
az provider register --namespace Microsoft.App
az provider register --namespace Microsoft.KeyVault
az provider register --namespace Microsoft.ManagedIdentity
az provider register --namespace Microsoft.PolicyInsights
```

This is free and happens once per subscription. It is now part of
`scripts/bootstrap-state.sh`.

### 4. Create the Terraform state storage

```bash
./scripts/bootstrap-state.sh
```

This created the resource group `rg-gym-tracker-tfstate` and, inside it, the storage account
`sttfgymtrackerf45e9e` with the container `tfstate`. It also gave our account the role
"Storage Blob Data Contributor" on that account. It is the only part of the project made outside
Terraform, because Terraform cannot keep its state in something it has not created yet.

### 5. First image in the registry

The web app and the worker jobs need an image when they are created, and the CD pipeline
cannot push one before the registry exists. So we created the registry first and pushed one
image by hand:

```bash
terraform apply -var-file=environments/prod.tfvars -target=azurerm_container_registry.main
az acr login --name acrgymtrackerproduor6
docker buildx build --platform linux/amd64 -t acrgymtrackerproduor6.azurecr.io/gym-tracker:bootstrap --push .
```

The `--platform linux/amd64` option is needed because the laptop has an ARM processor while
Azure runs the containers on x86.

### 6. First full apply, and what went wrong

```bash
terraform apply -var-file=environments/prod.tfvars
```

Most resources were created. Three problems came up:

- **Worker jobs refused.** Azure checks that a job can pull its image when the job is created.
  The role that lets the worker identity pull from the registry was not assigned yet. Fix in
  the code: the jobs now wait for the role assignments (`depends_on`).
- **Log query alerts refused.** The resource type `microsoft.insights/scheduledqueryrules` does
  not exist in Belgium Central. Fix in the code: both alerts became metric alerts. The "stale
  data" alert now uses a web test on the new `/health/data` endpoint.
- **Table not readable by Terraform.** The `azurerm_storage_table` resource reads the table
  through the storage data plane, which is private in this project, and got "403 Forbidden".
  We created the table once through Azure Resource Manager and imported it:

  ```bash
  az rest --method put --url "https://management.azure.com/<storage account id>/tableServices/default/tables/sets?api-version=2023-05-01" --body '{}'
  terraform import azapi_resource.sets_table "<storage account id>/tableServices/default/tables/sets?api-version=2023-05-01"
  ```

  The table is now declared with the `azapi` provider, which only talks to Resource Manager.
  On a deployment from scratch Terraform creates it, so this step is not needed again.

## 28 November 2026

### 7. Second apply

The registry login from step 5 had expired (it lasts about three hours), so we logged in
again, pushed the updated image, and applied the fixed code:

```bash
az acr login --name acrgymtrackerproduor6
docker buildx build --platform linux/amd64 -t acrgymtrackerproduor6.azurecr.io/gym-tracker:bootstrap --push .
export TF_VAR_alert_email='<alert email>'
terraform apply -var-file=environments/prod.tfvars
```

Result: 24 resources added. Every later apply also sets `TF_VAR_alert_email`, otherwise
Terraform would remove the email address from the action group.

We then restarted the web app so it loaded the new image:

```bash
az webapp restart --resource-group rg-gym-tracker-prod --name app-gym-tracker-prod-uor6
```

### 8. Set the two secrets

Key Vault has no public access. To set the secrets we opened it to our own IP address for a
few minutes, then closed it again. Both changes go through Terraform:

```bash
terraform apply -var-file=environments/prod.tfvars -var operator_ip=<our public IP>
az keyvault secret set --vault-name kv-gym-tracker-prod-uor6 --name sheet-url --value '<published .xlsx link>'
az keyvault secret set --vault-name kv-gym-tracker-prod-uor6 --name admin-token --value "$(openssl rand -hex 8)"
terraform apply -var-file=environments/prod.tfvars
```

After the last apply, `az keyvault show` reports `publicNetworkAccess: Disabled`.

### 9. Remove a difference that never went away

Every `terraform plan` wanted to change the tags of the two web tests. Application Insights
adds a hidden tag to link a web test to its component, and the provider handles that tag by
itself. We removed it from our code. Since then `terraform plan` reports "No changes".

### 10. First sync and checks

We started the sync job by hand instead of waiting for the next quarter hour:

```bash
az containerapp job start --resource-group rg-gym-tracker-prod --name job-gym-tracker-prod-sync
```

Then we checked the result (read-only):

| Check | Result |
|---|---|
| `az containerapp job execution list` | The sync execution succeeded |
| `GET /health` | `{"status": "ok"}` |
| `GET /health/data` | Last sync one minute ago |
| `GET /` | Dashboard of week 7, next session week 8 day 1 |
| `GET /api/sets?week=7` | 95 sets read from Table storage |
| `POST /sync` with a wrong token | 403 |
| `POST /sync` with the right token | Message queued; KEDA started the drain job, which succeeded and refreshed the data |
| Container Apps system logs in Log Analytics | "Scaling is performed because triggers are active", then "Created 1 jobs" |
| `az resource list` on `rg-gym-tracker-prod` | All 43 resources carry the owner, project and environment tags |

### 11. Deploy the Live tab and the fixes by hand

The CD pipeline is not connected yet, so the new version of the app went out the same way as
the first image: build, push with the `bootstrap` tag, restart the web app, run one sync.

```bash
az acr login --name acrgymtrackerproduor6
docker buildx build --platform linux/amd64 -t acrgymtrackerproduor6.azurecr.io/gym-tracker:bootstrap --push .
az webapp restart --resource-group rg-gym-tracker-prod --name app-gym-tracker-prod-uor6
az containerapp job start --resource-group rg-gym-tracker-prod --name job-gym-tracker-prod-sync
```

The jobs pull the `bootstrap` tag at every run, so they use the new image from their next run.
Once the CD pipeline runs, every deployment uses an image tagged with its commit instead.

### 12. Cut the cost from about 2.50 to 0.86 EUR a day

Our project budget is 20 USD. We checked the prices with the Azure retail prices API
(`https://prices.azure.com/api/retail/prices`) and found two items we could cut without
losing a requirement of the brief:

| Item | Cost per day | Replaced by |
|---|---|---|
| Availability web test on `/health`, 5 locations every 5 minutes (0.0006 EUR per call) | 0.86 EUR | The App Service health check metric (`HealthCheckStatus`), which is free |
| Private endpoints and private DNS zones for blob, table and Key Vault | about 0.70 EUR | Service endpoints on the two compute subnets, and firewalls that only accept these subnets |

The data freshness test now runs from 1 location every 15 minutes (about 0.06 EUR a day), and
the monthly budget alert went from 30 to 15 EUR. The web app now sends all its outbound
traffic through `snet-app` (`vnet_route_all_enabled`), so Storage and Key Vault see its calls
coming from that subnet.

Two steps did not work the first time:

- Azure cannot turn a web test alert into a metric alert in place, so we recreated it:

  ```bash
  terraform apply -var-file=environments/prod.tfvars -replace=azurerm_monitor_metric_alert.availability
  ```

- After the change the website and the scheduled sync worked, but "Sync now" did nothing.
  The Container Apps system logs showed `KEDAScalerFailed` with `403 AuthorizationFailure` on
  the queue: KEDA checks the queue from the Container Apps platform, not from `snet-worker`,
  so the new storage firewall refused it. We gave the queue its own private endpoint again
  (in `snet-data`, with its private DNS zone). That one endpoint costs about 0.23 EUR a day.

### 13. Connect the CD pipeline

The CD workflow of the app repository needs a GitHub environment called `prod` and seven
repository variables (none of them is a secret). We created them with the GitHub CLI, from
`terraform output github_variables`:

```bash
gh api -X PUT repos/Frank-609/gym-tracker-app/environments/prod
gh variable set ACR_NAME --body <value> --repo Frank-609/gym-tracker-app   # same for the six others
gh workflow run cd.yml --repo Frank-609/gym-tracker-app --ref main
```

The first run failed at the Azure login with `AADSTS700213: No matching federated identity
record`. GitHub now puts the numeric IDs of the owner and of the repository in the subject of
its OIDC token (`repo:Frank-609@235042917/gym-tracker-app@1473768161:environment:prod`), so a
repository created later with the same name cannot reuse the trust. We added these IDs to
`environments/prod.tfvars`, applied, and ran the workflow again.

## 30 November 2026

### 14. Lock the state storage account

The Terraform state is the only record of which Azure resources belong to the project. If
its storage account were deleted by mistake, Terraform could no longer update or destroy
them. The account is created outside Terraform, so the lock is too (it is now part of
`scripts/bootstrap-state.sh`):

```bash
az lock create --name keep-terraform-state --lock-type CanNotDelete \
  --resource-group rg-gym-tracker-tfstate --resource-name sttfgymtrackerf45e9e \
  --resource-type Microsoft.Storage/storageAccounts --notes "Holds the Terraform state"
```

Reading and writing the state still works: the lock only blocks deletion.

## 6 December 2026

### 15. Start the sync by hand to compare the dashboard

For the report we compared the dashboard before and after week 8 was logged. We did not want to
wait for the next quarter hour, so we started the sync job by hand, several times between 17:50
and 19:30 (French time):

```bash
az containerapp job start --resource-group rg-gym-tracker-prod --name job-gym-tracker-prod-sync
```

This only runs the normal sync earlier. It changes nothing in the configuration.
