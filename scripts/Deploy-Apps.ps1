#Requires -Version 7.4
param([string] $Image)
. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Tools @('gcloud', 'kubectl')
$config = Get-LabConfig
if (-not $Image) {
    $Image = (Get-Content -Raw -LiteralPath (Join-Path $script:RepoRoot '.generated\image.txt')).Trim()
}
$expectedPrefix = [regex]::Escape("$($config.image_repository)/web@sha256:")
if ($Image -notmatch "^$expectedPrefix[a-f0-9]{64}$") {
    throw 'Supply the immutable image digest produced by Build-Image.ps1 in this lab repository.'
}
foreach ($cluster in @('primary', 'secondary')) {
    $context = Get-LabContext $config $cluster
    $manifest = Expand-LabTemplate 'k8s\apps.yaml' @{
        IMAGE = $Image; APP_GSA = $config.app_service_account
        PROJECT_ID = $config.project_id; APP_VERSION = ($Image -split '@sha256:')[1].Substring(0, 12)
    }
    $path = Write-Generated "$cluster-apps.yaml" $manifest
    & kubectl --context $context apply -f $path
    & kubectl --context $context apply -f (Join-Path $script:RepoRoot 'k8s\network-policy.yaml')
    if ($config.managed_prometheus) {
        & kubectl --context $context apply -f (Join-Path $script:RepoRoot 'k8s\podmonitoring.yaml')
    }
    if ($config.enable_public_ingress) {
        $ingress = Expand-LabTemplate 'k8s\ingress.yaml' @{
            INGRESS_NAME = $config.ingress_names[$cluster]
            HTTPS_HOST   = $config.https_hosts[$cluster]
        }
        $ingressPath = Write-Generated "$cluster-ingress.yaml" $ingress
        & kubectl --context $context apply -f $ingressPath
        if ($config.cloud_armor_policy) {
            $patch = @{ spec = @{ securityPolicy = @{ name = $config.cloud_armor_policy } } } | ConvertTo-Json -Compress -Depth 5
            & kubectl --context $context -n apps patch backendconfig web --type merge -p $patch
        }
    }
    foreach ($app in @('storefront', 'checkout')) {
        & kubectl --context $context -n apps rollout status "deployment/$app" --timeout=300s
    }
}
