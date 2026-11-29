# AL-XXX: <Lab title>

| Level | Area | Tier | OpenShift version | Exam link | Time box | Status |
|---|---|---|---|---|---|---|
| L1 / L2 / L3 | e.g. Network security | T1 / T2 / T3 / T4 | output of `oc get clusterversion` | e.g. EX280 / EX380 / none | e.g. 30 min to root cause | ⚪ / 🟡 / ✅ |

> **Ticket (how a user reported it):** "…"

## 1. Problem statement
One or two sentences: what is broken or what must be built, in plain words.

## 2. Detailed description of the problem
What the user sees, the business impact, what was already tried, and the environment.

## 3. Lab setup with all commands
Everything needed to reproduce it in my own project (objects named `al-xxx-*`), step by step.

```bash
oc new-project al-xxx-demo
# ...
```

### Break it (failures injected)
| # | What I broke | How (command or change) | Symptom I expected |
|---|---|---|---|
| 1 | | | |
| 2 | | | |

## 4. My lab execution summary
What I did, in order, in plain words, with the time each part took.

## 5. Observations
What I saw at each step: events, logs, `oc get` / `oc describe` output (sanitised), and what each one told me.

## 6. Lab results
Final state, the verification commands and their output.

## 7. Detailed solution explanation (RCA)
For each injected failure:
- **Symptom:**
- **Data collected:**
- **Root cause:**
- **Why it happened:**
- **Fix:**
- **How I verified it:**
- **Prevention:**
- **Time to root cause:**

## 8. Learnings
3–5 short points, including the commands I'd reach for first next time.

## 9. Architect view
- **At scale:** how I would handle this for 50 clusters or many teams.
- **Options considered:** A vs B vs C.
- **Decision and reason:**
- **Risks and what I would monitor:**
- **Interview answer (2 minutes):** symptom → data collected → root cause → fix → prevention.

## Cleanup
```bash
oc delete project al-xxx-demo
```

## References
Official documentation pages used (version-specific links).
