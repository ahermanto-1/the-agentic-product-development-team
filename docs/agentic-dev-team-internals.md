# Agentic Development Team — Internals Reference

How the system is built: file structure, agent persona definitions, the pipeline schema, and the state file format.

**Audience:** Anyone setting up, extending, or debugging the agentic pipeline at the infrastructure level.

**Companion doc:** [agentic-dev-team.md](agentic-dev-team.md) covers process and usage. This doc covers the implementation.

---

## Table of Contents

1. [File Structure](#file-structure)
2. [How Claude Loads an Agent](#how-claude-loads-an-agent)
3. [Orchestrator](#orchestrator)
4. [Parallel Safety: state-lock.py](#parallel-safety-state-lockpy)
5. [Git Worktree Isolation](#git-worktree-isolation)
6. [Agent Personas](#agent-personas)
7. [PIPELINE-SCHEMA.md](#pipeline-schemamd)
8. [state.template.json](#statetemplatejson)
9. [How Agents Read and Write State](#how-agents-read-and-write-state)

---

## File Structure

The system is split across two locations: global definitions that apply to all projects, and per-project state.

### Global (applies to all projects on this machine)

```
~/.claude/
  CLAUDE.md                          ← Global agent instructions loaded into every session
  teams/
    product-dev/
      PIPELINE-SCHEMA.md             ← Rules governing phase transitions and agent behavior
      state.template.json            ← Blank state file for starting a new feature
      pm-agent.md                    ← PM agent persona
      ux-agent.md                    ← UX agent persona
      chief-engineer-agent.md        ← Chief Engineer agent persona
      engineer-agent.md              ← Engineer agent persona
      quality-gate-agent.md          ← Quality Gate agent persona
      run-pipeline.sh                ← Orchestrator script
      state-lock.py                  ← Atomic state.json writer (required for parallel agents)
```

### Per-project

```
[project-root]/
  CLAUDE.md                          ← Project-specific instructions (stack, conventions, rules)
  product/
    state.json                       ← Active pipeline state for the current feature
    PIPELINE-SCHEMA.md               ← Local copy (read by agents at session start)
    state.template.json              ← Local copy (template for new features)
    briefs/
      [feature-name].md              ← Human-written feature brief
    prd/
      [feature-name]-prd.md          ← PM agent output
    design/
      [feature-name]-design.md       ← UX agent output
    tech-design/
      [feature-name]-tech-design.md  ← Chief Engineer output
    tickets/
      [TICKET-ID]-[short-title].md   ← Ticket files (local backup of Linear tickets)
    [feature-name]-review-[ID].md    ← Quality Gate review files (one per ticket)
    archive/                         ← Completed feature state snapshots
  agents/                            ← REDUNDANT — canonical versions live in ~/.claude/teams/
```

> **Note on `agents/`:** The project-level `agents/` folder contains identical copies of the global persona files. The global `~/.claude/teams/product-dev/` versions are the canonical source. The project-level copies can be deleted without affecting the pipeline.

> **Note on orchestrator logs:** Each agent session is logged to `/tmp/pipeline-<agent-name>-<unix-timestamp>.log` for the duration of the run. These are ephemeral — not committed and not retained across reboots. The durable audit trail is `agent_log` in `state.json`.

---

## How Claude Loads an Agent

When you start a Claude Code session as a specific agent, two files shape its behavior:

1. **`~/.claude/CLAUDE.md`** — loaded automatically into every session on this machine. Contains the global pipeline rules and team structure.
2. **The agent persona file** (e.g. `pm-agent.md`) — pasted into the session prompt or loaded as a system prompt. Defines role, inputs, outputs, templates, and rules for that specific agent.

The agent persona files are not automatically loaded — you or the orchestrator must explicitly reference them when spawning an agent session. The persona file tells the agent:

- What model to use
- What to read before starting
- What to produce
- Exactly how to update `state.json` when done (using `state-lock.py`)
- What rules it must not break

---

## Orchestrator

Located at `~/.claude/teams/product-dev/run-pipeline.sh`. Run from inside the project directory:

```bash
bash ~/.claude/teams/product-dev/run-pipeline.sh
```

### Resumption

On startup the orchestrator reads `pipeline_phase` from `state.json` and jumps directly to that phase. It is safe to re-run after an interruption — it will not repeat completed phases.

### How agents are spawned

Each agent is a fully isolated `claude` subprocess:

```bash
claude --model <model> --print --verbose --max-turns <n> -p "<prompt>"
```

- **Fresh context per agent** — no session state or conversation history carries over between agents.
- **Persona is inlined** — the content of the persona file (e.g. `pm-agent.md`) is read from disk and concatenated with the project path and a task instruction string, then passed as the `-p` prompt. The persona file is not separately loaded; its text enters the context window as part of the prompt.
- `CLAUDE.md` is auto-loaded by the Claude CLI into every session regardless of the above.
- Logs for each agent run are written to `/tmp/pipeline-<agent-name>-<unix-timestamp>.log`.

### Human approval gates

After the PM, UX, and Chief Engineer agents finish, the orchestrator:

1. Sends a macOS notification (`osascript`) naming the artifact path to review.
2. Prints instructions for editing `state.json` to set the artifact status to `"approved"`.
3. Blocks on `read -p` until the human presses Enter.
4. Reads back the artifact status from `state.json` to verify it was actually set — re-prompts if it was not.

### Parallel engineering waves

Tickets are grouped into dependency waves:

- **Wave 1:** All tickets with no declared dependencies — launched simultaneously as background processes.
- **Wave N:** Tickets whose dependencies all completed in earlier waves.

Each engineer agent runs as a separate background process (`&`) in its own isolated git worktree. The orchestrator waits for all processes in a wave to finish before starting the next wave. After each wave, the orchestrator runs quality gate reviews for that wave's PRs and waits for the human to merge the approved ones before continuing to the next wave.

If remaining tickets have dependencies that can never be resolved (dependency deadlock), the orchestrator errors out rather than hanging.

### Parallel quality gate reviews

All tickets with status `in_review` are reviewed simultaneously — one quality gate agent per PR, all launched as background processes. The orchestrator waits for all to finish before processing results.

### The review ↔ engineering loop

The orchestrator automates the full retry loop. After the initial engineering wave, the loop:

1. Calls `run_review_phase` — quality gate agents review all `in_review` PRs in parallel.
2. Reads `state.json` for any ticket where `quality_gate.recommendation == "changes_required"` **and** `status == "in_review"`.
3. For each such ticket:
   - Reads `revision_count` from `review_queue` in `state.json`.
   - If `revision_count >= 3` (limit exhausted): calls `block_ticket`, which sets `tickets[id].status = "blocked"` in `state.json` and logs an error.
   - Otherwise: increments `revision_count` and resets `tickets[id].status` to `"in_progress"`.
4. Calls `run_revision_phase` — engineer agents run in parallel in revision mode for all retryable tickets. Each is instructed to find its review file, check out the existing branch, address the flagged issues, append a response table to the review file, and push (no new PR).
5. After all revision agents finish, loops back to step 1.

The loop exits when either:
- No tickets remain with `changes_required` (all approved), or
- All `changes_required` tickets have been blocked (revision limit reached for every one).

**Resuming mid-loop:** If the script is interrupted during `review` phase, re-running it resumes from `run_review_loop` directly (skipping the initial engineering phase) via the `"review"` case in `main()`.

---

## Parallel Safety: state-lock.py

Located at `~/.claude/teams/product-dev/state-lock.py`.

When multiple engineer and quality gate agents run simultaneously, they all write to the same `state.json`. Direct file writes would race and corrupt the JSON. `state-lock.py` solves this with POSIX file locking and atomic rename.

**No agent ever writes `state.json` directly.** Every state update goes through this script.

### How it works

1. Opens a lock file (`state.json.lock`)
2. Acquires an exclusive `flock` lock (waits up to 30 seconds)
3. Reads the current `state.json`
4. Applies the mutation in memory
5. Writes to `state.json.tmp` then renames it to `state.json` (atomic on POSIX)
6. Releases the lock

### Commands

```bash
# Update a ticket's fields
python3 ~/.claude/teams/product-dev/state-lock.py update-ticket product/state.json ARI-22 \
  '{"status":"in_review","branch":"claude/ari-22-guest-checkout","pr_url":"https://github.com/..."}'

# Append an audit log entry
python3 ~/.claude/teams/product-dev/state-lock.py append-log product/state.json \
  '{"agent":"engineer","timestamp":"2026-04-06T10:00:00Z","action":"opened PR for ARI-22","output":"https://...","notes":""}'

# Update an artifact's status
python3 ~/.claude/teams/product-dev/state-lock.py update-artifact product/state.json prd \
  '{"status":"approved","approved_by":"Arif","approved_date":"2026-04-06"}'

# Set pipeline phase and status atomically
python3 ~/.claude/teams/product-dev/state-lock.py set-phase product/state.json engineering in_progress

# Upsert a review queue entry
python3 ~/.claude/teams/product-dev/state-lock.py upsert-review-queue product/state.json \
  '{"ticket_id":"ARI-22","revision_count":1,"review_history":[...]}'
```

### Error handling

| Error | Cause | What happens |
|---|---|---|
| Lock timeout (30s) | Another agent is holding the lock too long | Script exits non-zero; orchestrator logs the error |
| Invalid JSON argument | Agent passed malformed JSON | Script exits non-zero with a clear parse error message |
| Ticket not found | Agent referenced a ticket ID not in state.json | Script exits non-zero — prevents silent data loss |
| File write error | Disk full or permissions issue | Exception propagates; orchestrator catches and reports |

---

## Git Worktree Isolation

Parallel engineer agents each need their own git working directory. Without isolation, concurrent `git checkout -b` calls race and corrupt each other's branch context — multiple agents end up committing to the same branch.

The fix: each engineer agent creates a **git worktree** at the start of its session and does all its work inside that path.

### How it works

```bash
# Engineer agent creates its own isolated worktree
git worktree add /tmp/worktree-ARI-22 -b claude/ari-22-feature-slug main

# All work happens inside /tmp/worktree-ARI-22
cd /tmp/worktree-ARI-22
# ... implement, test, commit ...

# Open PR from this branch
gh pr create --title "[ARI-22] Feature slug" --body "..."

# Clean up after the session
git worktree remove /tmp/worktree-ARI-22
```

The main project directory (`HEAD`) is never touched during parallel engineering. Each worktree is a separate checkout of the repo, sharing the same `.git` object store but with its own index and working files.

### Why this matters

Without worktrees, three engineers running in parallel would:
1. All run `git checkout -b claude/ticket-N` in the same directory
2. Race — the last checkout wins, and the others unknowingly commit to the wrong branch
3. Produce one messy PR containing multiple tickets' code

With worktrees, each agent has its own directory and cannot interfere with others regardless of timing.

---

## Agent Personas

All persona files live at `~/.claude/teams/product-dev/`.

Each file follows the same structure:

```
## Model          — which Claude model to use
## Role           — a plain-English description of this agent's job and personality
## Before You Start — ordered precondition checks (reads state.json, verifies upstream phase)
## Your Output    — what files to produce, with templates
## After You Finish — exactly how to update state.json (via state-lock.py) and agent_log
## Rules          — hard constraints the agent must not violate
```

### PM Agent (`pm-agent.md`)

**Model:** Opus 4.6

**Reads:** Brief at `artifacts.brief.path`

**Writes:** `product/prd/[feature-name]-prd.md`

**PRD template sections:**
- Problem Statement
- Goals
- Non-Goals
- User Stories
- Acceptance Criteria
- Edge Cases & Risks
- Technical Considerations
- Open Questions
- Out of Scope

**state.json updates on completion** (via `state-lock.py`):
```json
"artifacts.prd.status": "draft",
"artifacts.prd.key_decisions": [...],
"pipeline_status": "awaiting_human_approval"
```

**Key behavioral rules:**
- Does not invent technical solutions — describes problems and outcomes only
- Will push back if the brief is vague rather than making assumptions
- Flags contradictions with existing product decisions visible in the codebase

---

### UX Agent (`ux-agent.md`)

**Model:** Sonnet 4.6

**Reads:** Approved PRD; Figma file if `artifacts.design.figma_url` is set (via Figma MCP)

**Writes:** `product/design/[feature-name]-design.md`

**Design spec template sections:**
- Screens & Flows (one section per screen, with states table per screen: Default, Loading, Error, Empty, Success)
- User Flow (happy path + alternate paths)
- Edge Cases (design handling)
- Design Tokens Used
- Accessibility checklist
- What Is NOT Designed

**state.json updates on completion** (via `state-lock.py`):
```json
"artifacts.design.status": "draft",
"artifacts.design.screens": [...],
"pipeline_status": "awaiting_human_approval"
```

**Key behavioral rules:**
- Accounts for every screen state (loading, error, empty, success) — not just the happy path
- Does not design new components if an existing design system component fits
- Does not make product decisions not covered by the PRD — flags them instead
- Mobile-first unless the PRD says otherwise

---

### Chief Engineer Agent (`chief-engineer-agent.md`)

**Model:** Opus 4.6

**Reads:** Approved PRD, approved (or skipped) design spec, `CLAUDE.md` for stack/conventions, relevant codebase files

**Writes:**
- `product/tech-design/[feature-name]-tech-design.md`
- One Linear ticket per unit of work (via Linear MCP)
- `product/tickets/[TICKET-ID]-[short-title].md` (local backup)

**Tech design template sections:**
- Summary
- Approach (with reasoning for the chosen solution)
- Alternatives Considered
- Data Model Changes
- API Changes
- Key Files to Modify / New Files to Create
- Security Considerations
- Performance Considerations
- Dependencies & Risks
- Testing Requirements
- Ticket Breakdown

**Ticket template sections:**
- Context
- Task
- Acceptance Criteria (specific, testable, includes test coverage criterion)
- Files Expected to Change
- Dependencies (other ticket IDs this ticket must wait for)

**Ticket sizing rule:** Each ticket must be implementable in a single focused session. If a ticket would touch more than ~3 files or span more than one layer of the stack (DB + API + UI), it must be split.

**state.json updates on completion** (via `state-lock.py`):
```json
"artifacts.tech_design.status": "draft",
"tickets": [{ "id": "...", "status": "ready", "acceptance_criteria": [...] }],
"pipeline_status": "awaiting_human_approval"
```

**Key behavioral rules:**
- Reads the actual codebase before designing — does not assume the stack
- Flags if existing code is wrong (does not design around it silently)
- Every ticket must have acceptance criteria — no exceptions
- Tickets must declare their dependencies on other tickets

---

### Engineer Agent (`engineer-agent.md`)

**Model:** Sonnet 4.6

**Receives:** Ticket ID at session start (e.g. "Your ticket is ARI-22")

**Reads:** `state.json`, tech design, specific files listed in the ticket

**Produces:**
- Git worktree at `/tmp/worktree-[TICKET-ID]`
- Git branch within that worktree (`claude/[ticket-id]-[short-slug]`)
- Implemented code with tests
- Open pull request

**PR body must include:**
- Link to Linear ticket
- Acceptance criteria checklist (checked off)
- Brief description of approach
- Any deviations from tech design and why

**state.json updates on completion** (via `state-lock.py`):
```json
"tickets[id].status": "in_review",
"tickets[id].branch": "claude/...",
"tickets[id].pr_url": "https://github.com/..."
```

**Revision mode:** The engineer re-enters when the Quality Gate requests changes. It reads the review file at `product/[feature-name]-review-[TICKET-ID].md`, checks out the existing branch (does not create a new one), addresses each flagged issue, appends a response table to the review file, and pushes.

**Key behavioral rules:**
- One ticket per session — never implements multiple tickets
- First git action must always be `git worktree add` — never `git checkout` from the main project directory
- Does not open a PR with failing tests
- Does not modify files outside ticket scope without flagging it
- If acceptance criteria are ambiguous, stops and logs `blocked` — does not guess
- If it finds a bug in adjacent code, notes it in `agent_log` but does not fix it in this PR
- Uses `state-lock.py` for all state.json writes — never writes directly

---

### Quality Gate Agent (`quality-gate-agent.md`)

**Model:** Sonnet 4.6

**Receives:** Ticket ID and PR URL at session start (e.g. "Review PR #84 for ticket ARI-21")

**Reads:** Ticket acceptance criteria, tech design, PRD, PR diff

**Writes:** `product/[feature-name]-review-[TICKET-ID].md`; posts review as a PR comment

**Review process (5 sections, worked in order):**
1. **Acceptance Criteria** — each criterion marked PASS / FAIL / PARTIAL
2. **Test Coverage** — do tests actually cover the behavior, or just the implementation?
3. **Regressions** — does the PR touch shared utilities or data models?
4. **Security** — input validation, no hardcoded secrets, auth checks, parameterized queries, no sensitive data in responses
5. **Code Quality (blockers only)** — logic errors, unhandled rejections, N+1 queries

**Recommendation options:** `APPROVED TO MERGE`, `CHANGES REQUIRED`, `BLOCKED`

**state.json updates on completion** (via `state-lock.py`):
```json
"tickets[id].quality_gate.recommendation": "approved_to_merge | changes_required",
"review_queue[ticket_id].review_history": [...]
```

**Re-review mode:** When reviewing a PR it has previously reviewed, the Quality Gate reads the prior review rounds, focuses only on verifying that prior issues were resolved, and checks new commits for regressions. It appends a new round to the review file — it does not overwrite prior rounds.

**Key behavioral rules:**
- Does not approve a PR with any failing acceptance criteria
- Does not approve a PR with a security issue
- Does not block for style preferences or naming conventions
- Absent tests are always a blocker, regardless of whether the code looks correct
- Uses `state-lock.py` for all state.json writes — never writes directly

---

## PIPELINE-SCHEMA.md

Located at `~/.claude/teams/product-dev/PIPELINE-SCHEMA.md` (canonical) and `[project]/product/PIPELINE-SCHEMA.md` (local copy read by agents at session start). Every agent reads this at the start of its session.

### Valid phases (in order)

| Phase | Owner |
|---|---|
| `briefing` | Human |
| `prd` | PM Agent |
| `design` | UX Agent |
| `tech_design` | Chief Engineer Agent |
| `engineering` | Engineer Agents (parallel) |
| `review` | Quality Gate Agent |
| `complete` | Human |

### Valid statuses

| Status | Meaning |
|---|---|
| `not_started` | Phase or artifact hasn't begun |
| `in_progress` | An agent is actively working |
| `awaiting_human_approval` | Agent finished — human must approve before next phase |
| `approved` | Human signed off — next phase may begin |
| `skipped` | Phase intentionally bypassed (valid for `design` on backend-only features) |
| `blocked` | Something is wrong — agent stopped and flagged it in `agent_log` |

### Phase transition rules

```
briefing    → prd:          brief.status == "ready"
prd         → design:       prd.status == "approved"
design      → tech_design:  design.status == "approved" OR "skipped"
tech_design → engineering:  tech_design.status == "approved"
engineering → review:       engineer agent opens PR (per-ticket)
review      → engineering:  quality_gate.recommendation == "changes_required" (per-ticket loop)
review      → complete:     all tickets.quality_gate.recommendation == "approved_to_merge"
```

### The review ↔ engineering loop

The `review` and `engineering` phases form a per-ticket loop. Each cycle:

1. Engineer opens PR → ticket enters `review_queue` with status `pending`
2. Quality Gate reviews → `approved_to_merge` or `changes_required`
3. If `changes_required`: ticket goes back to `in_progress`, `revision_count` increments, engineer is respawned in revision mode
4. Loop repeats until approved or `revision_count` reaches 3

**Escalation:** At 3 failed review cycles, the orchestrator marks the ticket `blocked` and stops retrying. Human intervention required.

### Skipping the design phase

To skip design (e.g. backend-only feature):
```json
"artifacts.design.status": "skipped",
"artifacts.design.path": null
```
The Chief Engineer proceeds using PRD only.

---

## state.template.json

Located at `~/.claude/teams/product-dev/state.template.json`. Copied to `[project]/product/state.json` at the start of each new feature.

```json
{
  "feature": "",
  "feature_id": "",
  "created": "",
  "pipeline_phase": "briefing",
  "pipeline_status": "in_progress",
  "human_approved": false,

  "artifacts": {
    "brief": {
      "path": null,
      "status": "not_started"
    },
    "prd": {
      "path": null,
      "status": "not_started",
      "key_decisions": [],
      "open_questions": [],
      "approved_by": null,
      "approved_date": null
    },
    "design": {
      "path": null,
      "figma_url": null,
      "status": "not_started",
      "screens": [],
      "approved_by": null,
      "approved_date": null
    },
    "tech_design": {
      "path": null,
      "status": "not_started",
      "approved_by": null,
      "approved_date": null
    }
  },

  "tickets": [],

  "review_queue": [],

  "agent_log": []
}
```

### Field reference

| Field | Type | Description |
|---|---|---|
| `feature` | string | Human-readable feature name |
| `feature_id` | string | Linear issue ID (e.g. `ARI-20`) |
| `created` | string | ISO date the feature was started |
| `pipeline_phase` | string | Current phase — see valid phases above |
| `pipeline_status` | string | Current status — see valid statuses above |
| `human_approved` | boolean | Whether the current phase artifact has been approved |
| `artifacts.brief.path` | string | Path to the brief file |
| `artifacts.brief.status` | string | Set to `"ready"` by the human to trigger the PM agent |
| `artifacts.prd.key_decisions` | array | 3–5 key decisions the PM made (written by PM agent) |
| `artifacts.prd.open_questions` | array | Unresolved questions for the human |
| `artifacts.design.figma_url` | string | Figma file URL — if set, UX agent reads it via MCP |
| `artifacts.design.screens` | array | List of screen names designed (written by UX agent) |
| `tickets[]` | array | One entry per Linear ticket |
| `tickets[].id` | string | Linear ticket ID |
| `tickets[].status` | string | `ready \| in_progress \| in_review \| approved \| merged` |
| `tickets[].branch` | string | Git branch name (set by engineer agent) |
| `tickets[].pr_url` | string | GitHub PR URL (set by engineer agent) |
| `tickets[].acceptance_criteria` | array | Definition of done (set by Chief Engineer) |
| `tickets[].dependencies` | array | Ticket IDs that must be merged before this ticket can start |
| `tickets[].quality_gate` | object | Review outcome (set by Quality Gate agent) |
| `review_queue[]` | array | Tracks PR reviews and revision cycles |
| `review_queue[].revision_count` | number | How many review cycles have occurred (0 = first review) |
| `review_queue[].review_history` | array | Append-only log of each review round |
| `agent_log[]` | array | Audit trail — one entry per agent session |

---

## How Agents Read and Write State

Every agent session follows the same pattern:

**On start:**
1. Read `product/PIPELINE-SCHEMA.md`
2. Read `product/state.json`
3. Verify preconditions (phase, upstream artifact status)
4. If preconditions fail → call `state-lock.py set-phase` to set `pipeline_status: "blocked"`, append to `agent_log`, stop

**On completion:**
1. Write output artifact(s) to `product/`
2. Update relevant fields in `state.json` **via `state-lock.py`** — never by writing the file directly
3. Set `pipeline_status` to `"awaiting_human_approval"` (or `"in_progress"` if no human gate)
4. Append to `agent_log` via `state-lock.py append-log`:

```json
{
  "agent": "[pm | ux | chief_engineer | engineer | quality_gate]",
  "timestamp": "[ISO 8601]",
  "action": "[what was done]",
  "output": "[file path or PR URL]",
  "notes": "[flags, open questions, or observations for the human]"
}
```

`agent_log` is append-only. It is never overwritten. It is the audit trail for the entire feature lifecycle.

### Why agents must never write state.json directly

During the engineering and review phases, multiple agents run as concurrent background processes. A direct file write is a read-modify-write cycle that is not atomic:

```
Agent A reads state.json  →  Agent B reads state.json
Agent A modifies in memory →  Agent B modifies in memory
Agent A writes file        →  Agent B writes file  ← A's changes are lost
```

`state-lock.py` serializes all writes through an exclusive file lock, preventing this race. The atomic rename (`state.json.tmp` → `state.json`) ensures readers never see a partial write.

### How the human approves a phase

Edit `state.json` directly (this is the one case where a human writes the file directly — there is no concurrent agent running at approval gates):

```json
{
  "artifacts": {
    "prd": {
      "status": "approved",
      "approved_by": "your-name",
      "approved_date": "2026-04-03"
    }
  },
  "pipeline_phase": "design",
  "pipeline_status": "in_progress",
  "human_approved": true
}
```

The orchestrator reads `state.json` at startup to determine the current phase, and reads it again after each agent completes to drive the review-engineering loop. It does not poll — at human approval gates it blocks on `read -p` until Enter is pressed, then reads the file once to verify approval before proceeding.
