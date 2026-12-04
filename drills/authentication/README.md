# Authentication and authorization drills

Hands-on drills on OpenShift logins and permissions – identity providers, users, groups, RBAC – on a real OpenShift 4.19 cluster with a shared LDAP provider, so every change is made **additively** and verified as the real user. Same eight sections as the [network drills](../networking/README.md).

## The path these drills cover

```text
 user ── oc login ──► OAuth server (oauth-openshift pod)
                        │  identity providers in oauth/cluster:  corp-ldap · lab-htp (HTPasswd Secret)
                        ▼
               User + Identity (created on first login) ─────────── AU-01  deleted user re-created
                        ▼
               token → groups (Group objects) ───────────────────── AU-01  new group not on old token
                        ▼
               RBAC: RoleBinding / ClusterRoleBinding → allowed / Forbidden
```

## The drills

| ID | Drill | What you see | Root cause | Key lesson |
|---|---|---|---|---|
| [AU-01](AU-01-deleted-user-came-back.md) | The deleted user who came back | `can-i` yes but real user Forbidden; deleted user logs in again with a new UID | Old token without the new group; OAuth pod not yet reloaded when the user was deleted | Test as the real user with a fresh login (`oc auth whoami`); delete users in order – file, wait for the roll, prove login fails, then User/Identity |

Related: [DO280 scenario bank – Ch 3](../../scenarios/DO280-RCA-scenario-bank.md#ch-3--authentication-and-authorization) · [L2/L3 operations playbook](../../reference/L2-L3-operations-playbook.md).
