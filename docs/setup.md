# Setup, deployment and verification

## Prerequisites and cost

Use PowerShell 7.4+, Python 3.12+, Docker with Linux containers, and these
Google/Kubernetes tools on `PATH`: `gcloud`, Terraform 1.6+, `kubectl`,
`gke-gcloud-auth-plugin`, Helm 3, and `bq`. The authenticated Google identity
must have permission to enable project APIs, create the listed network/GKE/
Artifact Registry/BigQuery/Logging/IAM resources, and attach project IAM
bindings. Check the project's quotas and policies as well.

If the GKE auth plugin is missing, install it with
`gcloud components install gke-gcloud-auth-plugin`. When the Cloud SDK is
installed under `Program Files`, open Cloud SDK Shell with administrator
privileges for this component installation. If that is not possible, the
scripts fall back automatically to `scripts\Get-GkeToken.ps1`, a kubectl
exec-credential helper that uses `gcloud auth print-access-token`.

This is not a free deployment. Two GKE clusters and their VM nodes/disks,
Cloud NAT and load balancers can produce recurring costs. BigQuery and Cloud
Logging incur usage costs too. Do not apply unless the project owner approves
the estimated charges. Terraform requires explicit `allow_billable_resources
= true`; it is not a free-tier switch or budget cap. Set billing alerts in
Cloud Billing independently.

The repository does not choose a project or operator IP on your behalf.
Authenticate and verify the intended project:

```powershell
gcloud auth login
gcloud auth list
gcloud projects describe YOUR_PROJECT_ID --format="value(projectId)"
gcloud billing projects describe YOUR_PROJECT_ID
```

Confirm billing is enabled. Copy the example configuration, then set the
project ID and a narrow, trusted public IPv4 CIDR (normally `YOUR_PUBLIC_IP/32`):

```powershell
Copy-Item terraform\terraform.tfvars.example terraform\terraform.tfvars
notepad terraform\terraform.tfvars
```

Keep `enable_public_ingress = false` for an internal-only lab. For public
endpoints, set it to `true` after reviewing the additional load-balancer
charges. Optionally set `team_members` to grant Dev, Ops, SRE or CI/CD
principals their least-privilege roles (see `terraform\iam.tf`). Only set `allow_billable_resources = true` after cost approval.
Never commit `terraform.tfvars`, Terraform state, generated credentials or
secret values.

## Provision infrastructure

Run commands from the repository root. Inspect the complete plan before
applying; do not approve an unexpected project, region, resource or cost.

```powershell
terraform -chdir=terraform init
terraform -chdir=terraform fmt -check
terraform -chdir=terraform validate
terraform -chdir=terraform plan -out=tfplan
terraform -chdir=terraform show tfplan
terraform -chdir=terraform apply tfplan
terraform -chdir=terraform output -json deployment
```

Terraform creates two zonal clusters in `us-central1` by default, a VPC,
subnets (including load-balancer proxy-only and ops subnets), NAT, Artifact Registry,
IAM identities (including Dev/Ops/SRE/CI-CD persona roles), a Secret Manager secret,
two BigQuery datasets and two Logging sinks (application request logs and GKE
control-plane/node/cluster logs). It also creates private Cloud DNS zones,
uptime checks with an alert policy, VPC flow logs, a logged deny-all firewall
rule, Trace/Profiler IAM for the app identity, and a Binary Authorization
policy with a KMS-backed attestor. Optional toggles are `enable_cloud_armor`
(default false; needs non-zero `SECURITY_POLICY_RULES` quota),
`enable_managed_prometheus`, `enable_flow_logs` and
`enable_binary_authorization`. No secret value is created. If your
organization disallows public control-plane endpoints, this sample's operator
workflow needs adaptation before deployment.

## Build and deploy apps

Build and push the Linux image. The script pre-downloads the Python wheels on
the host (Docker builds may not reach PyPI), records the immutable registry
digest and, when Binary Authorization is enabled, signs it with the KMS
attestor through `scripts/Attest-Image.ps1`. Unattested images are rejected
by the enforced policy:

```powershell
./scripts/Build-Image.ps1
./scripts/Deploy-Apps.ps1
```

To roll Binary Authorization out gradually, first apply with
`binauthz_enforcement_mode = "DRYRUN_AUDIT_LOG_ONLY"`. Then check Cloud Audit
Logs for `imagepolicywebhook.image-policy.k8s.io/overridden-verification-result`
labels before switching to the default `ENFORCED_BLOCK_AND_AUDIT_LOG`.

The app and ingress manifests use generated files under ignored
`.generated\`. Each cluster has independent app deployments. The ingress is
applied only when `enable_public_ingress` is true. When enabled, the public
API routes are `/api/catalog` (storefront), `/api/quote` (checkout) and
`/api/order` (storefront calling checkout, which produces a distributed trace). A
Google-managed certificate for `<ip-with-dashes>.sslip.io` (output
`https_hosts`) becomes Active 15–60 minutes after the first deployment. After
that, the same routes are served over HTTPS.

## Install monitoring and generate data

```powershell
./scripts/Install-Observability.ps1
# If GitHub release downloads are blocked, pass a previously downloaded chart:
# ./scripts/Install-Observability.ps1 -ChartPath "$env:TEMP\helm\repository\kube-prometheus-stack-94.6.0.tgz"
./scripts/Send-Traffic.ps1
```

The Helm chart installs Prometheus and Grafana in `monitoring` on primary and
Prometheus on secondary. Grafana reads secondary metrics over the private
load balancer. The dashboard JSON is loaded as a Grafana dashboard ConfigMap.
No Grafana service is exposed publicly.

Generate real app logs with the traffic job, then wait for Cloud Logging sink
delivery and table discovery. Initialize the normalized view after the
`stdout` sink table exists:

```powershell
./scripts/Initialize-BigQuery.ps1
```

This operation fails explicitly if the raw table does not yet exist; rerun
after verifying that real requests have reached Cloud Logging. The view and
dashboard queries only include the last seven days. The sink does not backfill
logs from before it was created.

## Access Grafana

Select the primary kube context and use a local-only port forward:

```powershell
$project = "YOUR_PROJECT_ID"
$zone = "us-central1-a"
$cluster = "gke-observe-primary"
gcloud container clusters get-credentials $cluster --zone $zone --project $project
kubectl -n monitoring port-forward svc/grafana 3000:80
```

Open `http://localhost:3000` in a browser. The chart's default admin password
is provisioned as a Kubernetes Secret. Retrieve it locally using the
chart-generated Grafana admin Secret name in the `monitoring` namespace; do
not paste it into chat, source control, or screenshots. Change the password
after first login. The exact secret name can be found with:

```powershell
kubectl -n monitoring get secrets -l app.kubernetes.io/name=grafana
```

If the chart's generated secret contains `admin-password`, retrieve it in
your private local terminal (the command prints the password there):

```powershell
$secretName = kubectl -n monitoring get secrets `
  -l app.kubernetes.io/name=grafana `
  -o jsonpath='{.items[0].metadata.name}'
$encoded = kubectl -n monitoring get secret $secretName `
  -o jsonpath='{.data.admin-password}'
[Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($encoded))
```

Do not capture that terminal output in evidence or share it. The first panel
depends on the BigQuery view and asynchronous log export. Prometheus panels
require traffic and enough scrape history. An empty panel does not establish
zero errors or healthy telemetry.

## Verification and evidence

Run deployment checks after the apps, monitoring, and BigQuery view are ready:

```powershell
./scripts/Test-Deployment.ps1
```

The script checks two available replicas per app and active HPA metrics on
both clusters, queries recent BigQuery request counts, and checks public API
responses only when public ingress is enabled. Capture a real Grafana
screenshot/export and the script-generated verification output only after
successful deployment; keep project identifiers and secrets out of public
artifacts. `evidence\README.md` records the status of evidence in this checkout.

Standalone BigQuery queries and the field mapping are in
[`../bigquery/README.md`](../bigquery/README.md) and
[`../bigquery/queries.sql`](../bigquery/queries.sql). Dashboard SQL and
PromQL are embedded in `observability\dashboard.json`.

## Cleanup

Review the destroy plan first. Terraform state is local and should be treated
as sensitive:

```powershell
terraform -chdir=terraform plan -destroy -out=destroy.tfplan
terraform -chdir=terraform show destroy.tfplan
terraform -chdir=terraform apply destroy.tfplan
```

The BigQuery dataset uses `delete_contents_on_destroy = false`; sink data may
prevent clean removal. Cloud KMS key rings cannot be deleted. Destroy schedules
the attestor key version for destruction, which leaves only a free, empty key
ring behind. Export or retain any required evidence before
destroying. Verify remaining billable resources in the GCP Console afterward.

