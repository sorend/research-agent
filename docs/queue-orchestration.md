# Queue-minded orchestration for long-running research agents

Research note, 2026-12-24. Question: on top of the `research-agent` image and the
already-installed agent-sandbox controller, what should provide *"submit work from
outside → something spawns agents from a queue → agents can enqueue follow-up jobs →
runs for hours/days unattended with results collected"*?

Status: **research only, no choice made.** Recommendation up front: build the small
queue+dispatcher design (§3) first; graduate to a durable-execution engine (§4/§5)
only when specific pains appear (§9).

## 1. Requirements and assumptions

- Single tenant, personal K3s cluster (mixed amd64 + one arm64 node), GitOps-managed
  via Argo CD. No multi-tenancy, no public exposure expected.
- Submit work **from outside** the sandbox (workstation), without an interactive TTY.
- Tasks run **hours to days**, unattended; a node/pod restart must not silently lose
  the job (the in-flight agent *process* will die — see §8 — but the job must be
  resumable from durable state).
- **Recursive enqueue:** an agent working a problem may spawn follow-up jobs
  (sub-problems, experiments, paper sections) that go back onto the same queue,
  with loop protection (depth/budget caps).
- Results are durable artifacts: git commits/branches/PRs are the preferred sink
  (already have `GH_TOKEN` in-sandbox), files on the job's PVC second.
- Human steering valued: inspect status/logs, cancel, nudge/resume with extra input.
- Operational burden matters: this is a homelab control plane, not a managed service.

## 2. What agent-sandbox does and does not give you

Installed here: `kubernetes-sigs/agent-sandbox` v1.0.14 (CRDs `Sandbox`,
`SandboxTemplate`, `SandboxWarmPool`, `SandboxClaim`, all `v1beta1`; controller
running, zero resources so far). It provides the **execution substrate**: a
declarative, singleton, stateful Pod with stable identity, per-sandbox PVC from
`volumeClaimTemplates`, `operatingMode: Running|Suspended` (stop pod, keep PVC),
`shutdownTime` TTLs, and — the genuinely queue-like piece — **warm pools**: a
`SandboxWarmPool` pre-starts sandboxes from a template and a `SandboxClaim`
atomically adopts one, avoiding image-pull/start latency per job.

It has **no job queue, no retries/acks, no task graph, no timers/human signals, and
no visibility UI**. "Submit work" today means creating a `Sandbox`/`SandboxClaim`
object or exec'ing into a running pod. Everything in §3–§7 is a way to add the
missing queue/orchestration layer, using agent-sandbox (or plain Jobs) as the
execution substrate.

## 3. Option A — Queue + dispatcher on top of agent-sandbox (recommended first step)

### Shape

```
you (workstation)                dispatcher (Deployment, Python)        sandbox (per job or pooled)
  enqueue job ─▶ queue ─▶ claim/for-update ─▶ create/claim Sandbox ─▶ exec pi -p / opencode run
                    ▲                                │                         │
                    └──── agent enqueue helper ◀─────┴─── completion marker + git push ◀──┘
                                                        ack / retry / dead-letter
```

- **Queue substrate.** Two equally workable choices at personal scale:
  - *Postgres* on the existing CNPG operator: a `jobs` table, claimed with
    `SELECT … FOR UPDATE SKIP LOCKED`, lease column + heartbeat. Zero new systems.
  - *Redis Streams* with a consumer group: native ack/redelivery/pending-entry
    semantics, but adds a Redis deployment to operate (the `argocd-redis` instance
    in-cluster is Argo CD's internal one — not reusable).
  Redis only wins if job rates or streaming inspection ever matter; they don't yet.
- **Dispatcher** (one small Python Deployment in the research namespace, SA with
  RBAC limited to `sandboxes`/`sandboxclaims`/`pods/exec` in that namespace):
  pops jobs up to a concurrency cap, creates or claims a sandbox, execs the agent
  headless with the prompt (from a file on the PVC), polls the completion marker
  and process liveness, verifies artifacts (e.g. the pushed branch exists), then
  acks. Failures: release lease and retry with backoff; after N attempts,
  dead-letter (`state='dead'`) for manual inspection. A dispatcher restart is
  harmless — leases expire and jobs resume; ack **only after** the artifact check.
- **Agent enqueue helper:** a tiny CLI baked into the research image
  (`enqueue-job` reading a JSON job spec from stdin/file) so agents can submit
  follow-ups without holding broad credentials. Give it a narrowly-scoped identity
  (Postgres role that can only `INSERT` jobs / Redis ACL limited to `XADD` on the
  job stream) — never the dispatcher's, and never Kubernetes SA tokens. The helper
  validates the schema (depth, budget, parent id) before enqueueing.
  Loop protection is mandatory: `depth` and a token/cost budget per job tree,
  checked at enqueue time, plus a dedup/idempotency key per job.
- **Sandbox lifecycle per job:** *Sandbox-per-job* (fresh PVC each time, delete
  after artifact verification) gives clean isolation and parallels trivially, at
  image-pull/PVC-provision cost. *Warm-pool claim* amortises startup (image is
  2.33 GB unpacked) for bursty submission, at the cost of scrubbing state between
  claims. For long research tasks, per-job sandboxes with `shutdownPolicy: Retain`
  until collection, then delete, is the simpler mental model.
- **Job schema** (minimum): `id` (idempotency key), `parent_id`, `depth`,
  `prompt` (or PVC path to prompt file), `repo` + ref to work on,
  `model`/`agent` selection, `budget` (max wall-clock, max attempts),
  `state` (`queued|leased|running|succeeded|failed|dead`), `lease_expires_at`,
  `sandbox_name`, `created_at`, `result_ref` (branch/PR/commit).

### Trade-offs

Pros: no new control plane to upgrade; every moving part is code you can read;
persistence semantics are explicit and auditable in one table/stream; the
sandbox-running code is identical to what Temporal/DBOS activities would call
later. Cons: no timers, signals, or workflow history — you build status/steering
yourself (a `status` view over the jobs table plus exec is usually enough);
retry/resume correctness is on you (idempotent prompts, session `--continue`,
commit-early discipline); the enqueue helper is a trust boundary you must design.

## 4. Option B — Temporal (durable execution engine)

Self-hosted via the official Helm chart (server components: frontend, history,
matching, server worker, UI; **you provide the database** — CNPG Postgres fits —
plus schema management and sequential minor-version upgrades). You model each
research problem as a *workflow*; a worker Deployment (Python SDK) polls a task
queue. Activities do the I/O: claim/create the sandbox, run `pi -p`/`opencode run`
attached via exec while heartbeating, verify artifacts. Follow-ups are **child
workflows** (independent history, timeout, retries); you steer running work with
**signals/timers/queries** from the CLI or UI; state survives worker and node
restarts by replay.

The subtlety: hanging an activity on an external agent process for hours means a
worker death re-runs/must resume that activity — the activity must be idempotent
(check for the completion marker/session before re-exec'ing). Temporal gives you
exactly-once *workflow logic*, not exactly-once side effects.

Pros: the strongest durability/human-steering/audit story; months-long workflows
with `continue-as-new`; mature UI and SDKs; multiple production agent systems use
this shape. Cons: a real control plane to operate and upgrade on a homelab;
deterministic-workflow programming model to learn; a `Temporal` shaped hammer for
what may remain a simple queue for a long time.

## 5. Option C — DBOS (durable execution as a library)

Same durability ideas as Temporal — durable queues with concurrency/rate limits,
timeouts, priorities, deduplication; durable sleep/cron; notifications that pause
a workflow until a message arrives; crash recovery from the last completed step —
but implemented as a **library inside your worker application backed directly by
Postgres**, with no separate orchestration server. Self-hosted Conductor (optional)
adds the dashboard/cancel/resume operations view.

Mapping to this problem is nearly identical to Temporal (workflow = problem,
step/activity = sandbox run, enqueue = starting a workflow with a parent id), but
the operational footprint is "your existing CNPG database + one worker Deployment".
Cons: workflow code lives in-process (deterministic-step discipline still applies,
including the idempotent long-activity caveat above); you lose clear visibility
into internals compared with Temporal's history model; Conductor is the commercial
tier if you want the polished ops view (library alone works standalone).

This is the most interesting middle ground: durable-execution semantics without
operating Temporal's server cluster.

## 6. Option D — Argo Workflows (pipelines)

Submit `Workflow` CRs; the controller runs DAG/steps as Pods, with retries,
artifact passing, cron/entrypoint triggers, and a good UI. Recursive behaviour
means an agent step submitting new workflows via API token from inside the pod —
workable but clunky, and workflow-object TTL/GC fights multi-day lifetimes.
**Fit:** deterministic multi-step pipelines (fetch data → run experiment script →
compile paper → publish) where agent steps are one stage among many installed
binaries. **Non-fit:** long-lived interactive agent sessions as the primary unit.
Not currently installed (only Argo CD is).

## 7. Variants and adjacent pieces

- **KEDA** (`ScaledJob`/`ScaledObject` on Redis/Postgres depth): spawns a plain
  k8s `Job` per queue item instead of a dispatcher creating sandboxes. Attractive
  for *short, stateless, fire-and-forget* agent runs; loses warm pools, per-job
  PVCs tied to a Sandbox identity, and suspend/resume. Treat as an alternative
  substrate for Option A, not a separate design. Not installed (would be a Helm
  add via Argo CD).
- **Pi Durable** (`@earendil-works/pi-durable`, experimental, JS runtime):
  durable *agent* layer rather than infra queue — checkpointed tasks/sessions,
  durable sleeps/signals, multiple conversations under one harness, pluggable
  storage (memory/SQLite/JSONL). It solves "agent process died, resume the
  conversation" inside a worker you write; it does not give you queueing,
  scheduling, or k8s spawning. Complementary to §3–§5 if you standardise on Pi,
  at the price of running a Node/Bun worker (the sandbox image ships the Pi
  standalone binary, no Node).
- **LangGraph-style in-worker graphs:** durable checkpoints in Postgres and
  interrupt/resume inside your own orchestrator worker. Reasonable if the
  orchestration logic itself is an LLM graph rather than a job lifecycle;
  otherwise it's Option A/C with extra framework.
- **Kueue:** quota/priority-aware *scheduling* for batch Jobs. It is not a task
  queue, has no agent/task-graph semantics, and solves a problem (cluster-wide
  fair sharing) this setup does not have. Skip.

## 8. Failure modes any design must answer

- **Pod/node restart mid-task:** the agent process dies with the pod (no process
  checkpointing; agent-sandbox "suspended" ≠ hibernated processes). Job state,
  prompt, session id, and work products must be on the PVC/git so the job resumes
  (`pi --continue`, `opencode run --continue/--session <id>`) instead of restarting
  blindly — and re-running a prompt must be idempotent.
- **Duplicate execution:** leases/visibility timeouts + idempotency keys; ack
  strictly after artifact verification.
- **Runaway recursion:** depth cap, per-tree budget, dedup key per logical job;
  enforce in the enqueue path, not by trusting agents.
- **Claim/lease leaks:** dispatcher crashes after claiming a sandbox — reconcile
  loop (`state='running'` with expired lease and dead sandbox → requeue or collect).
- **Cost blowouts:** explicit model per job, wall-clock and attempt caps, queue
  concurrency cap sized to the cluster (remember the arm64 node is a Pi).
- **Credential blast radius:** agents generate/execute code. Enqueue-only
  credentials in-sandbox; dispatcher SA scoped to one namespace; provider/`GH_TOKEN`
  secrets only where the agent runs. No kubeconfig in the sandbox.

## 9. Comparison

| | A: queue+dispatcher | B: Temporal | C: DBOS | D: Argo Workflows |
|---|---|---|---|---|
| New infra to operate | none (Postgres exists) or Redis | Temporal server cluster + DB schema mgmt | none (Postgres exists) | Argo controllers + UI |
| Queue semantics | yours (leases/acks/DLQ) | task queues, built-in | queues w/ limits/priority/dedup | workflow objects |
| Recursive enqueue | helper CLI → insert job | child workflows | start workflow w/ parent | submit workflow via API |
| Human steering | exec patching + status queries | signals/updates/UI | notifications + API/Conductor | pause/resume workflow UI |
| Durability story | job state durable; logic is yours | replayable history | checkpointed steps | pod specs in etcd (TTL'd) |
| Long (days) agent runs | natural (process in sandbox) | activity must be idempotent/resumable | same caveat as Temporal | fights TTL/GC |
| Learning curve | low | high | medium | medium |
| Fit today | **start here** | if signals/timers/audit become needs | if A outgrows hand-rolled semantics but Temporal ops are too much | if work becomes pipelines |

## 10. Staged recommendation

1. **Phase 1 (build next, when ready):** Option A with Postgres queue, per-job
   `Sandbox`es, `enqueue-job` helper in the image, job-tree budget/depth caps,
   results via git push. Reuse: the existing image, the validated
   `SandboxTemplate` pod spec, CNPG.
2. **Decision gate:** move orchestration logic into DBOS (C) or Temporal (B) only
   when you hit a concrete pain Phase 1 can't answer cleanly — e.g. needing
   durable timers ("check back in 3 days"), human approval pauses, or a
   trustworthy audit trail across hundreds of jobs. The activity/step that runs a
   sandbox carries over verbatim.
3. **Revisit Argo Workflows (D)** only if the workload shape changes from
   agent-led research tasks to deterministic pipelines.

## 11. Open questions to settle before Phase 1

- Postgres queue vs Redis Streams (default: Postgres — already operated).
- Submission UX from the workstation: CLI wrapper over `kubectl`/psql, or a tiny
  HTTP submit endpoint (then: auth via Tailscale identity, never public).
- Where results canonically live: branch/PR per job in the research repo?
  Naming convention so collection is mechanical.
- Notification on completion/failure: webhook (your existing gosmee/webhook
  infra), mail, or just polling + a local `watch` script?
- Concurrency cap and node placement (avoid the Pi for heavy compiles?),
  per-job resource requests for the Sandbox pod.
- Human-in-the-loop expectations: fire-and-forget vs approve-before-expensive-runs.

## References

- agent-sandbox: https://agent-sandbox.sigs.k8s.io/docs/ (warm pools, claims, lifecycle)
- Temporal self-hosting / Helm: https://docs.temporal.io/self-hosted-guide , https://helm.temporal.io
- DBOS: https://www.dbos.dev , https://docs.dbos.dev (queues, durable workflows on Postgres)
- Argo Workflows: https://argoproj.github.io/argo-workflows/
- KEDA: https://keda.sh/docs/ (`ScaledJob` queue triggers)
- Pi Durable: https://pi.dev/durable (experimental durable agent harness)
- Kueue (for contrast): https://kueue.sigs.k8s.io/
