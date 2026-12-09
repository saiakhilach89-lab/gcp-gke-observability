#Requires -Version 7.4
param()
. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Tools @('gcloud', 'kubectl')
$config = Get-LabConfig
$image = (Get-Content -Raw -LiteralPath (Join-Path $script:RepoRoot '.generated\image.txt')).Trim()
foreach ($cluster in @('primary', 'secondary')) {
    $context = Get-LabContext $config $cluster
    $job = @"
apiVersion: batch/v1
kind: Job
metadata:
  generateName: lab-traffic-
  namespace: monitoring
spec:
  backoffLimit: 0
  ttlSecondsAfterFinished: 600
  activeDeadlineSeconds: 180
  template:
    spec:
      restartPolicy: Never
      containers:
        - name: traffic
          image: $image
          command: ["python", "-c"]
          args:
            - |
              import time
              from urllib.request import urlopen
              for i in range(120):
                  for url in ('http://storefront.apps/api/catalog', 'http://checkout.apps/api/quote'):
                      with urlopen(url, timeout=5) as response:
                          assert response.status == 200
                  time.sleep(0.5)
              print('Verified 240 successful HTTP requests', flush=True)
"@
    $path = Write-Generated "$cluster-traffic.yaml" $job
    $created = (& kubectl --context $context create -f $path -o json) -join "`n" |
        ConvertFrom-Json
    $jobName = $created.metadata.name
    & kubectl --context $context -n monitoring wait "--for=condition=complete" "job/$jobName" --timeout=180s
    & kubectl --context $context -n monitoring logs "job/$jobName"
}
