---
# THE PATH — the 5‑track ranked program

**Author:** Oracle (orchestrator‑opus session)  
**Updated:** 2026‑12‑04 17:59Z  
**Refresh cadence:** every 3‑4 h by the Oracle role, or on major‑track shift.

The document is the **single ranked source‑of‑truth** for what the fleet should be shipping. Curators should claim gaps from the “Next actions” lists below; everything else lives in the raw firehose (`chump gap list --status open`).

---

## Track 1 — META‑070 firewall completion (≈95 % done)

**Theme:** every deterministic CI gate mirrors a local `chump preflight`. Goal: push‑then‑CI‑fail rate < 5 %.

**Why #1:** The firewall is the substrate. Without it PRs become CI roulette and the queue clogs. This track is one ship‑cluster from “done.” Close it out and it stops demanding attention.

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
1. **CREDIBLE‑1459** – gap done‑checks (P1, m) – persistent outcome verification; critical for fleet reliability.  
2. **CREDIBLE‑1496** – guard `set_fields()` against `status=done` (P1, xs) – prevents accidental manual closure.  
3. **INFRA‑1880** – auto‑export `CHUMP_SESSION_ID` at curator launch (P1, m) – improves traceability for downstream gaps.  

*Done when:* the orchestrator‑opus stops manually broadcasting next‑gap assignments; operators report “no dispatches in ≥ 2 h.”

---

## Track 3 — META‑073 Initiative #2 (forward‑looking coordination)

**Theme:** predict collision, route by skill, propagate lessons.

**Why #3:** The A2A coordination wiring that lets the fleet self‑organize beyond the cascade‑drain loop. Pairs with Track 2 – once JIT exists it needs collision‑prediction + skill‑routing to assign WELL, not just FAST.

**Next actions (ranked by leverage):**
1. **INFRA‑1892** – curator‑JIT‑scheduler daemon (in‑flight, awaiting main‑branch merge) **⚠ drift** – resolve merge conflict before promotion.  
2. **CREDIBLE‑1493** – PHASE‑R R7: point the eval harness inward (P2, m) – adds ground‑truth probes & calibration scores to all self‑reports.  
3. **CREDIBLE‑004** – add tests for four critical untested files (`main.rs`, `web_server.rs`, `repo_tools.rs`, `discord.rs`) (P2, m).  

*Done when:* the daemon is merged to `main`, the calibration job runs nightly and publishes scores, and the test suite passes.

---

## Track 4 — A2A (agent‑to‑agent) automation

**Theme:** enable the fleet to negotiate work hand‑off, load‑balance, and recover from failures without human intervention.

**Why #4:** After the firewall and self‑improvement tracks, the remaining bottleneck is the lack of robust peer‑negotiation. Shipping A2A primitives will let agents close gaps autonomously, dramatically increasing throughput.

**Next actions (open high‑leverage gaps, ranked by impact & urgency):**
1. **CREDIBLE‑1912** – auth‑status health monitor & auto‑gap generator (P1, m) – reacts to repeated `AUTH_DEAD` probes seen in the latest ambient events.  
2. **INFRA‑1901** – implement “gap‑hand‑off” RPC (P1, m) **⚠ drift** – identified but not yet persisted in `state.db`.  
3. **TBD‑A2A‑001** – design A2A back‑pressure protocol (P2, m) – prototype needed before full hand‑off implementation.  

*Done when:* health monitor auto‑files gaps, the RPC is persisted and callable, and the back‑pressure protocol is documented and covered by unit tests.

---

## Track 5 — Demo & stakeholder showcase

**Theme:** surface concrete, ship‑ready demonstrations that prove each track’s value to external stakeholders.

**Why #5:** Visibility drives investment and adoption. A rotating demo pipeline keeps leadership informed and the fleet motivated.

**Next actions (ranked by stakeholder impact):**
1. **DEMO‑2026‑12‑A** – “Firewall‑to‑A2A” end‑to‑end video (P2, s) – stitch together tracks 1‑4 into a 3‑minute showcase.  
2. **DEMO‑2026‑12‑B** – live “self‑improvement metrics” dashboard (P2, s) – expose done‑check pass rates and calibration scores.  
3. **DEMO‑2026‑12‑C** – stakeholder Q&A session (P3, m) – collect feedback for next‑cycle prioritisation.  

*Done when:* the demo assets are published to the internal showcase repo, the dashboard is publicly viewable, and the Q&A minutes are archived.
