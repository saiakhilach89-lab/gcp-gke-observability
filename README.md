# Two-cluster GKE observability lab

Two stateless web applications (`storefront` and `checkout`) run on **each** of
two private-node, zonal GKE Standard clusters. Terraform creates the network,
clusters, identities, image repository and Cloud Logging-to-BigQuery sink.
Kubernetes manifests provide two replicas per application, HPA, disruption
budgets, probes and network policies. A primary Grafana instance reads both
clusters' Prometheus metrics and the shared BigQuery log dataset.

**Status:** source deliverables only. No cloud resources have been provisioned,
no endpoint has been verified, and no cloud telemetry or screenshot is claimed.
The supplied GCP project ID is verified and billing is enabled. The local app
tests, Terraform validation, and Linux container build pass. A Terraform plan
proposes 43 additions and no changes/deletions; it was not applied. The GKE
auth plugin could not be installed without elevated permissions. No endpoint,
dashboard telemetry or BigQuery results from GCP are claimed. See
[assignment evidence](evidence/README.md) for local browser screenshots,
observed API responses, and the remaining cloud checks.

**This is not a free-tier deployment.** Two GKE clusters, their nodes/disks,
Cloud NAT, public ingress and the private metrics load balancer can incur
charges. BigQuery, logging and Artifact Registry also have usage limits.
The GKE free-tier credit does not make this architecture free. Terraform
refuses to create it unless `allow_billable_resources = true`. If zero spend
is mandatory, keep this as a source/local application lab; do not apply it.
Cloud Armor and Binary Authorization are intentionally not provisioned.

| Deliverable | Location |
|---|---|
| Reproducible infrastructure | [`terraform`](terraform) |
| Stateless apps, container and focused tests | [`app`](app) |
| Deployments, HPA, ingress and network policy | [`k8s`](k8s) |
| Grafana export (6 panels) and Helm values | [`observability`](observability) |
| BigQuery schema, view and analysis queries | [`bigquery`](bigquery) |
| Architecture diagram and design rationale | [Architecture](docs/architecture.md) |
| Prerequisites, deployment, verification and cleanup | [Setup](docs/setup.md) |
| Reproducible troubleshooting exercise | [Troubleshooting](docs/troubleshooting.md) |

Local application (Python 3.12+, no third-party runtime dependencies):

```powershell
python -m unittest discover -s app -p "test_*.py" -v
$env:APP_NAME = "storefront"
python app\server.py
# In a second terminal: Invoke-RestMethod http://localhost:8080/api/catalog
```

Use the [setup guide](docs/setup.md) for cloud deployment. Repository scripts
use PowerShell 7 and never create a GitHub repository, remote, commit or push.
