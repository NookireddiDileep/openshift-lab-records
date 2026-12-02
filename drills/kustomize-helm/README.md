# Kustomize and Helm drills: one app, many environments

Hands-on drills on managing OpenShift applications **declaratively** – Kustomize overlays and Helm charts – on a real OpenShift 4.19 cluster. Each one follows the same eight sections as the [network drills](../networking/README.md): problem statement, detailed description, lab setup, execution summary, observations, results, RCA, learnings.

## The path these drills cover

```text
 base YAML (written once)
    ▼  overlay: namePrefix · labels · replicas · patches · configMapGenerator
 oc kustomize  →  oc diff -k  →  oc apply -k ─────────── KH-01  Route not renamed → 503
 dev-web / prod-web running side by side
    ▼  Helm chart (values per environment) ─────────────── coming next
 helm install / upgrade / rollback
```

## The drills

| ID | Drill | What you see | Root cause | Key lesson |
|---|---|---|---|---|
| [KH-01](KH-01-kustomize-nameprefix-route-503.md) | The Route that `namePrefix` broke | Route 503, pod `Running`, Service present | Kustomize renamed the Route and Service but not the Route's `spec.to.name` | Add a `nameReference` configuration for OpenShift types; render and check references before applying |

Related: [L2/L3 operations playbook](../../reference/L2-L3-operations-playbook.md) (SOP-01, SOP-11) · [oc command bank](../../reference/oc-command-bank.md).
