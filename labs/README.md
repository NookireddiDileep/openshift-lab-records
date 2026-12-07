# Build labs: whole applications, step by step

Longer hands-on labs that build something complete on a real OpenShift 4.19 cluster, keeping **every command, real output, error and fix** – not just the happy path. Break-and-fix findings from these labs become drills in [`drills/`](../drills/).

| Lab | What it builds | Problems hit on the way | Drill from it |
|---|---|---|---|
| [Full app, 10 layers](full-app-10-layers.md) | One app layer by layer: Deployment/Service/Route → ConfigMap → Secret → PVC → probes → requests/limits + HPA + PDB → edge TLS → NetworkPolicy → ServiceAccount + RBAC → quota/LimitRange → export as YAML | Test exec'd into a terminating pod; certificate CN over 64 chars; deny-all "passed" because the HostNetwork router shared a node with a pod; ingress-group allow not enough for a HostNetwork router; LimitRange rejection before quota | [ND-07](../drills/networking/ND-07-hostnetwork-router-networkpolicy-same-node.md) |
