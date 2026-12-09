#Requires -Version 7.4
Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
$script:RepoRoot = Split-Path -Parent $PSScriptRoot

function Assert-Tools([string[]] $Names) {
    foreach ($name in $Names) {
        if (-not (Get-Command $name -ErrorAction SilentlyContinue)) {
            throw "Required tool '$name' is not installed or is not on PATH."
        }
    }
}

function Get-LabConfig {
    Assert-Tools @('terraform')
    $raw = & terraform "-chdir=$(Join-Path $script:RepoRoot 'terraform')" output -json deployment
    return ($raw -join "`n" | ConvertFrom-Json -AsHashtable)
}

function Get-LabContext($Config, [string] $Cluster) {
    & gcloud container clusters get-credentials $Config.cluster_names[$Cluster] `
        "--zone=$($Config.zones[$Cluster])" "--project=$($Config.project_id)" | Out-Host
    $context = "gke_$($Config.project_id)_$($Config.zones[$Cluster])_$($Config.cluster_names[$Cluster])"
    if (-not (Get-Command 'gke-gcloud-auth-plugin' -ErrorAction SilentlyContinue)) {
        # Fallback when the plugin cannot be installed (e.g. Cloud SDK under Program Files without admin).
        $helper = Join-Path $PSScriptRoot 'Get-GkeToken.ps1'
        & kubectl config set-credentials $context --exec-api-version=client.authentication.k8s.io/v1beta1 `
            --exec-command=pwsh --exec-arg=-NoProfile --exec-arg=-File --exec-arg=$helper | Out-Host
        & kubectl config set-credentials $context --exec-interactive-mode=Never | Out-Host
    }
    return $context
}

function Expand-LabTemplate([string] $RelativePath, [hashtable] $Tokens) {
    $text = Get-Content -Raw -LiteralPath (Join-Path $script:RepoRoot $RelativePath)
    foreach ($key in $Tokens.Keys) {
        $text = $text.Replace("__$($key)__", [string] $Tokens[$key])
    }
    if ($text -match '__[A-Z_]+__') {
        throw "Unresolved template token in $RelativePath`: $($Matches[0])"
    }
    return $text
}

function Write-Generated([string] $Name, [string] $Content) {
    $directory = Join-Path $script:RepoRoot '.generated'
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    $path = Join-Path $directory $Name
    Set-Content -LiteralPath $path -Value $Content -Encoding utf8NoBOM
    return $path
}
