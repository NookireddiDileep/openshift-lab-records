# Core engineering

First-principles articles on how Kubernetes and OpenShift really work: the problem,
the mechanism that solves it, where that mechanism breaks, and how to prove it on a
cluster. Each article opens with a plain-words layer, so it reads for beginners and
engineers alike.

These are **living articles**, written to be shared on their own: the body of each
article stands alone, and links to the labs in this repository sit in a short
"Hands-on evidence" section at the end.

| ID | Article | What it covers |
|---|---|---|
| [CE-001](CE-001-what-kubernetes-and-openshift-solve.md) | What Kubernetes and OpenShift actually solve, and where they stop | Desired state and control loops; 11 operational problems with mechanism and limits; key default timings; a sale-day walkthrough; what it does not solve; common questions; troubleshooting lens; glossary; official further reading |
| [CE-002](CE-002-day-in-the-life-openshift-platform-engineer.md) | A day in the life of an OpenShift platform engineer | What the platform team owns; daily, weekly, monthly and quarterly work; start-of-shift health check; 7 production incidents with first checks; safe change practice; what makes it senior; mapping from traditional Linux ops |
| [CE-003](CE-003-openshift-objects-from-scratch.md) | OpenShift objects from scratch | What an object is (building-office analogy); the four parts; fields the cluster writes; an object's life cycle; six object families and the two scopes; what OpenShift adds to Kubernetes; the three ways objects connect; exploring offline with `oc api-resources` and `oc explain`; beginner mistakes; self-check; architect view; glossary |
| [CE-004](CE-004-openshift-controllers-from-scratch.md) | OpenShift controllers from scratch | What a controller is (thermostat analogy) and the RHEL bridge; the two rules (objects as the only channel, level-triggered); one command traced step by step; inside a controller (watch, cache, work queue, reconcile); generation, conditions and events; ownership, adoption, garbage collection and finalizers; when controllers fight; where controllers run, leader election and operators; a 9-experiment lab; troubleshooting table; architect view; interview questions; glossary |
| [CE-005](CE-005-ovn-kubernetes-from-scratch.md) | OVN-Kubernetes from scratch | The names in full; a city-roads analogy and a bridge from hand-built container networking; the parts (8 containers per node, interconnect mode); the address plan and MTU; OVN's logical map; five packet walks (same node, across nodes via Geneve, to a Service without kube-proxy, to the internet, in through a Route); NetworkPolicy as ACLs, EgressIP and EgressFirewall; Multus and User-Defined Networks; a 7-step lab with real OpenShift 4.19 results; troubleshooting; architect view; interview questions; glossary |
| [CE-006](CE-006-jsonpath-and-querying-objects.md) | JSONPath and querying objects like an SME | The names in full; a "form with boxes" analogy and a RHEL bridge (awk, grep, cut); the complete grammar; escaping dotted keys; what JSONPath can't do (regex, two-field comparisons, `&&`) and the same problem in four tools; four path languages (kubectl JSONPath, JSON Pointer, JMESPath, jq); 18 operations recipes; an 11-step lab with real OpenShift 4.19 results; break and fix; architect view; interview questions; glossary |
| [CE-007](CE-007-security-context-constraints-from-scratch.md) | Security Context Constraints from scratch | The names in full; a building analogy and a RHEL bridge (systemd settings, setcap, sVirt); where admission sits; every field of `restricted-v2`; where the UID, group 0 and SELinux MCS labels come from; the exact algorithm that chooses an SCC; pinning with `required-scc`; SCCs with Pod Security Admission; granting access as RBAC; a 10-step lab with real OpenShift 4.19 results; break and fix; architect view; interview questions; glossary |
