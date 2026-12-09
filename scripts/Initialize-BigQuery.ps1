#Requires -Version 7.4
param()
. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Tools @('bq')
$config = Get-LabConfig
& bq "--project_id=$($config.project_id)" "--location=$($config.region)" --format=json `
    show "$($config.project_id):$($config.dataset).stdout" | Out-Null
$sql = Expand-LabTemplate 'bigquery\create-view.sql' @{
    PROJECT_ID = $config.project_id; DATASET = $config.dataset
}
# Pipe via stdin: the SQL starts with a "--" comment that bq would otherwise parse as a flag.
$sql | & bq "--project_id=$($config.project_id)" "--location=$($config.region)" `
    query --use_legacy_sql=false --maximum_bytes_billed=1073741824
Write-Host 'Created normalized request_logs view from the real Logging sink table.'
