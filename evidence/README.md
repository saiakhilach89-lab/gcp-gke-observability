# Deployment evidence

**Current status: project verified, not deployed; no cloud evidence exists.**

## Verified locally

Both applications ran in separate Linux containers bound to `127.0.0.1`.
The storefront catalog and checkout quote endpoints each returned HTTP 200.
These are browser captures of the running containers, not of GKE:

| Application | Browser screenshot | Observed API response |
|---|---|---|
| Storefront | [Open screenshot](local-storefront.png) | `GET /api/catalog`: HTTP 200, SKU `demo-1` priced at `$12.50` |
| Checkout | [Open screenshot](local-checkout.png) | `GET /api/quote`: HTTP 200, total `$12.50`, `persisted: false` |

See [the troubleshooting exercise](../docs/troubleshooting.md) for an
observed routing failure and recovery. The containers were stopped after capture.

## GCP status

The supplied GCP project ID was verified and billing is enabled. No resources
have been provisioned, and no app endpoint, Grafana dashboard screenshot/export,
BigQuery query result or cloud telemetry has been verified. Do not treat the
dashboard JSON as a screenshot or claim the architecture is running.

A Terraform plan was generated for review: **43 resources to add, 0 to change,
0 to destroy**. The plan was not applied. It is a resource-change plan, not a
price estimate or spending cap. The local configuration now has
`allow_billable_resources = false` again so an accidental apply is blocked.
The spending limit is existing credits only; no resources were created.

| Assignment requirement | Repository deliverable | Live evidence still needed |
|---|---|---|
| Two GKE clusters, network and security | [Terraform](../terraform) and [architecture](../docs/architecture.md) | Cluster status and configuration |
| Two applications, replicas and HPA | [Kubernetes workloads](../k8s/apps.yaml); local API checks above | Available replicas and active HPA metrics on both clusters |
| Accessible public demo endpoint | [Ingress rules](../k8s/ingress.yaml) | Public IPs and successful requests to both API routes |
| Centralized logs and BigQuery export | [Logging sink](../terraform/observability.tf), [view schema](../bigquery/schema.json), and [sample queries](../bigquery/queries.sql) | Exported request counts and real query results |
| Grafana dashboard | [Six-panel dashboard export](../observability/dashboard.json), including all requested metrics | Screenshot showing live data |
| Setup, design decisions and troubleshooting | [Setup](../docs/setup.md), [design](../docs/architecture.md), and [observed local routing exercise](../docs/troubleshooting.md) | Cloud troubleshooting exercise has not been run |

After an approved deployment, place only genuine, reviewed evidence here:

- The endpoint URLs and a timestamped successful API check.
- A Grafana screenshot/export showing the six panels with real data.
- Sample BigQuery query output with project-sensitive identifiers reviewed.
- The result of `scripts\Test-Deployment.ps1`.

Redact account names, tokens, secret values, and other sensitive information.
The deployment verification script writes generated JSON output into this
directory. Generated output is ignored except for the two reviewed local
screenshots above.

