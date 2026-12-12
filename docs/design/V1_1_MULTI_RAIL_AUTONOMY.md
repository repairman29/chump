---
doc_tag: design
owner_gap: RESILIENT-2438
last_audited: 2026-12-12
---

# v1.1 Design Spec — Hardened Multi-Rail Autonomy

## Purpose

Chump v1.0 established the sovereign Rust control plane: pre-commit path/symbol leases, proof-of-merge verification, and a 40-slot provider cascade across subscriptions, API keys, and local `$0` endpoints.

**v1.1 (Week 5)** hardens unattended multi-rail execution around four deterministic invariants so parallel workers sustain throughput without stalling on shared rate-limit buckets, leaking disk space across ephemeral worktrees, or looping on unstructured PR feedback.

---

## Implementing Gaps (Dependency Order)

### 1. Quota-Group Cooldowns (`gemini` vs `3p`) & 80% Pre-Emptive Failover — `RESILIENT-2438` (`P1`, `m`, `NODE-SHIPS`)

**Problem.** `DispatchBackend::Agy` (`src/dispatch_model_defaults.rs`) currently models the Antigravity harness as a single cooldown bucket and reacts only after hitting upstream HTTP `429` errors. In practice, multi-provider CLI harnesses split quotas by model family (first-party `gemini` vs. third-party `3p` models such as Claude/GPT). Cooling the entire backend on one model's rate limit stalls eligible models and wastes paid quota windows.

**Design.**
- Key cooldowns by `(account_id, quota_group)` where `quota_group ∈ {gemini, 3p, all}`:
  - `gemini`: `gemini-*`, `gemma-*`
  - `3p`: `claude-*`, `gpt-*`, `o1`/`o3`/`o4`
  - `all`: unknown/unclassified models
- Add opt-in, best-effort usage-window readers (`agy -p /usage` and Claude Code status-line/usage telemetry where enabled) to detect `>= 80%` window utilization and spill new dispatches to the next eligible slot *before* mid-task `429` failure.
- **Invariant (`CREDIBLE-1721`):** Quota telemetry may only *route or spill over* across eligible slots — it must never demote or block work, and a missing/failing usage probe degrades cleanly to standard reactive failover.

**Acceptance Criteria.**
1. Unit tests prove a `3p` cooldown never blocks `gemini` model selection and vice versa.
2. Router triggers proactive failover to the next eligible slot when active window utilization `>= 80%` before receiving HTTP `429`.
3. Missing or failed `/usage` probes degrade cleanly with zero dispatch blocking (honoring `CREDIBLE-1721`).
4. `cargo test` passes for provider routing and `agy` harness modules.

---

### 2. Pre-Warmed Fixed-Slot Worktree Pool — `ZERO-WASTE-191` (`P1`, `m`, `PHASE-R`)

**Problem.** `src/dispatch.rs` and `src/spawn_worker_tool.rs` spawn fresh ephemeral `git worktree add` checkouts per dispatch. That causes recurring branch-already-checked-out collisions, missing shared `target/` symlinks, and unbounded 5–9 GB per-worktree build directories (`RESILIENT-243`, `RESILIENT-1635`, `RESILIENT-1641`, `RESILIENT-2351`, `INFRA-8593`).

**Design.**
- Maintain a configurable fixed-size pool (default `2–3` slots) under `[fleet] worktree_pool_dir` and `worktree_pool_slots` in `~/.chump/config.toml`.
- Acquire a slot atomically with a lease lockfile, reset the index/working tree cleanly to `origin/main` (or the target PR ref) in `<2s`, verify the shared `target/` symlink points to the configured shared Cargo target directory, and release on completion or crash-TTL expiry.
- **Supersedes:** `RESILIENT-243`, `RESILIENT-1635`, `RESILIENT-1641`, `RESILIENT-2351`, and `INFRA-8593`.

**Acceptance Criteria.**
1. Configurable worktree pool root and max slot count in `config.toml` with atomic slot lease/release.
2. Acquiring a warm slot resets branch/index cleanly in `<2s` and guarantees the shared `target/` symlink exists.
3. Fixed slot cap prevents concurrent dispatches from creating unbounded `target/` directories.
4. Unit and integration tests verify slot acquisition, crash recovery/release, and zero leftover detached branches.

---

### 3. Batched Line-Anchored Review Checklist & Stateful Auto-Merge Gate — `CREDIBLE-1744` (`P1`, `s`, `PHASE-R`)

**Depends on:** `EFFECTIVE-1971` (shipped)

**Problem.** `src/dispatch_repair.rs` (`EFFECTIVE-1971`) already pins repair briefs to the exact gate call sites in the latest `VERDICT: CHANGES REQUIRED` comment, but findings are not persisted as stateful per-finding IDs across pushes. Unresolved items can drift across commits without deterministically gating `chump ship --auto-merge`.

**Design.**
- Serialize independent review findings with a stable `finding_id`, `file`, `line_span`, `severity`, and `state ∈ {open, resolved}`.
- Deliver all `open` findings to repair workers as a single coherent, line-anchored batch prompt instead of individual comment churn.
- Gate `chump ship --auto-merge` deterministically: merge is refused whenever `>= 1` finding remains `open` on current `HEAD`, and unlocks automatically once verified resolved.

**Acceptance Criteria.**
1. Review verdicts serialize findings with stable ID, file path, line span, and open/resolved state.
2. Repair dispatch receives all unresolved findings in a single batched prompt.
3. `chump ship --auto-merge` deterministically refuses merge whenever `>= 1` finding remains unresolved on current `HEAD`.
4. Unit tests cover finding persistence across force-push/new commits and auto-merge unlock once all findings resolve.

---

### 4. Typed Worker Receipt (`infra_failed` vs `completed_with_findings`) & `--retry-of` — `EFFECTIVE-1972` (`P2`, `s`, `PHASE-R`)

**Depends on:** `ZERO-WASTE-191`

**Problem.** Worker completions currently collapse environment/infrastructure failures (disk floor, missing auth, tool crash) and completed runs that uncovered genuine test or audit failures into generic non-zero exits, and retries discard partial progress in the worktree.

**Design.**
- Define a typed worker receipt enum:
  - `succeeded` — task completed and verified clean
  - `completed_with_findings` — worker ran to completion and surfaced concrete test/review/audit findings (payload lists findings + `files_modified`)
  - `infra_failed` — execution environment failure (permissions, disk floor, network/tool crash)
- Add `chump dispatch --retry-of <dispatch-id>` to re-enter the prior warm worktree slot when intact, preserving partial edits instead of starting from scratch.
- Emit the typed receipt on ambient events and JSON CLI output so upstream orchestrators can route `infra_failed` to infrastructure self-healers and `completed_with_findings` back to code repair workers automatically.

**Acceptance Criteria.**
1. Worker receipt schema distinguishes `succeeded`, `completed_with_findings`, and `infra_failed` with structured `files_modified` and diagnostic payload.
2. `chump dispatch --retry-of <dispatch-id>` re-acquires the prior worktree slot when intact and preserves dirty progress.
3. Ambient events and JSON output emit the typed outcome for deterministic external routing.
4. Unit tests verify schema serialization and `--retry-of` slot re-entry.
