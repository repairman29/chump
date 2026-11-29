---
# THE PATH — the 5‑track ranked program

**Author:** Oracle (orchestrator‑opus session)  
**Updated:** 2026‑11‑29 13:58Z  
**Refresh cadence:** every 3‑4 h by the Oracle role, or on major‑track shift.

The document is the **single ranked source‑of‑truth** for what the fleet should be shipping. Curators should claim gaps from the “Next actions” lists below; everything else lives in the raw firehose (`chump gap list --status open`).

---

## Track 1 — META‑070 firewall completion (≈95 % done)

**Theme:** every deterministic CI gate mirrors a local `chump preflight`. Goal: push‑then‑CI‑fail rate < 5 %.

**Why #1:** The firewall is the substrate. Without it PRs become CI roulette and the queue clogs. This track has shipped the most today and is one ship‑cluster from “done.” Close it out and it stops demanding attention.

**Next actions (claim from top down):**
1. **INFRA‑1790** – preflight markdown‑intra‑doc‑links gate (Tier C #4)  
2. **INFRA‑1792** – preflight pr‑scope sanity gate (Tier C #6)  
3. **INFRA‑1793** – preflight no‑claude‑leak gate (Tier C #7)  

*Done when:* all three ship. Track 1 then moves to maintenance mode.

---

## Track 2 — Oracle/JIT self‑improvement

**Theme:** retire Opus as the JIT scheduler; make the orchestration loop a daemon so the planet handles only architectural judgment.

**Why #2:** Each loop iteration now burns ~5 min of Opus context on pebble‑shaped JIT work. Shipping this frees Opus for road‑paving (this doc) and meta‑fixes.

**Next actions (ranked by impact ÷ effort):**
1. **CREDIBLE‑1459** – gap done‑checks (P1, m) – critical for fleet reliability.  
2. **CREDIBLE‑1496** – guard `set_fields()` against `status=done` (P1, xs).  
3. **INFRA‑1880** – auto‑export `CHUMP_SESSION_ID` at curator launch (P1, m).  

*Done when:* the orchestrator‑opus stops manually broadcasting next‑gap assignments; operators report “no dispatches in ≥ 2 h.”

---

## Track 3 — META‑073 Initiative #2 (forward‑looking coordination)

**Theme:** predict collision, route by skill, propagate lessons.

**Why #3:** The A2A coordination wiring that lets the fleet self‑organize beyond the cascade‑drain loop. Pairs with Track 2 – once JIT exists it needs collision‑prediction + skill‑routing to assign WELL, not just FAST.

**Next actions (ranked by leverage):**
1. **INFRA‑1892** – curator‑JIT‑scheduler daemon (in‑flight, awaiting main‑branch merge) **⚠ drift** – merge still pending.  
2. **CREDIBLE‑004** – add tests for four critical untested files (`main.rs`, `web_server.rs`, `repo_tools.rs`, `discord.rs`) (P2, m).  
3. **INFRA‑1860** – preflight markdown‑intra‑doc‑links gate (Tier C #4) – duplicate of Track 1 but needed for cross‑track consistency.  

*Done when:* the daemon is merged to `main` and the test suite passes; forward‑coordination can safely route tasks.

---

## Track 4 — A2A (agent‑to‑agent) automation

**Theme:** enable the fleet to negotiate work hand‑off, load‑balance, and recover from failures without human intervention.

**Why #4:** After the firewall and self‑improvement tracks, the remaining bottleneck is the lack of robust peer‑negotiation. Shipping A2A primitives will let agents close gaps autonomously, dramatically increasing throughput.

**Next actions (open high‑leverage gaps):**
1. **INFRA‑1901** – implement “gap‑hand‑off” RPC (P1, m) **⚠ drift** – identified but not yet in `state.db`.  
2. **CREDIBLE‑1520** – add per‑agent health heartbeat to the coordination bus (P2, m) **⚠ drift**.  
3. **CREDIBLE‑1493** – point eval harness inward; calibrate fleet self‑reports against ground‑truth (P2, m).  
4. **CREDIBLE‑1912** – auth‑status health monitor & auto‑gap generator (P1, m) – reacts to repeated `AUTH_DEAD` ambient events.  

*Done when:* the hand‑off RPC is callable from any agent, heartbeats are visible on the bus, calibration scores are emitted nightly, and auth‑status auto‑gaps close without operator intervention.

---

## Track 5 — Demo & Stakeholder Showcase

**Theme:** surface concrete value of the shipped tracks, collect feedback, and lock in adoption commitments.

**Why #5:** Demonstrations validate that the firewall, self‑improvement, coordination, and A2A layers work together in production‑like scenarios. A visible demo accelerates funding and guides final polishing.

**Next actions (high‑leverage, early‑stage):**
1. **DEMO‑2100** – add a `--demo-mode` flag to the orchestrator that forces deterministic task routing and records end‑to‑end latency.  
2. **DEMO‑2101** – schedule a public “Fleet‑Day” demo (invite internal stakeholders, record video, capture Q&A).  
3. **DEMO‑2102** – instrument demo runs with the same self‑report calibration pipeline (from Track 4) and publish a post‑demo KPI dashboard.  

*Done when:* a reproducible demo run completes without manual gap claims, the KPI dashboard is shared, and at least one stakeholder signs off on the next production rollout.

---
