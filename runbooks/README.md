# Break-fix runbooks (ready to run)

One runbook per scenario from the [DO180](../scenarios/DO180-RCA-scenario-bank.md) and [DO280](../scenarios/DO280-RCA-scenario-bank.md) scenario banks, added as I work through them.

Each runbook is a **plan for my lab**: how to break it safely, the triage path, the fix, the verification and the interview answer. It is **not** a record of something I've done. When I run it on my OpenShift lab cluster and capture the real output, it graduates to an RCA in [`rca/`](../rca/) and its status here becomes ✅.

**Status:** 📋 ready to run · 🔬 running · ✅ done → RCA

| Runbook | Scenario | Area | Lab | Status |
|---|---|---|---|---|
| [RB-S42](RB-S42-createcontainerconfigerror-missing-configmap-key.md) | [S42](../scenarios/DO180-RCA-scenario-bank.md) – pod won't start after a config change (`CreateContainerConfigError`) | Configuration (Ch 5) | 🟢 | 📋 |
| [RB-S43](RB-S43-configmap-updated-app-still-old-value.md) | [S43](../scenarios/DO180-RCA-scenario-bank.md) – ConfigMap updated but the app still uses the old value (env vars are read only at start) | Configuration (Ch 5) | 🟢 | 📋 |
| [RB-S56](RB-S56-liveness-probe-kills-slow-starting-app.md) | [S56](../scenarios/DO180-RCA-scenario-bank.md) – app restarts forever right after deploy (liveness probe kills a slow starter) | Probes (Ch 6) | 🟢 | 📋 |
| [RB-S57](RB-S57-liveness-probe-checks-dependency.md) | [S57](../scenarios/DO180-RCA-scenario-bank.md) – during a DB outage all frontend pods restarted too (liveness probe checks a dependency) | Probes (Ch 6) | 🟢 | 📋 |
| [RB-S44](RB-S44-secret-password-newline-or-double-base64.md) | [S44](../scenarios/DO180-RCA-scenario-bank.md) – DB login fails with the "correct" password from the Secret (trailing newline or double base64) | Configuration (Ch 5) | 🟢 | 📋 |
| [RB-S18](RB-S18-oomkilled-memory-limit-too-low.md) | [S18](../scenarios/DO180-RCA-scenario-bank.md) – app dies under load with no error in the logs (`OOMKilled`, memory limit below the working set) | Resources · node-level Linux (Ch 3/6) | 🟢 | 📋 |
| [RB-S28](RB-S28-route-503-service-targetport-mismatch.md) | [S28](../scenarios/DO180-RCA-scenario-bank.md) – Route gives 503 although pods are Ready and endpoints exist (Service `targetPort` ≠ container port) | Services · Routes · node-level Linux (Ch 4) | 🟢 | 📋 |
| [RB-S53](RB-S53-pvc-full-no-space-left-on-device.md) | [S53](../scenarios/DO180-RCA-scenario-bank.md) – app crashes with "No space left on device" (PVC full; expand the claim) | Storage · monitoring · node-level Linux (Ch 5) | 🟡 | 📋 |
| [RB-S59](RB-S59-pod-pending-insufficient-cpu.md) | [S59](../scenarios/DO180-RCA-scenario-bank.md) – new pod Pending for 20 minutes (`Insufficient cpu`: the request is larger than any node can offer) | Scheduling · resources · node-level Linux (Ch 6) | 🟢 | 📋 |
| [RB-S15](RB-S15-permission-denied-writing-cache-directory.md) | [S15](../scenarios/DO180-RCA-scenario-bank.md) – app crashes writing its cache: `Permission denied` (random UID from restricted-v2; directory not writable for group 0) | Pods · SCC · node-level Linux (Ch 3) | 🟢 | 📋 |
| [RB-S61](RB-S61-hpa-targets-unknown-no-cpu-request.md) | [S61](../scenarios/DO180-RCA-scenario-bank.md) – HPA isn't scaling, `TARGETS` shows `<unknown>/60%` (container has no CPU request) | Autoscaling · metrics (Ch 6) | 🟢 | 📋 |
| [RB-S60](RB-S60-pod-pending-node-selector-and-taints.md) | [S60](../scenarios/DO180-RCA-scenario-bank.md) – new pod Pending: `didn't match Pod's node affinity/selector` (nodeSelector matches no node; taints without tolerations) | Scheduling · node labels/taints · node-level Linux (Ch 6) | 🟢 | 📋 |
| [RB-S46](RB-S46-pvc-pending-wrong-storageclass.md) | [S46](../scenarios/DO180-RCA-scenario-bank.md) – PVC stuck in Pending (StorageClass name does not exist / no default class) | Storage · StorageClass · events (Ch 5) | 🟢 | 📋 |
| [RB-S58](RB-S58-readiness-probe-wrong-path-route-503.md) | [S58](../scenarios/DO180-RCA-scenario-bank.md) – pods Running but 0/1 Ready and the Route gives 503 (readiness probe checks a path the app doesn't serve) | Probes · endpoints · Routes · node-level Linux (Ch 4/6) | 🟢 | 📋 |
| [RB-P50](RB-P50-quota-must-specify-limits-no-pods.md) | [P50](../scenarios/DO280-RCA-scenario-bank.md) – Deployment created but no pods appear (`FailedCreate`: the project quota requires explicit requests and limits) | Quotas · admission · node-level contrast (DO280 Ch 6) | 🟡 | 📋 |
| [RB-S11](RB-S11-imagepullbackoff-private-registry-pull-secret.md) | [S11](../scenarios/DO180-RCA-scenario-bank.md) – image from a private registry won't pull (`unauthorized`: pull secret missing or not linked to the ServiceAccount) | Images · registries · pull secrets · node-level Linux (Ch 3) | 🟡 | 📋 |
| [RB-S29](RB-S29-app-bound-to-localhost-service-unreachable.md) | [S29](../scenarios/DO180-RCA-scenario-bank.md) – `curl localhost` works in the pod but the Service and Route give 503 (app bound to `127.0.0.1` instead of `0.0.0.0`) | Pod networking · Services · Routes · node-level Linux (Ch 4) | 🟢 | 📋 |
| [RB-S45](RB-S45-configmap-mounted-over-directory-hides-files.md) | [S45](../scenarios/DO180-RCA-scenario-bank.md) – new pod crash-loops after a ConfigMap was mounted (the volume hides the image's own files in that directory; use `subPath`) | Configuration · ConfigMap volumes · node-level Linux (Ch 5) | 🟢 | 📋 |
