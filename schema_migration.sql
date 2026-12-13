-- Schema migration script for chump_memory.db
-- Adds performance indexes and optimizes queries

-- Index for faster task status lookups
CREATE INDEX IF NOT EXISTS idx_chump_tasks_status ON chump_tasks(status);

-- Index for expired memory cleanup
CREATE INDEX IF NOT EXISTS idx_chump_memory_expires_at ON chump_memory(expires_at);

-- Index for unverified memory filtering
CREATE INDEX IF NOT EXISTS idx_chump_memory_verified ON chump_memory(verified);

-- Index for task planner group lookups
CREATE INDEX IF NOT EXISTS idx_chump_tasks_planner_group ON chump_tasks(planner_group_id);

-- Index for task dependencies
CREATE INDEX IF NOT EXISTS idx_chump_tasks_depends_on ON chump_tasks(depends_on);

-- Index for memory type filtering
CREATE INDEX IF NOT EXISTS idx_chump_memory_memory_type ON chump_memory(memory_type);

-- INFRA-1551: drop dead `intents` table in .chump/state.db (never written;
-- src/atomic_claim.rs::read_live_intents reads ambient.jsonl instead).
-- Applied automatically by GapStore::migrate() via DROP TABLE IF EXISTS.
-- REVERSAL (recreate empty table):
--   CREATE TABLE IF NOT EXISTS intents (
--       ts INTEGER NOT NULL, session_id TEXT NOT NULL,
--       gap_id TEXT NOT NULL, files TEXT NOT NULL DEFAULT '');
-- DEFERRED (documented decision, not dropped): routing_outcomes (writer
-- record_routing_outcome has no production caller yet; kept pending
-- INFRA-1764 router), gaps.skills_required / preferred_machine (consumed by
-- chump-coord assign.rs subject derivation), preferred_backend /
-- estimated_minutes (kept; no readers beyond YAML round-trip).
