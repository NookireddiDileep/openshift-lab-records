# EX280 deep dives: one objective, understood end to end

One file per EX280 (OpenShift 4.22) objective. Each deep dive goes past "which command" to **what actually happens inside the cluster**, step by step, so the skill survives any rewording of a task.

Every file has the same 9 parts:

1. **Objective and why it matters**: the exam line, and where it shows up in real operations
2. **The idea in plain words**: no jargon first, then the terms
3. **Picture**: a diagram of the moving parts
4. **Step-by-step internals**: who acts, what changes, and the command that shows it, in order
5. **Hands-on lab**: setup, tasks, verification, on any OpenShift 4.x cluster
6. **Break it and fix it**: a deliberate fault, the symptom, the root cause
7. **Expert check**: questions an interviewer or the exam would ask, with answers
8. **Architect view**: what changes at scale and in platform design, beyond the exam
9. **Related notes in this repo**: links instead of repeats

## Objective map

Status: ✅ written · ⏳ in progress · ⬜ planned. Existing notes that already cover a topic are linked, not repeated.

| # | EX280 objective | Deep dive | Already covered elsewhere |
|---|---|---|---|
| 1.6 | Query, format, and filter attributes of resources | [DD-01](DD-01-query-format-filter.md) ⏳ | [oc command bank §3](../reference/oc-command-bank.md#3-getting-and-shaping-output) |
| 1.7 | Import, export, and configure resources | DD-02 ⬜ | |
| 1.9 / 1.12 | Monitor events and alerts; troubleshoot pods and cluster | DD-03 ⬜ | [Pod failure states decoder](../reference/pod-failure-states-decoder.md) · [L2/L3 playbook](../reference/L2-L3-operations-playbook.md) |
| 5.5 | Modify user and group permissions (cluster roles, self-provisioner) | DD-04 ⬜ | [AU-01](../drills/authentication/AU-01-deleted-user-came-back.md) · [Access path decoder](../reference/access-path-decoder.md) |
| 3.1 | Deploy applications from templates and Helm charts | DD-05 ⬜ | [KH-02](../drills/kustomize-helm/KH-02-helm-failed-upgrade-no-rollback.md) · [KH-03](../drills/kustomize-helm/KH-03-helm-public-chart-restricted-scc.md) · [OCP-012](../stories/DO180/OCP-012-mysql-from-openshift-template.md) |
| 7.1 | Configure cluster resource quotas | DD-06 ⬜ | |
| 7.5 | Configure project templates | DD-07 ⬜ | |
| 6.5 | Secure traffic with TLS: edge, passthrough, re-encrypt, service CA | DD-08 ⬜ | |
| 6.1 / 6.4 | Networking components; control cluster ingress | DD-09 ⬜ | [Network path decoder](../reference/network-path-decoder.md) · [OCP-016](../stories/DO180/OCP-016-ingress-default-controller.md) |
| 6.7–6.9 | Non-HTTP/SNI apps, load balancer services, external access | DD-10 ⬜ | |
| 9.2 / 9.3 | Privileged apps and SCCs | DD-11 ⬜ | [RCA-004](../rca/RCA-004-image-tag-and-root-only-httpd.md) · [KH-03](../drills/kustomize-helm/KH-03-helm-public-chart-restricted-scc.md) |
| 9.6 / 9.7 | Jobs and cron jobs | DD-12 ⬜ | |
| 8.1–8.3 | Install, uninstall and delete operators | DD-13 ⬜ | |

Objectives not listed here are already covered by the stories, drills and RCAs in this repo; see [Revise by category](../README.md#revise-by-category).
