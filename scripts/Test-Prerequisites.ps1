#Requires -Version 7.4
param([Parameter(Mandatory)][string] $ProjectId)
. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Tools @('gcloud', 'terraform', 'kubectl', 'docker', 'helm', 'bq', 'python')
if (-not (Get-Command 'gke-gcloud-auth-plugin' -ErrorAction SilentlyContinue)) {
    Write-Warning 'gke-gcloud-auth-plugin not found; kubectl will use scripts\Get-GkeToken.ps1. Install it from an elevated Google Cloud SDK Shell: gcloud components install gke-gcloud-auth-plugin'
}

$accounts = @(& gcloud auth list '--filter=status:ACTIVE' '--format=value(account)')
if ($accounts.Count -ne 1 -or [string]::IsNullOrWhiteSpace($accounts[0])) {
    throw 'Exactly one authenticated gcloud account is required. Run gcloud auth login.'
}
$actualProject = & gcloud projects describe $ProjectId '--format=value(projectId)'
if ($actualProject -ne $ProjectId) {
    throw "Cannot verify explicitly requested project '$ProjectId'."
}
$billing = & gcloud billing projects describe $ProjectId '--format=value(billingEnabled)'
if ($billing -ne 'True' -and $billing -ne 'true') {
    throw 'A billing-enabled project is required; do not enable billing unless costs are approved.'
}
& terraform version
& kubectl version --client
& helm version --short
& docker info --format '{{.OSType}}'
if ((& docker info --format '{{.OSType}}') -ne 'linux') {
    throw 'Docker must be running Linux containers.'
}
& python --version
Write-Host "Verified access to $ProjectId. No resources were provisioned."
Write-Warning 'This does NOT establish free-tier eligibility or IAM/quota sufficiency. Review costs and terraform plan before apply.'
