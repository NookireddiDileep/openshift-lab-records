# Scripts and manifests

Every script lives next to the document that explains it – the folder layout mirrors the repo:

| Folder | Belongs to | Example |
|---|---|---|
| [`DO180/`](DO180/) | Stories in [`stories/DO180/`](../stories/DO180/) – one folder per story ID (OCP-001 … OCP-023) | `DO180/OCP-017/bluegreen.yaml` |
| `DO280/` *(coming)* | Stories in `stories/DO280/` (OCP-024 onwards) | |
| [`runbooks/`](runbooks/) | [Runbooks](../runbooks/README.md) – `break.sh` / `fix.sh` / `verify.sh` per runbook | `runbooks/RB-S18/break.sh` |
| [`rca/`](rca/) | [RCAs](../rca/) | `rca/RCA-003/route-triage.sh` |

**Run them from the repo root**, in your own project – the runbook scripts refuse to run in `default`, `openshift-*` or `kube-*`:

```bash
git clone https://github.com/NookireddiDileep/openshift-lab-records.git && cd openshift-lab-records
oc new-project rb-lab
./scripts/runbooks/RB-S18/break.sh     # cause the fault
./scripts/runbooks/RB-S18/verify.sh    # see it
./scripts/runbooks/RB-S18/fix.sh       # fix it
```

Stories without a folder here (OCP-005, OCP-008, OCP-015) were done with console steps or one-off commands shown in the story itself.
