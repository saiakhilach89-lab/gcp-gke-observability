# Architecture and design decisions

## Architecture

```mermaid
flowchart LR
  user([Client]) --> lb1[Global HTTP LB<br/>primary static IP]
  user --> lb2[Global HTTP LB<br/>secondary static IP]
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
    graf -->|PromQL| prom1
    graf -->|PromQL through private LB| prom2
    graf -->|SQL via Workload Identity| bq
    ar[Artifact Registry] -->|immutable image digest| primary
    ar -->|immutable image digest| secondary
    sm[Secret Manager] -.->|IAM access binding| apps[Application GSA]
  end
```

## Design and rationale

| Area | Choice |
|---|---|
| Network | One custom VPC, one subnet per cluster with dedicated secondary pod and service ranges, Private Google Access, Cloud Router and Cloud NAT for private-node egress. |
| Clusters | Two zonal GKE Standard clusters with private nodes, public control-plane endpoints restricted to explicit operator CIDRs, Workload Identity, Dataplane V2, Shielded Nodes and the Regular release channel. |
| Applications | One stateless Python image with `APP_NAME` selecting the storefront or checkout API. Two replicas per app, CPU HPA (2–5), resource requests/limits, probes, PDB and restricted pod security. |
| Ingress | Independent GCE Ingress and global IP per cluster, with NEGs. Public IP reservation and ingress deployment are opt-in. The assignment's endpoint is therefore available after explicitly enabling ingress and applying the ingress manifest. |
| Observability | kube-prometheus-stack on both clusters. Grafana and BigQuery data source on primary; secondary Prometheus is exposed through an internal load balancer for cross-cluster scrape access. |
| Logs | Cloud Logging project sink selects only app `http_request` JSON records in the `apps` namespace from both named clusters. BigQuery table expiration is seven days; the normalized view exposes the dashboard schema. |
| Identity | Node, app and Grafana Google service accounts have separate IAM roles. Kubernetes service accounts are bound with Workload Identity; no service-account keys are required. |
| Dashboard | Six exported panels: BigQuery 5xx rate, pod restarts, p50/p95/p99 latency, CPU, memory and request throughput. BigQuery export is asynchronous; missing data is not a zero error rate. |
| Cost protection | Terraform defaults `allow_billable_resources` to false and rejects the plan until the operator explicitly acknowledges costs. Public ingress is independently disabled by default. |

This design is **not free-tier**: two GKE clusters, worker VMs/disks, Cloud
NAT, public load balancers, BigQuery and logging can incur charges. The GKE
free-tier credit does not make the overall system free. Review current GCP
pricing and quotas for the selected region before consenting.

Cloud Armor, Binary Authorization, Multi-Cluster Ingress, Managed Prometheus
and HTTPS are not provisioned. They are intentionally out of this lab's
minimal cost-conscious implementation; HTTPS additionally requires a domain
and certificate configuration. Per-cluster ingress does not provide automatic
cross-cluster failover.

