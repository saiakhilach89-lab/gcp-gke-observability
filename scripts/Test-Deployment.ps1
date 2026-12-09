#Requires -Version 7.4
param()
. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Tools @('gcloud', 'kubectl', 'bq')
$config = Get-LabConfig
$directory = Join-Path $script:RepoRoot 'evidence'
New-Item -ItemType Directory -Path $directory -Force | Out-Null
foreach ($cluster in @('primary', 'secondary')) {
    $context = Get-LabContext $config $cluster
    $deployments = (& kubectl --context $context -n apps get deployments -o json) -join "`n"
    $deployments | Set-Content (Join-Path $directory "$cluster-deployments.json")
    $parsed = $deployments | ConvertFrom-Json
    foreach ($app in @('storefront', 'checkout')) {
        $deployment = @($parsed.items | Where-Object { $_.metadata.name -eq $app })
        if ($deployment.Count -ne 1 -or $deployment[0].status.availableReplicas -lt 2) {
            throw "$cluster/$app does not have two available replicas."
        }
    }
    $hpas = (& kubectl --context $context -n apps get hpa -o json) -join "`n"
    $hpas | Set-Content (Join-Path $directory "$cluster-hpa.json")
    $parsedHpas = $hpas | ConvertFrom-Json
    foreach ($app in @('storefront', 'checkout')) {
        $hpa = @($parsedHpas.items | Where-Object { $_.metadata.name -eq $app })
        if ($hpa.Count -ne 1 -or -not ($hpa[0].status.conditions |
            Where-Object { $_.type -eq 'ScalingActive' -and $_.status -eq 'True' })) {
            throw "$cluster/$app HPA has no active resource metric yet; inspect HPA events."
        }
    }
    if ($config.enable_public_ingress) {
        $base = "http://$($config.ingress_ips[$cluster])"
        $catalog = Invoke-RestMethod "$base/api/catalog" -TimeoutSec 30
        $quote = Invoke-RestMethod "$base/api/quote" -TimeoutSec 30
        if (-not $catalog.items -or $quote.total_usd -ne 12.50) {
            throw "Unexpected application response from $base"
        }
        "$base/api/catalog`n$base/api/quote" | Set-Content (Join-Path $directory "$cluster-endpoints.txt")
    }
}
$query = "SELECT cluster_name, app, COUNT(*) AS requests FROM ``$($config.project_id).$($config.dataset).request_logs`` WHERE timestamp >= TIMESTAMP_SUB(CURRENT_TIMESTAMP(), INTERVAL 1 HOUR) GROUP BY cluster_name, app"
$result = (& bq "--project_id=$($config.project_id)" "--location=$($config.region)" `
    --format=json query --use_legacy_sql=false --maximum_bytes_billed=1073741824 $query) -join "`n"
$result | Set-Content (Join-Path $directory 'bigquery-request-counts.json')
$rows = @($result | ConvertFrom-Json)
foreach ($clusterName in $config.cluster_names.Values) {
    foreach ($app in @('storefront', 'checkout')) {
        if (-not ($rows | Where-Object {
            $_.cluster_name -eq $clusterName -and $_.app -eq $app -and [long] $_.requests -gt 0
        })) {
            throw "No recent BigQuery evidence for $clusterName/$app. Verify sink delivery and send traffic."
        }
    }
}
Write-Host 'Replica/HPA and BigQuery checks passed; public APIs checked only if ingress is enabled.'
Write-Warning 'Grafana data-source health and non-empty panels still require visual verification.'
