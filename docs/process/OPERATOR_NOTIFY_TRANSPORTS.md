# Operator notify transports — default + fallback ladder (RESILIENT-270)

Fleet-to-human messages go through `scripts/coord/lib/notify-operator.sh`
(pure bash + curl; no Cargo compile-time gates, no `chump` binary). Only *replies from a
human* need the opt-in `--features discord` gateway.

## Selection is runtime config, not a compile-time choice

`CHUMP_NOTIFY_TRANSPORTS` (process env or `.env`) is an ordered, comma-separated
list. Default: `discord,telegram`. Each rung is tried in order:

| Result | Meaning |
|---|---|
| delivered | stop |
| unconfigured | skipped silently (not a failure) |
| failed | emit `operator_transport_failed`, try next rung |

If a later rung delivers after an earlier failure → `operator_transport_fallback`.
If every configured rung fails → `operator_transport_exhausted` and exit 1.
If nothing is configured at all → historical silent no-op (exit 0).

All events land in `.chump-locks/ambient.jsonl`; grep `operator_transport_` to see
that Discord was down overnight.

## Rung status (honest labels)

| Rung | Config needed | Status |
|---|---|---|
| discord | `DISCORD_TOKEN`, `CHUMP_READY_DM_USER_ID` | **VERIFIED** — real DMs delivered 2026-08-09 (incl. 3-part chunked message) |
| telegram | `TELEGRAM_BOT_TOKEN`, `TELEGRAM_CHAT_ID` | **UNVERIFIED** — code path written; `TELEGRAM_CHAT_ID` absent so no real send has happened. Setting it makes it a live fallback; flip this label only after a real device receives a message |
| web push (INFRA-1340) | browser subscription | UNVERIFIED, not wired into the ladder |
| operator-recall (INFRA-665) | — | DEAD handler since 2026-05-08 (RESILIENT-262), not in the ladder |

To prove the telegram rung: set `TELEGRAM_CHAT_ID`, then
`CHUMP_NOTIFY_TRANSPORTS=telegram CHUMP_NOTIFY_KIND=discord_command_reply scripts/coord/lib/notify-operator.sh "rung test"`
and confirm it arrives on a phone. Do the same with an invalid Discord token to
prove fallthrough end-to-end.

Not a blocker for RESILIENT-265 / RESILIENT-266, which proceed on Discord.
