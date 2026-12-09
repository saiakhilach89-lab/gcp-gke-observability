# Requirements traceability

This document maps each item in the assignment write-up to its implementation
and evidence. Each item has one of these statuses:

- **Done**: implemented and deployed.
- **Partial**: a scaled-down equivalent, with the reason stated.
- **Skipped**: optional, unavailable for this account type, or not free-tier.
  The assignment allows skipping such steps.

## Assessment criteria

| Criterion | Status | Evidence |
|---|---|---|
| Working cluster with accessible application endpoint | Done | [gke-clusters.json](../evidence/gke-clusters.json); `http://136.82.122.179/api/catalog`, `http://34.120.204.112/api/catalog`; [endpoint screenshots](../evidence/README.md) |
| Grafana dashboard screenshot or export | Done | [dashboard.json](../observability/dashboard.json), [primary](../evidence/grafana-dashboard-primary.png) and [secondary](../evidence/grafana-dashboard-secondary.png) screenshots |
| Sample BigQuery queries for log analysis | Done | [queries.sql](../bigquery/queries.sql), with real results in `evidence/bigquery-query*.json` |
| Troubleshooting scenario | Done | [troubleshooting.md](troubleshooting.md): a real Grafana plugin CrashLoopBackOff and its fix |

## 1. Project structure and governance

| Item | Status | Implementation and notes |
|---|---|---|
| New GCP project | Done | `project-986b600f-aa8f-48af-96d` (Lab-GKE-Project), passed in explicitly through `project_id` |
| Resource hierarchy (Folder to Project) | Skipped | Folders require a Cloud Organization. A personal Google account project has no organization node. |
| IAM roles for Dev, Ops, SRE and CI/CD | Done | [iam.tf](../terraform/iam.tf) maps each persona to least-privilege predefined roles. A dedicated CI/CD service account gets `container.developer` and repository-scoped `artifactregistry.writer`. Human or group principals are supplied with `team_members`. |
| VPC with segregated subnets for GKE, load balancers and monitoring/ops | Done | One custom VPC with one subnet per GKE cluster (separate pod and service ranges), `gke-observe-lb-proxy` (purpose `REGIONAL_MANAGED_PROXY`) and `gke-observe-ops` |
| Centralized logging and monitoring sinks | Done | Cloud Logging and Cloud Monitoring are enabled on both clusters. Two BigQuery sinks: app logs and cluster logs. |
| Shared VPC (optional) | Skipped | Requires an Organization and a host project |
| Private access to Google APIs | Done | Private Google Access is enabled on every subnet. Private Service Access (VPC peering for Cloud SQL/Memorystore) is not needed because no managed database is used. |
| Cloud NAT | Done | Cloud Router plus Cloud NAT for private-node egress, logging errors |
| Firewall rules | Done | Rule allowing Google LB health checks to reach node port 8080. GKE manages the intra-cluster rules. Kubernetes NetworkPolicy restricts pod ingress. |

## 2. GKE cluster architecture

| Item | Status | Implementation and notes |
|---|---|---|
| Two GKE clusters (Standard) | Done | `gke-observe-primary` (us-central1-a) and `gke-observe-secondary` (us-central1-b) |
| Secondary in a separate DR region | Partial | Uses a separate **zone** in the same region, to stay within free-trial regional quota and cost. Changing `region`/`zones` in Terraform supports this. |
| General-purpose node pool | Done | `apps` pool, e2-standard-2, autoscaling 2 to 3 nodes, auto-repair and auto-upgrade |
| Separate system node pool (optional) | Skipped | Optional. A single pool keeps the cost down. |
| VPC-native clusters with alias IPs, dedicated subnet per cluster | Done | `networking_mode = VPC_NATIVE` with secondary ranges per subnet |
| Cloud DNS | Skipped | No registered domain is available. Endpoints are served on static global IPs. |
| Internal load balancer for east-west traffic | Done | Secondary Prometheus is exposed to primary Grafana through an internal LB on a reserved internal IP |

## 3. Application deployment

| Item | Status | Implementation and notes |
|---|---|---|
| App A and App B, stateless, multiple pods | Done | `storefront` and `checkout` Deployments, 2 replicas each, on both clusters |
| Config in ConfigMaps/Secrets | Done | `web-config` ConfigMap (`envFrom`). The Secret Manager secret is readable by the app GSA through Workload Identity, with no Kubernetes Secret holding credentials. |
| HPA on CPU | Done | 2 to 5 replicas at 60% CPU on every app and cluster |
| Pub/Sub, Cloud SQL or Memorystore (optional) | Skipped | Optional and billable. The apps are intentionally stateless. |
| Global external LB with Multi-Cluster Ingress | Partial | One GCE Ingress with container-native NEGs and a global external HTTP LB per cluster. Multi-Cluster Ingress requires a GKE Enterprise fleet (paid), so there is no single global IP and no automatic cross-cluster failover. |
| Service mesh, mTLS, canary (optional) | Skipped | Optional and part of the paid tier |

## 4. Customer traffic flow

| Step | Status | Notes |
|---|---|---|
| DNS resolution | Skipped | No domain. Clients use the static IPs directly. |
| Global LB, SSL termination, Cloud Armor | Partial | Global external HTTP LB is live. HTTPS needs a domain plus a managed certificate. Cloud Armor has policy and request charges (not free tier). |
| NEGs, Ingress, Service, pods | Done | Ingress, NEG backends, ClusterIP Service, pods. Rolling updates use `maxUnavailable: 0`, with PDBs and probes. |

## 5. Observability

| Item | Status | Implementation and notes |
|---|---|---|
| Container logs via the GKE logging agent | Done | `WORKLOADS` and `SYSTEM_COMPONENTS` logging |
| Export application logs to BigQuery | Done | Sink `gke-observe-app-logs` to dataset `gke_observe_logs` (partitioned `stdout` table and `request_logs` view) |
| Export GKE cluster logs (control plane, node) to BigQuery | Done | Control-plane logging (`APISERVER`, `SCHEDULER`, `CONTROLLER_MANAGER`) is enabled. Sink `gke-observe-cluster-logs` exports `k8s_control_plane_component`, `k8s_node` and `k8s_cluster` logs to dataset `gke_observe_cluster_logs`. See queries 4 and 5. |
| Cloud Monitoring metrics (pod, node, HPA) | Done | GKE system metrics in Cloud Monitoring. Detailed pod and HPA metrics come from in-cluster Prometheus. |
| Grafana dashboard, at least 4 required panels | Done | 6 panels: BigQuery error rate, pod restarts by namespace, p50/p95/p99 latency, CPU, memory, throughput |
| Cloud-hosted Grafana | Partial | Self-hosted Grafana (Helm) on the primary cluster, with Workload Identity to BigQuery. Grafana Cloud needs a separate third-party account. The same dashboard JSON imports there. |
| Cloud Trace, Cloud Profiler | Skipped | Require application instrumentation libraries. The app deliberately has no third-party dependencies. |
| Error Reporting | Skipped | Not configured. The app emits structured JSON request logs, not stack traces, so nothing is aggregated. |
| Managed Prometheus, uptime checks (optional) | Skipped | Optional. Self-managed Prometheus is used instead. |

## 6. High availability and DR

| Item | Status | Notes |
|---|---|---|
| Two clusters for redundancy | Done | Independent, symmetric clusters and deployments |
| Automatic failover with Multi-Cluster Ingress | Skipped | Requires a GKE Enterprise fleet (see section 3) |
| Cloud SQL, Memorystore, Firestore state and backups | Skipped | No stateful services. The apps are stateless. |
| GKE and Artifact Registry backups | Skipped | Backup for GKE is billed per pod. Images can be rebuilt from source. |

## 7. Security

| Item | Status | Notes |
|---|---|---|
| Workload Identity | Done | App and Grafana KSAs map to dedicated GSAs. No keys. |
| Secret Manager | Done | Secret resource with accessor bound only to the app GSA. No secret value is committed. |
| Private GKE clusters | Done | Private nodes. The control plane is limited to the operator `/32` through master authorized networks. |
| Cloud Armor WAF | Skipped | Not free tier (policy and request charges) |
| Binary Authorization | Skipped | Out of scope for free tier and needs an attestor/KMS setup. Images are deployed only by immutable digest. |
| Additional hardening | Done | Shielded nodes, Dataplane V2, restricted Pod Security, non-root, read-only root filesystem, NetworkPolicy |

## 8. Deliverables

| Deliverable | Location |
|---|---|
| Terraform for the full setup | [terraform](../terraform) |
| Architecture diagram | [architecture.md](architecture.md) |
| Step-by-step setup | [setup.md](setup.md) |
| BigQuery schema and the queries used in Grafana | [schema.json](../bigquery/schema.json), [bigquery README](../bigquery/README.md), [queries.sql](../bigquery/queries.sql) |
| Design decisions and rationale | [architecture.md](architecture.md) and this document |
