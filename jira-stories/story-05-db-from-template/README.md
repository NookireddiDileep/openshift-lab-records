# Story-05 — Create a database application from an OpenShift template

**Ticket:** KAN-8 · **Template:** `openshift/postgresql-persistent` · **Project:** `story05-db`

## 1. Problem statement

1. Create a database application from an OpenShift template.
2. Access the created database and view the database.

## 2. Detailed description of the problem

An OpenShift **Template** is an object that holds a list of manifests (`objects:`) with blanks (`parameters:`). `oc process` fills the blanks and prints plain manifests; it creates nothing by itself. The output is piped to `oc apply`.

The cluster ships database templates in the `openshift` project. Two choices matter:

| Choice | Option chosen | Why |
| --- | --- | --- |
| Engine | PostgreSQL | Small, standard client (`psql`) |
| Storage | `postgresql-persistent` (not `-ephemeral`) | Data must survive a pod restart. Needs a PVC, so the cluster needs a usable StorageClass |

`postgresql-persistent` has 8 parameters; `POSTGRESQL_USER` and `POSTGRESQL_PASSWORD` are generated if not given. It creates 4 objects: **Secret** (credentials), **Service** (port 5432), **PersistentVolumeClaim**, and a **DeploymentConfig** that runs the `openshift/postgresql:10-el8` image.

## 3. Lab setup with all commands

```bash
oc new-project story05-db          # or: oc project story05-db if it exists
oc get sc                          # nfs-storage exists but is NOT marked (default)
oc get templates -n openshift | grep -i -E 'postgres|mysql|maria'
oc process --parameters postgresql-persistent -n openshift
```

Parameter file (`db.env`, real password not committed):

```text
DATABASE_SERVICE_NAME=storedb
POSTGRESQL_USER=dileep
POSTGRESQL_PASSWORD=<password>
POSTGRESQL_DATABASE=storedb
VOLUME_CAPACITY=1Gi
```

Render, add the StorageClass to the PVC, validate, apply:

```bash
oc process postgresql-persistent -n openshift --param-file=db.env -o yaml > storedb.yaml
vi storedb.yaml                    # PVC spec:  storageClassName: nfs-storage   (same indent as accessModes)
oc apply -f storedb.yaml --dry-run=server
oc apply -f storedb.yaml
oc get pvc storedb                 # Bound
oc rollout latest dc/storedb       # new rollout after the first one timed out (see RCA)
timeout 120 oc get pods -w
oc get pods ; oc get rc ; oc get endpoints storedb
oc extract secret/storedb --to=-
```

Access and view the database (non-interactive, from the bastion):

```bash
P='oc rsh dc/storedb psql -U dileep -d storedb -h localhost -c'
$P '\l'
$P 'CREATE TABLE items (id serial PRIMARY KEY, name text);'
$P "INSERT INTO items (name) VALUES ('ex280');"
$P 'SELECT * FROM items;'
```

Persistence test:

```bash
oc delete pod -l deploymentconfig=storedb
timeout 90 oc get pods -w
$P 'SELECT * FROM items;'
```

## 4. My lab execution summary

1. `oc new-project story05-db` failed with *AlreadyExists*, so the session stayed in an old, deleted project; every create failed with `namespaces "ce010-helm" not found`. Switched with `oc project story05-db`.
2. Found `postgresql-persistent` in `openshift`, read its parameters, and confirmed it creates Secret, Service, PVC and DeploymentConfig.
3. The first apply created the PVC with no StorageClass (none is default), so it stayed Pending.
4. Rendered the template to a file and added `storageClassName: nfs-storage`. The first edit had 3 spaces instead of 4 and failed YAML parsing on the next line; fixed the indent. The PVC then bound.
5. Rollout #1 had already timed out waiting for the pod; `oc rollout retry` was refused because the 600 s window had passed. `oc rollout latest` started rollout #2, which reached 1/1 Ready with endpoints.
6. Connected with `psql`, listed databases, created a table and a row. (A first interactive attempt pasted shell commands into an unfinished SQL statement; redone with `psql -c`.)
7. Deleted the pod twice; the row was still there each time.

## 5. Observations

- `oc new-project` does **not** switch projects when it fails. Every later command ran against the previous project.
- `nfs-storage` has no `(default)` mark, and the template's PVC doesn't name a class, so the claim waited forever: `FailedBinding … no storage class is set`.
- The pod event was `FailedScheduling … pod has unbound immediate PersistentVolumeClaims`: the scheduler won't place a pod whose volume doesn't exist yet.
- The DeploymentConfig deployer waited `timeoutSeconds: 600`, then scaled `storedb-1` to 0 and marked the deployment **Failed**. It does not retry on its own.
- `oc apply` reported `configured`, not `created`: the objects already existed from the earlier run (PVC `creationTimestamp` confirmed it).
- Setting `storageClassName` on the existing PVC was accepted only because the claim was still unbound and had no class; on a bound claim the field is locked.
- `oc rollout retry dc/storedb` produced `RolloutTimeout … failed to create deployer pod`: retry reuses the old ReplicationController, whose time was already up.
- Deleting the pod created `storedb-2-<new>`, not `storedb-3`: the ReplicationController replaced the pod (self-healing), no new rollout.
- Warning on every command: `DeploymentConfig is deprecated in v4.14+` — the shipped template still uses DeploymentConfig.

## 6. Lab results

```text
pvc/storedb          Bound   1Gi   RWO   nfs-storage
rc/storedb-1         0/0     (failed rollout, kept for history)
rc/storedb-2         1/1     (live)
endpoints/storedb    <podIP>:5432
psql \l              postgres, storedb (owner dileep), template0, template1
SELECT * FROM items;  1 | ex280      (same row after 2 pod deletions)
```

## 7. Detailed solution explanation (RCA)

**Root cause:** the PersistentVolumeClaim had no StorageClass and the cluster has no default class, so no volume was provisioned. Without a bound volume the pod could not be scheduled; the DeploymentConfig's deployer timed out after 600 s and rolled back to zero pods.

**Fix:** render the template to a file, set `storageClassName: nfs-storage` on the PVC, apply, then start a **new** rollout (`oc rollout latest`), because a timed-out rollout can't be retried.

**Why the data survives:** PostgreSQL writes to `/var/lib/pgsql/data`, which is the PVC (an NFS volume). A replacement pod mounts the same claim. With `postgresql-ephemeral` the data would live in the container and be lost on the first restart.

**Prevention:** check `oc get sc` before using a persistent template. Either mark a default StorageClass (cluster admin) or set the class in the rendered manifest. Read `oc get events --sort-by=.lastTimestamp` in order: pod → PVC → deployer.

## 8. Learnings

- `oc process` only renders; `oc process … | oc apply -f -` creates. Render to a file when you need to edit before applying.
- `--param-file` keeps values out of shell history and makes the command repeatable.
- After any failed command, check `oc project` before the next one.
- YAML nesting is spaces only; an error "on line N" is often caused by line N-1.
- DeploymentConfig vs Deployment: a DC uses a deployer pod and gives up after `timeoutSeconds`; a Deployment keeps reconciling. DC is deprecated since 4.14 — prefer Deployment for new apps.
- `oc rollout retry` works only inside the timeout window; after it, use `oc rollout latest`.
- In `psql`, the prompt `=>` is ready, `->` means an unfinished statement; Ctrl+C clears it. `psql -c` avoids the problem.
- Deleting a pod tests self-healing; deleting it after writing data tests persistence.
