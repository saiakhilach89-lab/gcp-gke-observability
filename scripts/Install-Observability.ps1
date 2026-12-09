#Requires -Version 7.4
param([string] $ChartVersion = '94.6.0', [string] $ChartPath)
. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Tools @('gcloud', 'kubectl', 'helm')
$config = Get-LabConfig
if ($ChartPath) {
    # Use a pre-downloaded chart archive when GitHub release downloads are unreachable.
    $chart = (Resolve-Path -LiteralPath $ChartPath).Path
} else {
    & helm repo add prometheus-community https://prometheus-community.github.io/helm-charts --force-update
    & helm repo update prometheus-community
    $chart = 'prometheus-community/kube-prometheus-stack'
}

foreach ($cluster in @('secondary', 'primary')) {
    $context = Get-LabContext $config $cluster
    if ($cluster -eq 'secondary') {
        $overrides = @"
grafana:
  enabled: false
prometheus:
  service:
    type: LoadBalancer
    annotations:
      networking.gke.io/load-balancer-type: Internal
    loadBalancerIP: $($config.secondary_metrics_ip)
    loadBalancerSourceRanges:
      - $($config.primary_node_cidr)
      - $($config.primary_pod_cidr)
  prometheusSpec:
    externalLabels:
      cluster: secondary
"@
    } else {
        $overrides = @"
grafana:
  enabled: true
  serviceAccount:
    create: true
    name: grafana
    annotations:
      iam.gke.io/gcp-service-account: $($config.grafana_service_account)
  plugins:
    - grafana-bigquery-datasource@3.6.0
  additionalDataSources:
    - name: Prometheus-primary
      uid: prom-primary
      type: prometheus
      access: proxy
      url: http://observability-prometheus.monitoring.svc:9090
      jsonData:
        timeInterval: 30s
    - name: Prometheus-secondary
      uid: prom-secondary
      type: prometheus
      access: proxy
      url: http://$($config.secondary_metrics_ip):9090
      jsonData:
        timeInterval: 30s
    - name: BigQuery
      uid: bigquery
      type: grafana-bigquery-datasource
      access: proxy
      jsonData:
        authenticationType: gce
        defaultProject: $($config.project_id)
        processingLocation: $($config.region)
        MaxBytesBilled: 1073741824
prometheus:
  prometheusSpec:
    externalLabels:
      cluster: primary
"@
    }
    $values = Write-Generated "$cluster-values.yaml" $overrides
    & helm upgrade --install observability $chart `
        --version $ChartVersion --namespace monitoring --create-namespace `
        --kube-context $context --values (Join-Path $script:RepoRoot 'observability\values.yaml') `
        --values $values --wait --timeout 15m
    & kubectl --context $context apply -f (Join-Path $script:RepoRoot 'k8s\service-monitor.yaml')
}
$dashboard = Expand-LabTemplate 'observability\dashboard.json' @{
    PROJECT_ID = $config.project_id; DATASET = $config.dataset; REGION = $config.region
}
$dashboardPath = Write-Generated 'dashboard.json' $dashboard
$primaryContext = "gke_$($config.project_id)_$($config.zones.primary)_$($config.cluster_names.primary)"
& kubectl --context $primaryContext -n monitoring create configmap lab-dashboard `
    "--from-file=dashboard.json=$dashboardPath" --dry-run=client -o yaml |
    & kubectl --context $primaryContext apply -f -
& kubectl --context $primaryContext -n monitoring label configmap lab-dashboard grafana_dashboard=1 --overwrite
Write-Host 'Grafana is private. See docs\setup.md for port-forward and login instructions.'
