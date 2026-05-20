# SAML SSO Notification Email Updater (Standard Logic App)

A Standard Logic App that automatically adds a distribution list email to the `notificationEmailAddresses` field on all SAML SSO enterprise applications in your Microsoft Entra tenant via Microsoft Graph API.

- Adds only — never removes existing notification email addresses
- Skips apps that already have the distribution list
- Handles pagination for tenants with many SAML apps
- Authenticates securely via system-assigned managed identity (no secrets)

> Consumption-plan variant: [samsmith-MSFT/saml-notification](https://github.com/samsmith-MSFT/saml-notification)

## Files

| File | Purpose |
|------|---------|
| `saml-notification/workflow.json` | Standard Logic App workflow definition (one folder per workflow) |
| `host.json` | Functions host configuration / workflow extension bundle |
| `parameters.json` | App-level workflow parameters (set your `distroEmail` here) |
| `connections.json` | Managed/service-provider connection definitions (empty — only HTTP + MI is used) |
| `Grant-LogicAppGraphPermissions.ps1` | PowerShell script to grant the Logic App's managed identity Graph API permissions |

## Prerequisites

- An Azure subscription with permission to create Logic Apps
- **Global Administrator** or **Privileged Role Administrator** role in Microsoft Entra ID (required to grant the Graph API permission)
- PowerShell with the following modules:
  - [Az](https://learn.microsoft.com/en-us/powershell/azure/install-azure-powershell) (`Install-Module Az`)
  - [Microsoft.Graph](https://learn.microsoft.com/en-us/powershell/microsoftgraph/installation) (`Install-Module Microsoft.Graph`)

## Setup Instructions

### Step 1: Create the Standard Logic App

1. Go to the [Azure Portal](https://portal.azure.com)
2. Search for **Logic Apps** and click **Add**
3. Select **Standard** plan type
4. Fill in subscription, resource group, and a name (e.g. `la-saml-notification`)
5. Choose a **Workflow Standard** plan (WS1 is fine for this workload) and a storage account
6. Click **Review + create**, then **Create**

> Standard Logic Apps run on the Azure Functions runtime, so each Logic App resource is an App Service (`Microsoft.Web/sites`) that can host one or more workflows.

### Step 2: Enable Managed Identity

1. Open the Logic App you just created
2. Go to **Settings → Identity**
3. On the **System assigned** tab, set Status to **On**
4. Click **Save** and confirm

### Step 3: Grant Graph API Permissions

Run the PowerShell script to give the managed identity the `Application.ReadWrite.All` permission on Microsoft Graph.

```powershell
# Install modules if you haven't already
Install-Module Az -Scope CurrentUser -Force
Install-Module Microsoft.Graph -Scope CurrentUser -Force

# Run the script
.\Grant-LogicAppGraphPermissions.ps1 `
    -LogicAppName "la-saml-notification" `
    -ResourceGroupName "rg-your-resource-group"

# Optionally specify a subscription
.\Grant-LogicAppGraphPermissions.ps1 `
    -LogicAppName "la-saml-notification" `
    -ResourceGroupName "rg-your-resource-group" `
    -SubscriptionId "00000000-0000-0000-0000-000000000000"
```

A browser sign-in prompt will appear — sign in with an account that has **Global Administrator** or **Privileged Role Administrator** rights.

**To verify the permission was granted:**
1. In the Azure Portal, go to **Microsoft Entra ID → Enterprise applications**
2. Change the **Application type** filter to **Managed Identities**
3. Find your Logic App name
4. Go to **Permissions** — you should see `Application.ReadWrite.All` under Microsoft Graph

### Step 4: Deploy the Workflow

In a Standard Logic App, the workflow definition lives **inside the app** (similar to an Azure Functions deployment) — not pasted into Code View like Consumption. Pick one of these options:

**Option A — VS Code (recommended)**

1. Install the [Azure Logic Apps (Standard)](https://marketplace.visualstudio.com/items?itemName=ms-azuretools.vscode-azurelogicapps) extension
2. Open this repo folder in VS Code (it already has `host.json`, `parameters.json`, `connections.json`, and `saml-notification/workflow.json`)
3. Right-click the project → **Deploy to Logic App...** → pick your Standard Logic App
4. Confirm overwrite

**Option B — Zip Deploy (CLI)**

```powershell
Compress-Archive -Path host.json,parameters.json,connections.json,saml-notification -DestinationPath app.zip -Force
az logicapp deployment source config-zip `
    --resource-group rg-your-resource-group `
    --name la-saml-notification `
    --src app.zip
```

**Option C — Portal code view**

1. Open your Logic App → **Workflows** → **+ Add** → create a Stateful workflow named `saml-notification`
2. Open the new workflow → **Code view**
3. Paste the contents of `saml-notification/workflow.json` and Save
4. Open **Parameters** (top-level on the Logic App, not the workflow) and ensure a `distroEmail` parameter exists with your address — these come from `parameters.json`

### Step 5: Set Your Distribution List Email

Edit `parameters.json` and change `"your-distro@yourdomain.com"` to your actual distribution list address before deploying. If the app is already deployed, you can also set this in the portal under **Logic App → Parameters**.

### Step 6: Test

1. Open the `saml-notification` workflow → **Overview** → **Run** (or wait for the recurrence)
2. Go to **Run history** to see the execution
3. Click into the run to inspect each step:
   - **HTTP - Get SAML Apps Page** should return your SAML SSO enterprise apps
   - **Condition - Distro Not Present** should evaluate to `true` for apps missing the distro
   - **HTTP - Patch Service Principal** should show `204 No Content` (success)
4. Spot-check an app: go to **Microsoft Entra ID → Enterprise applications → [your SAML app] → Single sign-on** and confirm the distribution list appears in **Notification Email Addresses**

## How It Works

```
Recurrence Trigger (daily)
    │
    ▼
GET /v1.0/servicePrincipals
    ?$filter=preferredSingleSignOnMode eq 'saml'
    &$select=id,displayName,notificationEmailAddresses
    &$count=true&$top=999
    Header: ConsistencyLevel: eventual
    Auth: Managed Identity
    │
    ▼
For Each service principal:
    │
    ├─ notificationEmailAddresses already contains distro?
    │   └─ YES → skip
    │
    └─ NO → PATCH /v1.0/servicePrincipals/{id}
             Body: { "notificationEmailAddresses": [existing... + distro] }
             Auth: Managed Identity
    │
    ▼
Follow @odata.nextLink for next page (if any)
```

Key details:
- **Graph PATCH replaces the entire array**, so the workflow reads the current values first, merges the new address in using `union()`, then writes the full array back
- Uses `ConsistencyLevel: eventual` header and `$count=true` because filtering by `preferredSingleSignOnMode` requires advanced query capabilities
- For Each loop runs serially (concurrency = 1) to avoid Graph API throttling
- HTTP actions include exponential retry policy to handle transient 429/5xx errors

## Changing the Schedule

The default trigger runs once per day at midnight UTC. To change it:

1. Open the Logic App designer
2. Click the **Recurrence** trigger
3. Adjust the **Interval** and **Frequency** (e.g. `1` / `Week`)
4. Optionally set **At these hours** and **At these minutes** for a specific time
5. Save

## Permissions Explained

| Permission | Scope | Why |
|------------|-------|-----|
| `Application.ReadWrite.All` | Microsoft Graph (Application) | Read service principal properties (`preferredSingleSignOnMode`, `notificationEmailAddresses`) and write back the updated `notificationEmailAddresses` array |

This is the least-privilege **application-level** permission that covers both read and write on service principals. `Application.ReadWrite.OwnedBy` would only work for apps the managed identity owns, which won't include your SAML SSO enterprise apps.

## Troubleshooting

| Symptom | Cause | Fix |
|---------|-------|-----|
| HTTP GET returns `403 Forbidden` | Missing or unapproved Graph permission | Re-run `Grant-LogicAppGraphPermissions.ps1`; verify the permission is visible in Entra |
| HTTP GET returns empty `value` array | No SAML SSO apps, or filter issue | Check you have apps with `preferredSingleSignOnMode = saml` in Entra → Enterprise apps → Single sign-on |
| HTTP PATCH returns `403` | Permission not covering write | Confirm `Application.ReadWrite.All` (not `Application.Read.All`) is assigned |
| HTTP PATCH returns `400 Bad Request` | Malformed body | Check Logic App run history → inspect the PATCH body for correct array format |
| Run never triggers | Recurrence disabled or Logic App disabled | Ensure the Logic App status is **Enabled** in Overview |
