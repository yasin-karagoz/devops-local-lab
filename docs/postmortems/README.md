# Postmortems

Blameless write-ups of incidents and game days. They describe what the system
and the process allowed to happen, not who made the mistake.

| Date | Title | Type |
|---|---|---|
| 2026-12-16 | [Service port rename breaks every release channel](2026-12-16-service-port-rename.md) | Game day |

## Template

```markdown
# <date>: <what broke, in a few words>

**Status:** draft | final. **Type:** incident | game day. **Severity:** <page / ticket>

## Summary
Two or three sentences: what users saw, for how long, how it was fixed.

## Impact
Who was affected, how badly, for how long. Error budget used.

## Timeline (UTC)
| Time | Event |
|---|---|

## Detection
How we found out. Was the right alert the first signal? How long after impact began?

## Root cause and trigger
The trigger (the change or event) and the conditions that let it cause an outage.

## What went well / what went badly / where we got lucky

## Action items
| Action | Type (prevent / detect / mitigate) | Owner | Done when |
|---|---|---|---|
```
