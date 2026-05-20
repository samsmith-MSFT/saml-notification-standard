<#
.SYNOPSIS
    Grants a Logic App's system-assigned managed identity the Application.ReadWrite.All
    permission on Microsoft Graph so it can read and update SAML SSO service principals.

.DESCRIPTION
    This script:
    1. Looks up the Logic App's managed identity object ID
    2. Finds the Microsoft Graph service principal in your tenant
    3. Locates the Application.ReadWrite.All app role
    4. Checks if the assignment already exists (safe to re-run)
    5. Creates the app role assignment if missing

    Prerequisites:
    - Az PowerShell module (Install-Module Az)
    - Microsoft.Graph PowerShell module (Install-Module Microsoft.Graph)
    - You must be a Global Administrator or Privileged Role Administrator
    - The Logic App must already have its system-assigned managed identity enabled

.PARAMETER LogicAppName
    Name of the Logic App resource in Azure.

.PARAMETER ResourceGroupName
    Resource group containing the Logic App.

.PARAMETER SubscriptionId
    (Optional) Azure subscription ID. If omitted, uses the current Az context.

.EXAMPLE
    .\Grant-LogicAppGraphPermissions.ps1 -LogicAppName "la-saml-notification" -ResourceGroupName "rg-automation"

.EXAMPLE
    .\Grant-LogicAppGraphPermissions.ps1 -LogicAppName "la-saml-notification" -ResourceGroupName "rg-automation" -SubscriptionId "00000000-0000-0000-0000-000000000000"
#>

param(
    [Parameter(Mandatory = $true)]
    [string]$LogicAppName,

    [Parameter(Mandatory = $true)]
    [string]$ResourceGroupName,

    [Parameter(Mandatory = $false)]
    [string]$SubscriptionId
)

$ErrorActionPreference = "Stop"

# -------------------------------------------------------------------
# 1. Connect to Azure (skip if already connected)
# -------------------------------------------------------------------
$azContext = Get-AzContext -ErrorAction SilentlyContinue
if (-not $azContext) {
    Write-Host "Connecting to Azure..."
    Connect-AzAccount
}

if ($SubscriptionId) {
    Set-AzContext -SubscriptionId $SubscriptionId | Out-Null
    Write-Host "Using subscription: $SubscriptionId"
}

# -------------------------------------------------------------------
# 2. Get the Logic App's managed identity principal ID
# -------------------------------------------------------------------
Write-Host "Looking up Standard Logic App '$LogicAppName' in resource group '$ResourceGroupName'..."

# Standard Logic Apps are deployed as Microsoft.Web/sites with kind 'workflowapp'
$logicApp = Get-AzResource `
    -ResourceGroupName $ResourceGroupName `
    -ResourceName $LogicAppName `
    -ResourceType "Microsoft.Web/sites" `
    -ErrorAction SilentlyContinue

if (-not $logicApp) {
    # Fall back to Consumption Logic Apps in case the resource name was reused
    $logicApp = Get-AzResource `
        -ResourceGroupName $ResourceGroupName `
        -ResourceName $LogicAppName `
        -ResourceType "Microsoft.Logic/workflows" `
        -ErrorAction Stop
}

if (-not $logicApp.Identity -or -not $logicApp.Identity.PrincipalId) {
    Write-Error @"
Logic App '$LogicAppName' does not have a system-assigned managed identity enabled.

To enable it on a Standard Logic App:
  1. Open the Logic App in the Azure Portal
  2. Go to Settings > Identity
  3. On the 'System assigned' tab, set Status to 'On'
  4. Click Save
  5. Re-run this script
"@
    exit 1
}

$principalId = $logicApp.Identity.PrincipalId
Write-Host "  Managed identity principal ID: $principalId"

# -------------------------------------------------------------------
# 3. Connect to Microsoft Graph
# -------------------------------------------------------------------
Write-Host "Connecting to Microsoft Graph (admin consent may be required)..."
Connect-MgGraph -Scopes "AppRoleAssignment.ReadWrite.All", "Application.Read.All" -NoWelcome

# -------------------------------------------------------------------
# 4. Find the Microsoft Graph service principal
# -------------------------------------------------------------------
$graphAppId = "00000003-0000-0000-c000-000000000000"
$graphSpn = Get-MgServicePrincipal -Filter "appId eq '$graphAppId'"

if (-not $graphSpn) {
    Write-Error "Could not find the Microsoft Graph service principal in your tenant."
    exit 1
}

Write-Host "  Microsoft Graph SP object ID: $($graphSpn.Id)"

# -------------------------------------------------------------------
# 5. Find the Application.ReadWrite.All app role
# -------------------------------------------------------------------
$appRole = $graphSpn.AppRoles | Where-Object {
    $_.Value -eq "Application.ReadWrite.All" -and
    $_.AllowedMemberTypes -contains "Application"
}

if (-not $appRole) {
    Write-Error "Could not find the 'Application.ReadWrite.All' app role on the Microsoft Graph service principal."
    exit 1
}

$appRoleId = $appRole.Id
Write-Host "  Application.ReadWrite.All role ID: $appRoleId"

# -------------------------------------------------------------------
# 6. Check if already assigned
# -------------------------------------------------------------------
$existingAssignments = Get-MgServicePrincipalAppRoleAssignment -ServicePrincipalId $principalId

$alreadyAssigned = $existingAssignments | Where-Object {
    $_.AppRoleId -eq $appRoleId -and $_.ResourceId -eq $graphSpn.Id
}

if ($alreadyAssigned) {
    Write-Host ""
    Write-Host "Application.ReadWrite.All is ALREADY assigned to this managed identity. No changes made." -ForegroundColor Green
    exit 0
}

# -------------------------------------------------------------------
# 7. Create the app role assignment
# -------------------------------------------------------------------
Write-Host "Granting Application.ReadWrite.All to the Logic App managed identity..."

$params = @{
    PrincipalId = $principalId
    ResourceId  = $graphSpn.Id
    AppRoleId   = $appRoleId
}

New-MgServicePrincipalAppRoleAssignment -ServicePrincipalId $principalId -BodyParameter $params | Out-Null

Write-Host ""
Write-Host "SUCCESS: Application.ReadWrite.All granted to Logic App '$LogicAppName'." -ForegroundColor Green
Write-Host ""
Write-Host "To verify in the portal:" -ForegroundColor Cyan
Write-Host "  1. Go to Entra ID > Enterprise applications"
Write-Host "  2. Change filter to 'Managed Identities'"
Write-Host "  3. Find '$LogicAppName'"
Write-Host "  4. Go to Permissions — you should see Application.ReadWrite.All"
