# Architecture and design decisions

## Architecture

```mermaid
flowchart LR
  user([Client]) -->|HTTPS, managed cert| lb1[Global HTTPS LB<br/>primary static IP]
  user -->|HTTPS, managed cert| lb2[Global HTTPS LB<br/>secondary static IP]
  subgraph project[GCP project]
    subgraph vpc[Custom VPC, private subnets, Cloud NAT]
      subgraph primary[GKE primary, zonal private nodes]
        ing1[GCE Ingress + NEGs] --> store1[storefront Deployment<br/>2 replicas, HPA 2-5]
        ing1 --> check1[checkout Deployment<br/>2 replicas, HPA 2-5]
        prom1[Prometheus] -->|scrape /metrics| store1
        prom1 -->|scrape /metrics| check1
        graf[Grafana<br/>BigQuery + Prometheus]
      end
      subgraph secondary[GKE secondary, zonal private nodes]
        ing2[GCE Ingress + NEGs] --> store2[storefront Deployment<br/>2 replicas, HPA 2-5]
        ing2 --> check2[checkout Deployment<br/>2 replicas, HPA 2-5]
        prom2[Prometheus, internal LB] -->|scrape /metrics| store2
        prom2 -->|scrape /metrics| check2
      end
      nat[Cloud Router + Cloud NAT]
    end
    lb1 --> ing1
    lb2 --> ing2
    primary --> nat
    secondary --> nat
    store1 & check1 & store2 & check2 -->|structured stdout| logging[Cloud Logging]
    logging -->|filtered sink| bq[(BigQuery<br/>partitioned stdout table<br/>request_logs view)]
    primary & secondary -->|control plane, node, audit logs| logging
    logging -->|cluster-log sink| bqc[(BigQuery<br/>cluster_logs dataset)]
    lbsub[lb-proxy subnet] -.-> vpc
    opssub[ops subnet] -.-> vpc
    cicd[CI/CD GSA] -->|push image / rollout| ar
    graf -->|PromQL| prom1
    graf -->|PromQL through private LB| prom2
    graf -->|SQL via Workload Identity| bq
    ar[Artifact Registry] -->|immutable image digest| primary
    ar -->|immutable image digest| secondary
    sm[Secret Manager] -.->|IAM access binding| apps[Application GSA]
    store1 & check1 & store2 & check2 -->|spans, profiles, error events| ops[Cloud Trace / Profiler / Error Reporting]
    store1 & check1 & store2 & check2 -->|PodMonitoring| gmp[Managed Prometheus]
    bin[Binary Authorization + KMS attestor] -.->|admission| primary
    bin -.->|admission| secondary
    uptime[Uptime checks] --> lb1
    uptime --> lb2
  end
```

## Design and rationale

| Area | Choice |
|---|---|
| Network | One custom VPC. Each cluster has its own subnet with dedicated secondary pod and service ranges. There is also a proxy-only subnet reserved for regional load balancers and an ops subnet for monitoring and operations tooling. Private Google Access is enabled, and Cloud Router plus Cloud NAT provide egress for private nodes. |
| Clusters | Two zonal GKE Standard clusters with private nodes, public control-plane endpoints restricted to explicit operator CIDRs, Workload Identity, Dataplane V2, Shielded Nodes and the Regular release channel. |
| Applications | One stateless Python image with `APP_NAME` selecting the storefront or checkout API. Two replicas per app, CPU HPA (2–5), resource requests/limits, probes, PDB and restricted pod security. |
| Ingress | Independent GCE Ingress and global IP per cluster, with NEGs. Public IP reservation and ingress deployment are opt-in. The assignment's endpoint is therefore available after explicitly enabling ingress and applying the ingress manifest. |
| Observability | kube-prometheus-stack on both clusters. Grafana and BigQuery data source on primary; secondary Prometheus is exposed through an internal load balancer for cross-cluster scrape access. |
| Logs | The app sink exports only `http_request` JSON records from the `apps` namespace on both named clusters. The cluster sink exports control-plane (API server, scheduler, controller manager), node and cluster audit/event logs into a separate dataset. Tables expire after seven days. The normalized view exposes the dashboard schema. |
| Identity | Node, app, Grafana and CI/CD Google service accounts have separate IAM roles. Dev, Ops, SRE and CI/CD personas map to least-privilege predefined roles (`terraform/iam.tf`). Kubernetes service accounts are bound with Workload Identity, so no service-account keys are required. |
| Configuration | Shared app settings come from the `web-config` ConfigMap. Secret values belong in Secret Manager, not in manifests. |
| Dashboard | Six exported panels: BigQuery 5xx rate, pod restarts, p50/p95/p99 latency, CPU, memory and request throughput. BigQuery export is asynchronous; missing data is not a zero error rate. |
| Cost protection | Terraform defaults `allow_billable_resources` to false and rejects the plan until the operator explicitly acknowledges costs. Public ingress is independently disabled by default. |

This design is **not free-tier**: two GKE clusters, worker VMs/disks, Cloud
NAT, public load balancers, BigQuery and logging can incur charges. The GKE
free-tier credit does not make the overall system free. Review current GCP
pricing and quotas for the selected region before consenting.

Cloud Armor is implemented in Terraform (`enable_cloud_armor`: OWASP SQLi/XSS
preconfigured rules plus per-IP rate limiting, attached via BackendConfig) but
is disabled because this free-trial project has a `SECURITY_POLICY_RULES` quota
of 0. Multi-Cluster Ingress needs a GKE Enterprise fleet, so each cluster has
its own global LB and there is no automatic cross-cluster failover. See
[requirements traceability](requirements-traceability.md) for every write-up
item and its status (done, partial or skipped).

## Operations add-ons

| Area | Choice |
|---|---|
| HTTPS | A Google-managed certificate (`ManagedCertificate web`) per cluster terminates TLS at the global LB. No domain is owned, so hostnames use `sslip.io` wildcard DNS, which maps `A-B-C-D.sslip.io` to the IP. |
| Cloud DNS | Private zone `googleapis.com.` sends Google API traffic to `private.googleapis.com` (199.36.153.8/30). Private zone `gke-observe.internal.` names the east-west Prometheus internal LB. |
| Tracing | The app parses W3C `traceparent` and the LB's `X-Cloud-Trace-Context`, creates SERVER/CLIENT spans (storefront `/api/order` calls checkout `/api/quote`), exports them to the Cloud Trace v2 API, and writes `logging.googleapis.com/trace` into each log line for log-trace correlation. |
| Profiling and errors | The Cloud Profiler agent (CPU and wall time) runs in every pod. Unhandled exceptions are logged as `ReportedErrorEvent` JSON with a stack trace, which Error Reporting groups automatically. |
| Metrics | Google Managed Prometheus is enabled with a `PodMonitoring` for the apps, alongside the in-cluster Prometheus that feeds Grafana. Four uptime checks probe each app on each LB every 5 minutes, with an alert policy. |
| Network telemetry | VPC flow logs (10-minute aggregation, 10% sampling) on the cluster and ops subnets, plus a logged deny-all ingress firewall rule. |
| Supply chain | Binary Authorization project policy enforced on both clusters: images need an attestation from `gke-observe-built-by-ci`, signed with a Cloud KMS EC P-256 key by `scripts/Attest-Image.ps1` (called from `Build-Image.ps1`). GKE system images are exempt through the Google global policy; the pinned upstream Grafana/Prometheus images are allowlisted. Rolled out in dry-run first, then enforced. |

