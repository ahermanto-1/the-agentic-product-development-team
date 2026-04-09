# Pipeline Schema

This file is the single source of truth for how the product development pipeline works.
Every agent reads this file at the start of its session. Do not modify it mid-feature.

---

## Valid Phases (in order)

| Phase | Owner | Triggered by |
|---|---|---|
| `briefing` | Human | Human creates brief file |
| `prd` | PM Agent | Human initializes state.json |
| `design` | UX Agent | Human approves PRD |
| `tech_design` | Chief Engineer Agent | Human approves design |
| `engineering` | Engineer Agents (parallel) | Human approves tech design |
| `review` | Quality Gate Agent | Engineer agent opens PR |
| `complete` | Human | All PRs merged |

---

## Valid Statuses

These apply to both `pipeline_status` and individual artifact `status` fields.

| Status | Meaning |
|---|---|
| `not_started` | This phase or artifact hasn't begun |
| `in_progress` | An agent is actively working on it |
| `awaiting_human_approval` | Agent finished — human must review before next phase starts |
| `approved` | Human has signed off — next phase may begin |
| `skipped` | This phase was intentionally bypassed (valid for `design` on small features) |
| `blocked` | Something is wrong — agent stopped and flagged it in `agent_log` |

---

## Phase Transition Rules

An agent **must not** begin work if the upstream artifact is not `approved` or `skipped`.

```
briefing  → prd:          brief.status == "ready"
prd       → design:       prd.status == "approved"
design    → tech_design:  design.status == "approved" OR "skipped"
tech_design → engineering: tech_design.status == "approved"
engineering → review:     engineer agent opens PR (per-ticket transition)
review    → engineering:  quality_gate.recommendation == "changes_required" (per-ticket loop)
review    → complete:     all tickets.quality_gate.recommendation == "approved_to_merge"
```

### Review ↔ Engineering Loop

The `review` and `engineering` phases form a per-ticket loop:

1. Engineer opens PR → ticket status becomes `in_review`, ticket enters `review_queue`
2. Quality Gate reviews → recommendation is `approved_to_merge` or `changes_required`
3. If `changes_required`:
   - Quality Gate sets ticket status back to `in_progress` and writes feedback to the review file
   - Ticket's `review_queue` entry status becomes `changes_required`, `revision_count` increments
   - Engineer agent is respawned in **revision mode** — it reads the review file and PR comments before making changes
   - Engineer pushes fixes → ticket status returns to `in_review`
   - Quality Gate reviews again (re-review mode — focused on prior feedback)
4. This loop repeats until the Quality Gate recommends `approved_to_merge` or the ticket is escalated to a human

**Escalation rule:** If `revision_count` reaches 3 and the ticket is still not approved, the orchestrator pauses the ticket and flags it for human intervention.

---

## Skipping a Phase

To skip the design phase (e.g. for a backend-only feature):
- Set `artifacts.design.status` to `skipped` in state.json
- Set `artifacts.design.path` to `null`
- The Chief Engineer agent will proceed using PRD only

---

## Agent Responsibilities

### All agents must:
1. Read this file (`PIPELINE-SCHEMA.md`) at the start of their session
2. Read `/product/state.json` and verify preconditions before starting work
3. Update the relevant fields in `state.json` when work is complete — **always use `state-lock.py`, never write state.json directly**
4. Add an entry to `agent_log` before ending their session — **use `state-lock.py append-log`**
5. If preconditions are not met: stop, explain why using `state-lock.py append-log`, set `pipeline_status` to `blocked` using `state-lock.py set-phase`

### state-lock.py — required for all state.json writes
`python3 ~/.claude/teams/product-dev/state-lock.py` provides atomic, locked writes.
Never write state.json directly — parallel agents will overwrite each other's changes.
See the script's docstring for full usage: `python3 ~/.claude/teams/product-dev/state-lock.py --help`

### Humans must:
- Approve artifacts by editing `state.json` directly:
  - Set `artifacts.[name].status` to `approved`
  - Set `pipeline_phase` to the next phase
  - Set `pipeline_status` to `in_progress`
  - Set `human_approved` to `true`

---

## state.json Field Reference

```
feature            string   Human-readable feature name
feature_id         string   Linear issue ID (e.g. ARI-20)
created            string   ISO date the feature was started
pipeline_phase     string   Current phase (see Valid Phases above)
pipeline_status    string   Current status (see Valid Statuses above)
human_approved     boolean  Whether the current phase artifact has been approved

artifacts
  brief            object   Input brief from human
  prd              object   PM agent output
  design           object   UX agent output
  tech_design      object   Chief Engineer output

tickets[]          array    One entry per Linear ticket
  id               string   Linear ticket ID
  title            string   Short description
  linear_url       string   Full Linear URL
  assigned_to      string   "engineer_agent" or specific identifier
  status           string   ready | in_progress | in_review | approved | merged
  branch           string   Git branch name (set by engineer agent)
  pr_url           string   GitHub PR URL (set by engineer agent)
  acceptance_criteria  array  List of strings — the definition of done
  quality_gate     object   Set by Quality Gate agent after review

review_queue[]     array    Tracks PR reviews and revision cycles
  ticket_id        string   Linear ticket ID
  pr_url           string   GitHub PR URL
  queued_at        string   ISO 8601 — when the ticket entered the queue
  status           string   pending | in_review | changes_required | approved
  revision_count   number   How many review cycles have occurred (0 = first review)
  review_history[] array    Append-only log of each review round
    round          number   Review round number (1-indexed)
    reviewed_at    string   ISO 8601
    recommendation string   approved_to_merge | changes_required
    review_file    string   Path to the review markdown file
    issues         array    List of issue strings from that round

agent_log[]        array    Audit trail — one entry per agent session
  agent            string   Which agent ran (pm | ux | chief_engineer | engineer | quality_gate)
  timestamp        string   ISO 8601
  action           string   What was done
  output           string   File path or URL produced
  notes            string   Open questions, flags, or observations for humans
```
