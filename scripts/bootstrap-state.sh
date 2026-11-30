#!/usr/bin/env bash
# One-time bootstrap of the Terraform remote state.
#
# Terraform cannot store its state in a storage account that it creates itself, so this
# account is the only resource made outside Terraform. Run it once, logged in with `az login`.
# It writes environments/prod.backend.hcl, which `terraform init` reads.
#
# State locking: the azurerm backend takes a lease on the state blob during every operation.
# Protection: blob versioning and 7-day soft delete, so an old state can be restored.
# Access: shared keys are disabled; Terraform signs in with Entra ID (use_azuread_auth).
set -euo pipefail

LOCATION="${LOCATION:-belgiumcentral}"
RG="rg-gym-tracker-tfstate"
SA="${SA:-sttfgymtracker$(openssl rand -hex 3)}"
TAGS=(owner="Francisco El Halabi" project=gym-tracker environment=prod)
cd "$(dirname "$0")/.."

# Services the project uses that a new Azure for Students subscription has not turned on yet.
# Registering a resource provider is free and only has to happen once per subscription.
for namespace in Microsoft.App Microsoft.KeyVault Microsoft.ManagedIdentity Microsoft.PolicyInsights; do
  az provider register --namespace "$namespace" --wait
done

az group create --name "$RG" --location "$LOCATION" --tags "${TAGS[@]}" --output none

az storage account create --name "$SA" --resource-group "$RG" --location "$LOCATION" \
  --sku Standard_LRS --kind StorageV2 --min-tls-version TLS1_2 --https-only true \
  --allow-blob-public-access false --allow-shared-key-access false \
  --tags "${TAGS[@]}" --output none

az storage account blob-service-properties update --account-name "$SA" --resource-group "$RG" \
  --enable-versioning true \
  --enable-delete-retention true --delete-retention-days 7 \
  --enable-container-delete-retention true --container-delete-retention-days 7 --output none

# Created through Azure Resource Manager, so no data-plane access is needed yet
az storage container-rm create --name tfstate --storage-account "$SA" --resource-group "$RG" --output none

# Whoever runs Terraform needs to read and write the state blob
az role assignment create --assignee "$(az ad signed-in-user show --query id -o tsv)" \
  --role "Storage Blob Data Contributor" \
  --scope "$(az storage account show --name "$SA" --resource-group "$RG" --query id -o tsv)" --output none

# Losing this account would mean losing track of every resource Terraform manages,
# so Azure refuses to delete it until the lock is removed on purpose.
az lock create --name keep-terraform-state --lock-type CanNotDelete \
  --resource-group "$RG" --resource-name "$SA" --resource-type Microsoft.Storage/storageAccounts \
  --notes "Holds the Terraform state" --output none

cat > environments/prod.backend.hcl <<EOF
resource_group_name  = "$RG"
storage_account_name = "$SA"
container_name       = "tfstate"
key                  = "prod.tfstate"
use_azuread_auth     = true
EOF
echo "State storage ready: $SA (environments/prod.backend.hcl written)"
