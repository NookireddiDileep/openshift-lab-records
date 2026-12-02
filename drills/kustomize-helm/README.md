# Kustomize and Helm drills: one app, many environments

Hands-on drills on managing OpenShift applications **declaratively** – Kustomize overlays and Helm charts – on a real OpenShift 4.19 cluster. Each one follows the same eight sections as the [network drills](../networking/README.md): problem statement, detailed description, lab setup, execution summary, observations, results, RCA, learnings.

## The path these drills cover

```text
 base YAML (written once)
    ▼  overlay: namePrefix · labels · replicas · patches · configMapGenerator
 oc kustomize  →  oc diff -k  →  oc apply -k ─────────── KH-01  Route not renamed → 503
 dev-web / prod-web running side by side
    ▼  Helm chart (values per environment)
 helm install / upgrade / rollback ───────────────────── KH-02  failed upgrade left half-applied
 public chart on OpenShift (restricted-v2 SCC) ────────── KH-03  CrashLoopBackOff, Permission denied
```

## The drills

| ID | Drill | What you see | Root cause | Key lesson |
|---|---|---|---|---|
| [KH-01](KH-01-kustomize-nameprefix-route-503.md) | The Route that `namePrefix` broke | Route 503, pod `Running`, Service present | Kustomize renamed the Route and Service but not the Route's `spec.to.name` | Add a `nameReference` configuration for OpenShift types; render and check references before applying |
| [KH-02](KH-02-helm-failed-upgrade-no-rollback.md) | The Helm upgrade that failed but didn't roll back | `UPGRADE FAILED`, revision `failed`, new pod `ErrImagePull`, app still 200 | Bad image tag; Helm marks failure but undoes nothing | `helm rollback` adds a revision; use `--rollback-on-failure`; values in Git, not `--set` |
| [KH-03](KH-03-helm-public-chart-restricted-scc.md) | The public chart OpenShift refused | `CrashLoopBackOff`, `mkdir … Permission denied` | Image expects root; `restricted-v2` runs a random UID in group 0 | Fix through values (unprivileged image, port 8080), not `anyuid` |

Related: [L2/L3 operations playbook](../../reference/L2-L3-operations-playbook.md) (SOP-01, SOP-11) · [oc command bank](../../reference/oc-command-bank.md).
