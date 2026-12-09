# Two-cluster GKE observability lab

Two stateless web applications (`storefront` and `checkout`) run on **each** of
two private-node, zonal GKE Standard clusters. Terraform creates the network,
clusters, identities, image repository and Cloud Logging-to-BigQuery sink.
Kubernetes manifests provide two replicas per application, HPA, disruption
budgets, probes and network policies. A primary Grafana instance reads both
clusters' Prometheus metrics and the shared BigQuery log dataset.

**Status: deployed and verified on GCP** (project `project-986b600f-aa8f-48af-96d`).
Both clusters are running, and both apps serve HTTP 200 over Google-managed
HTTPS on public ingress: `https://136-82-122-179.sslip.io/api/catalog` (primary)
and `https://34-120-204-112.sslip.io/api/catalog` (secondary). Plain HTTP on
`136.82.122.179` and `34.120.204.112` also works. Logs reach BigQuery, and
Grafana shows live data for all panels. Cloud Trace, Cloud Profiler, Error
Reporting, Managed Prometheus, uptime checks, private Cloud DNS, VPC flow logs
and an enforced Binary Authorization policy are live too. See
[assignment evidence](evidence/README.md) for screenshots, BigQuery results,
and [the real troubleshooting incident](docs/troubleshooting.md).
The environment keeps billing hourly until it is destroyed.

**This is not a free-tier deployment.** Two GKE clusters, their nodes/disks,
Cloud NAT, public ingress and the private metrics load balancer can incur
charges. BigQuery, logging and Artifact Registry also have usage limits.
The GKE free-tier credit does not make this architecture free. Terraform
refuses to create it unless `allow_billable_resources = true`. If zero spend
is mandatory, keep this as a source/local application lab; do not apply it.
Cloud Armor is implemented in Terraform (`enable_cloud_armor`) but disabled:
free-trial projects have a `SECURITY_POLICY_RULES` quota of 0.

| Deliverable | Location |
|---|---|
| Reproducible infrastructure | [`terraform`](terraform) |
| Stateless apps, container and focused tests | [`app`](app) |
| Deployments, HPA, ingress and network policy | [`k8s`](k8s) |
| Grafana export (6 panels) and Helm values | [`observability`](observability) |
| BigQuery schema, view and analysis queries | [`bigquery`](bigquery) |
| Design decisions and rationale | [Architecture](docs/architecture.md) |
| Requirement-by-requirement status | [Traceability](docs/requirements-traceability.md) |
| Prerequisites, deployment, verification and cleanup | [Setup](docs/setup.md) |
| Troubleshooting (real incident) | [Troubleshooting](docs/troubleshooting.md) |
| Architecture diagram | [PNG](docs/architecture-diagram.png) |
| Full assessment report (Word) | [GKE-Observability-Assessment-Report.docx](docs/GKE-Observability-Assessment-Report.docx) |

Local application (Python 3.12+; the only runtime dependency is the optional
Cloud Profiler agent, vendored into the image at build time):

```powershell
python -m unittest discover -s app -p "test_*.py" -v
$env:APP_NAME = "storefront"
python app\server.py
# In a second terminal: Invoke-RestMethod http://localhost:8080/api/catalog
```

Use the [setup guide](docs/setup.md) for cloud deployment. Repository scripts
use PowerShell 7 and never create a GitHub repository, remote, commit or push.
