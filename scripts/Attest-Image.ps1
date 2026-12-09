#Requires -Version 7.4
# Signs the image digest from .generated/image.txt with the KMS-backed
# Binary Authorization attestor created by terraform/binauthz.tf.
. (Join-Path $PSScriptRoot 'Common.ps1')
Assert-Tools @('gcloud')
$config = Get-LabConfig
if (-not $config.binauthz_attestor) {
    throw 'Binary Authorization is disabled (enable_binary_authorization=false).'
}
$imageFile = Join-Path $script:RepoRoot '.generated\image.txt'
$image = (Get-Content $imageFile -Raw).Trim()
if ($image -notmatch '@sha256:[a-f0-9]{64}$') {
    throw 'Attestations must reference an immutable digest; run Build-Image.ps1 first.'
}
$existing = & gcloud container binauthz attestations list `
    "--attestor=$($config.binauthz_attestor)" "--attestor-project=$($config.project_id)" `
    "--artifact-url=$image" '--format=value(name)'
if ($existing) {
    Write-Host "Attestation already exists for $image"
    return
}
# GA-only flow (no gcloud beta component): payload -> KMS sign -> attestation.
$work = Join-Path ([IO.Path]::GetTempPath()) "binauthz-$([guid]::NewGuid())"
New-Item -ItemType Directory $work | Out-Null
try {
    $payload = Join-Path $work 'payload.json'
    $signature = Join-Path $work 'signature.bin'
    & gcloud container binauthz create-signature-payload "--artifact-url=$image" | Set-Content -NoNewline -Encoding utf8NoBOM $payload
    & gcloud kms asymmetric-sign "--version=$($config.binauthz_kms_key)" --digest-algorithm=sha256 `
        "--input-file=$payload" "--signature-file=$signature"
    if ($LASTEXITCODE -ne 0) { throw 'KMS signing failed.' }
    & gcloud container binauthz attestations create "--artifact-url=$image" `
        "--attestor=projects/$($config.project_id)/attestors/$($config.binauthz_attestor)" `
        "--signature-file=$signature" "--payload-file=$payload" `
        "--public-key-id=//cloudkms.googleapis.com/v1/$($config.binauthz_kms_key)" "--validate"
    if ($LASTEXITCODE -ne 0) { throw 'Attestation failed.' }
}
finally { Remove-Item -Recurse -Force $work }
Write-Host "Attested $image"
