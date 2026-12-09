#Requires -Version 7.4
param([string] $Tag = (Get-Date -Format 'yyyyMMddHHmmss'))
. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Tools @('docker', 'gcloud')
$config = Get-LabConfig
if ($Tag -notmatch '^[a-zA-Z0-9_][a-zA-Z0-9_.-]{0,127}$') {
    throw 'Invalid image tag.'
}
$image = "$($config.image_repository)/web:$Tag"
$wheels = Join-Path $script:RepoRoot 'app\wheels'
Remove-Item -Recurse -Force $wheels -ErrorAction SilentlyContinue
& python -m pip download -q --dest $wheels --no-deps --no-binary ':all:' `
    -r (Join-Path $script:RepoRoot 'app\requirements.txt')
& python -m pip download -q --dest $wheels --platform manylinux2014_x86_64 `
    --python-version 3.12 --only-binary ':all:' setuptools wheel `
    google-api-python-client google-auth google-auth-httplib2 protobuf requests
& gcloud auth configure-docker "$($config.region)-docker.pkg.dev" --quiet
& docker build --platform linux/amd64 --tag $image (Join-Path $script:RepoRoot 'app')
& docker push $image
$digest = & gcloud artifacts docker images describe $image `
    "--project=$($config.project_id)" '--format=value(image_summary.digest)'
if ($digest -notmatch '^sha256:[a-f0-9]{64}$') {
    throw 'Registry did not return a valid image digest; refusing mutable-tag deployment.'
}
$immutableImage = "$($config.image_repository)/web@$digest"
Write-Generated 'image.txt' $immutableImage | Out-Null
Write-Host "Built and pushed $immutableImage"
if ($config.binauthz_attestor) {
    & (Join-Path $PSScriptRoot 'Attest-Image.ps1')
}
