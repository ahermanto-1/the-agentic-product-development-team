# The Agentic Product Development Team

A guide to how the AI-powered product development pipeline works, how to use it, and where it's heading.

**Audience:** Product managers, team leads, and anyone working with the pipeline who wants to understand how features move from a brief to production-ready code.

**Last updated:** 2026-04-09

---

## Table of Contents

1. [What Is This?](#what-is-this)
2. [The Big Picture](#the-big-picture)
3. [Design Philosophy](#design-philosophy)
4. [How a Feature Moves Through the Pipeline](#how-a-feature-moves-through-the-pipeline)
5. [The Agents](#the-agents)
6. [The Orchestrator](#the-orchestrator)
7. [The Review Loop](#the-review-loop)
8. [Your Role as a Human](#your-role-as-a-human)
9. [How State Tracking Works](#how-state-tracking-works)
10. [Setting Up a New Project](#setting-up-a-new-project)
11. [Running a Feature End to End](#running-a-feature-end-to-end)
12. [What Could Go Wrong (and What Happens)](#what-could-go-wrong-and-what-happens)
13. [Future Scope](#future-scope)

---

## What Is This?

This is an AI-powered product development team that lives inside your code editor (Cursor/VS Code). Instead of one AI assistant doing everything, there are five specialized AI agents — each with a distinct role, just like a real team:

- A **Product Manager** who turns your rough idea into a detailed spec
- A **UX Designer** who turns the spec into a design
- A **Chief Engineer** who plans the technical approach and breaks it into tickets
- **Software Engineers** who write the actual code (multiple can work in parallel)
- A **Quality Gate reviewer** who reviews every pull request before it can be merged

These agents don't just respond to prompts — they follow a structured pipeline with rules, handoffs, and quality checks. An **orchestrator** script coordinates the whole thing automatically, spawning the right agent at the right time.

You, the human, stay in control at every critical juncture. The agents propose; you approve.

---

## The Big Picture

```
 YOU (Human)
  │
  │  Write a brief
  ▼
┌─────────────────────────────────────────────────────────────────┐
│                        THE PIPELINE                             │
│                                                                 │
│  ┌──────┐    ┌────────┐    ┌───────┐    ┌──────────────────┐   │
│  │  PM  │───▶│   UX   │───▶│ Chief │───▶│    Engineers     │   │
│  │Agent │    │ Agent  │    │ Eng.  │    │  (parallel)      │   │
│  └──────┘    └────────┘    └───────┘    └────────┬─────────┘   │
│      │            │            │                  │             │
│      ▼            ▼            ▼                  ▼             │
│    PRD        Design       Tech Design      Pull Requests       │
│   (spec)      (spec)     + Tickets (code)                       │
│                                                   │             │
│                                          ┌────────▼─────────┐  │
│                                          │  Quality Gate    │  │
│                                          │  (code review)   │  │
│                                          └────────┬─────────┘  │
│                                                   │             │
│                                          Approved / Revise      │
│                                                   │             │
│                                                   ▼             │
│                                              ✅ Merge           │
└─────────────────────────────────────────────────────────────────┘
                          │
                   ▲      │      ▲
                   │      ▼      │
              Human approval gates
           (you approve between each phase)
```

---

## Design Philosophy

Four ideas underpin everything in this system. Understanding them explains every design decision.

### 1. Orchestration over chat

A single AI assistant asked to "build a product" produces one long, unfocused session that compounds errors and loses context. This system uses a **shell orchestrator** that drives a pipeline of purpose-built agents. The orchestrator reads state, decides what happens next, spawns the right agent, waits for it to finish, and repeats. No human has to manage the handoffs — the orchestrator does it automatically.

### 2. Human quality gates at every phase boundary

Automation without oversight is risk without control. The pipeline pauses at every major phase transition and blocks until you review the output and press Enter. You read the PRD before design starts. You read the design before engineering starts. You approve the tech plan before any code is written. This keeps the human in the decision loop without requiring the human to manage the execution.

### 3. Parallel agents with isolated workspaces

The engineering phase can have many independent tickets. Running them serially wastes time. The orchestrator launches one engineer agent per ticket simultaneously — each in its own isolated git worktree so agents can't corrupt each other's branches. Quality Gate agents review all open PRs in parallel for the same reason. Parallelism is safe because each agent has its own working directory and all state writes go through an atomic file-locking mechanism (`state-lock.py`).

### 4. Self-validation at every layer

The system validates its own output at multiple levels rather than trusting a single reviewer:

- **Engineers** self-review against acceptance criteria before opening a PR
- **Quality Gate** agents independently verify every criterion, test coverage, regressions, and security
- **The pipeline schema** enforces phase transition rules — no agent can start unless upstream phases are `approved`
- **The orchestrator** re-reads state after every human approval to verify the correct status before proceeding

Errors caught early (bad PRD → PM fixes before design starts) are cheaper than errors caught late. The system is structured so that the cost of an error grows the later it's discovered.

---

## How a Feature Moves Through the Pipeline

Here is the full lifecycle, phase by phase:

```
┌─────────────────────────────────────────────────────────────────────────┐
│                                                                         │
│   BRIEFING          PRD           DESIGN        TECH DESIGN             │
│   ────────       ────────       ────────       ────────────             │
│                                                                         │
│   You write   →  PM Agent   →  UX Agent   →  Chief Engineer            │
│   a brief        writes        writes         writes tech               │
│                  the PRD        design spec    design + tickets          │
│                     │              │               │                     │
│                     ▼              ▼               ▼                     │
│                 You approve    You approve     You approve               │
│                                                                         │
├─────────────────────────────────────────────────────────────────────────┤
│                                                                         │
│   ENGINEERING                        REVIEW                             │
│   ───────────                       ────────                            │
│                                                                         │
│   Engineers work tickets        Quality Gate reviews each PR            │
│   in parallel (up to 3)        ┌──────────────────────────┐            │
│                                │                          │            │
│   ┌─────────┐  opens PR       │  ┌─────┐   approved     │            │
│   │ Eng. A  │ ──────────────▶ │  │ QG  │ ──────────▶ ✅ Merge        │
│   └─────────┘                 │  └──┬──┘                  │            │
│   ┌─────────┐  opens PR       │     │                     │            │
│   │ Eng. B  │ ──────────────▶ │     │ changes required    │            │
│   └─────────┘                 │     ▼                     │            │
│   ┌─────────┐  opens PR       │  Engineer fixes  ───▶ QG re-reviews   │
│   │ Eng. C  │ ──────────────▶ │  (up to 3 rounds)        │            │
│   └─────────┘                 │                           │            │
│                                └──────────────────────────┘            │
│                                                                         │
│   When ALL tickets are approved → pipeline marks COMPLETE               │
│                                                                         │
└─────────────────────────────────────────────────────────────────────────┘
```

### Phase details

| Phase | Who does the work | Input | Output | What you do |
|---|---|---|---|---|
| **Briefing** | You | Your idea | A short markdown file describing the feature | Write the brief, set it to "ready" |
| **PRD** | PM Agent (Opus) | Your brief | A complete Product Requirements Document | Review it, approve or request changes |
| **Design** | UX Agent (Sonnet) | Approved PRD | Design spec with screens, states, and flows | Review it, approve or skip (for backend-only) |
| **Tech Design** | Chief Engineer (Opus) | PRD + Design | Technical design doc + implementation tickets | Review the approach and ticket breakdown |
| **Engineering** | Engineer Agents (Sonnet, parallel) | One ticket each | Git branch + passing tests + pull request | Merge approved PRs |
| **Review** | Quality Gate (Sonnet) | Each pull request | Approve or request changes | Intervene if escalated |
| **Complete** | Orchestrator | All PRs merged | Pipeline done | Start the next feature |

---

## The Agents

Each agent is a Claude AI model loaded with a specific persona — a detailed instruction file that defines its role, what it reads, what it produces, and what rules it follows.

### PM Agent

```
Model:       Opus 4.6 (most capable — PRD quality sets the ceiling for everything downstream)
Input:       Your feature brief (a few sentences to a few paragraphs)
Output:      A complete PRD with problem statement, user stories, acceptance criteria, edge cases
Personality: Rigorous. Will push back if the brief is vague. Flags risks.
```

The PM Agent doesn't just format your brief into a template — it thinks critically about the problem. If the brief says "add a search feature," the PM will ask: search over what data? What happens with zero results? Is this full-text or exact match? The PRD it produces becomes the contract that every downstream agent works from.

### UX Agent

```
Model:       Sonnet 4.6 (fast, good at structured output)
Input:       Approved PRD
Output:      Design spec covering every screen, every state (loading, error, empty, success)
Personality: Thorough about states and edge cases. Mobile-first.
```

The UX Agent doesn't produce pixel-perfect mockups (though it can reference Figma files if you provide one). It produces a detailed **design specification** — what screens exist, what states each screen can be in, how the user flows between them, what happens on errors. This spec is detailed enough for an engineer to implement without design ambiguity.

### Chief Engineer Agent

```
Model:       Opus 4.6 (architecture decisions compound — wrong calls here are expensive to fix)
Input:       Approved PRD + design spec + the actual codebase
Output:      Technical design document + implementation tickets with acceptance criteria
Personality: Pragmatic. Designs the simplest solution that works. Reads the real code before deciding.
```

This is the agent that bridges product requirements and engineering reality. It reads the PRD, reads the design, **reads the actual codebase**, and produces:
- A technical design doc (approach, data model changes, API changes, risks)
- A set of tickets, each scoped to be completable in one focused engineering session

Each ticket includes specific acceptance criteria — these become the checklist that both the engineer and the quality gate agent will use.

### Engineer Agent(s)

```
Model:       Sonnet 4.6 (fast, focused execution)
Input:       One ticket with acceptance criteria + the tech design for context
Output:      A git branch with code, tests, and an open pull request
Personality: Heads-down executor. Does exactly what the ticket says — no more, no less.
```

Key behaviors:
- Works on **one ticket per session** — doesn't try to do multiple things at once
- Creates an isolated git worktree (`/tmp/worktree-[TICKET-ID]`) to prevent branch conflicts when multiple engineers run simultaneously
- Creates a branch within that worktree (`claude/ARI-22-feature-name`)
- Writes tests for every acceptance criterion
- Self-reviews against acceptance criteria before opening the PR
- Multiple engineer agents can run **in parallel** — all independent tickets in a wave launch simultaneously

### Quality Gate Agent

```
Model:       Sonnet 4.6 (fast, systematic reviewer)
Input:       A pull request + the acceptance criteria + the PRD + the tech design
Output:      A structured review: APPROVED TO MERGE or CHANGES REQUIRED
Personality: Fair but strict. Blocks on real issues (failing criteria, missing tests, security).
             Does NOT block on style preferences or nitpicks.
```

The Quality Gate answers one question: **is this safe to merge?** It checks:
1. Does every acceptance criterion pass?
2. Are there tests for each criterion?
3. Are there security issues?
4. Are there regressions to existing functionality?
5. Are there logic errors or unbounded queries?

If there are issues, it writes a detailed review explaining exactly what needs to change. The engineer gets respawned to address the feedback.

---

## The Orchestrator

The orchestrator is a shell script (`~/.claude/teams/product-dev/run-pipeline.sh`) that automates all agent handoffs. Without it, you would manually spawn each agent. With it, the pipeline runs itself — you just approve at the gates.

```bash
# Run from inside your project directory:
bash ~/.claude/teams/product-dev/run-pipeline.sh
```

The orchestrator is not a background daemon and does not poll. It runs sequentially — spawning an agent, waiting for it to finish, then moving to the next phase. At human approval gates, it sends a macOS notification, prints instructions, and blocks until you press Enter. It then reads `state.json` once to verify your approval before proceeding.

```
                    ┌──────────────────────────────────────────┐
                    │              ORCHESTRATOR                │
                    │                                          │
                    │  1. Reads pipeline_phase from state.json │
                    │  2. Spawns next agent, waits for it      │
                    │  3. At approval gates: notifies + blocks │
                    │     on Enter, verifies state.json        │
                    │  4. Proceeds to next phase               │
                    └──────────────────┬───────────────────────┘
                                       │
                 ┌─────────────────────┼──────────────────────┐
                 │                     │                      │
                 ▼                     ▼                      ▼
           Spawns PM            Spawns Engineers        Spawns Quality
           when brief           in parallel             Gates in parallel
           is ready             per ticket              per open PR
```

### What the orchestrator handles

| Situation | What the orchestrator does |
|---|---|
| Brief marked as "ready" | Spawns the PM Agent |
| You approve the PRD | Spawns the UX Agent |
| You approve the design | Spawns the Chief Engineer |
| You approve the tech design | Spawns Engineer Agents for all independent tickets in parallel (wave 1) |
| An engineer opens a PR | Ticket enters review; orchestrator spawns a Quality Gate agent for it |
| Quality Gate requests changes | Sets ticket to in_progress, increments revision_count, respawns Engineer in revision mode |
| Quality Gate approves | Ticket stays approved; loop exits once all tickets are approved or blocked |
| A ticket fails review 3 times | Marks ticket as blocked, logs an error, stops retrying — escalates to you |
| All tickets approved/merged | Marks the pipeline as complete |
| A phase is awaiting your approval | Sends a macOS notification and blocks, waiting for you to press Enter |

### Parallel safety: the state lock

When multiple engineer agents and quality gate agents run simultaneously, they all need to write to the same `state.json` file. To prevent race conditions, **no agent writes to `state.json` directly**. Instead they call:

```bash
python3 ~/.claude/teams/product-dev/state-lock.py update-ticket product/state.json ARI-22 \
  '{"status":"in_review","branch":"claude/ari-22-feature","pr_url":"https://github.com/..."}'
```

`state-lock.py` uses POSIX file locking (`fcntl`) and atomic rename to make every update safe under concurrent access. Agents that try to write while another holds the lock wait up to 30 seconds before erroring.

### Resuming after an interruption

If the script is interrupted, just re-run it from the project directory:

```bash
bash ~/.claude/teams/product-dev/run-pipeline.sh
```

It reads `pipeline_phase` from `state.json` on startup and resumes from wherever it left off — no state is lost, and no phase is repeated.

### What it logs

Each agent session writes its full output to a temporary log file:

```
/tmp/pipeline-pm-<timestamp>.log
/tmp/pipeline-ux-<timestamp>.log
/tmp/pipeline-engineer-ARI-22-<timestamp>.log
/tmp/pipeline-quality-gate-ARI-22-<timestamp>.log
...
```

These are ephemeral — useful for debugging a run, but not retained across reboots. The durable audit trail is the `agent_log` array in `state.json`, which every agent appends to before it exits.

---

## The Review Loop

The engineering and review phases form a loop — this is the most complex part of the pipeline, so it's worth understanding in detail.

```
                    ┌────────────────────────────────────────────┐
                    │           PARALLEL REVIEW                  │
                    │                                            │
                    │  ARI-17 ──▶ Quality Gate Agent ──▶ result  │
                    │  ARI-19 ──▶ Quality Gate Agent ──▶ result  │
                    │  ARI-20 ──▶ Quality Gate Agent ──▶ result  │
                    │                                            │
                    │     All launch simultaneously              │
                    └────────────────────┬───────────────────────┘
                                         │
                             ┌───────────┴───────────┐
                             │                       │
                       ┌─────▼─────┐         ┌───────▼───────┐
                       │ APPROVED  │         │   CHANGES     │
                       │ TO MERGE  │         │   REQUIRED    │
                       └─────┬─────┘         └───────┬───────┘
                             │                       │
                             ▼                       ▼
                       ✅ Ready to           Engineer respawned
                          merge              in REVISION MODE
                                                     │
                                                     │  reads review feedback
                                                     │  fixes issues
                                                     │  pushes to same branch
                                                     │
                                                     ▼
                                          Re-enters review
                                          (QG re-reviews, focused
                                           on prior feedback only)
```

### Why parallel Quality Gates?

The orchestrator spawns one Quality Gate agent per open PR and runs them all simultaneously. This means reviews complete in the time it takes to review a single PR, not N. Each agent gets a focused context window — only its own ticket's acceptance criteria, PR diff, and relevant sections of the tech design. A single agent reviewing multiple PRs sequentially would accumulate context across reviews, and quality tends to degrade as the window fills.

Parallel agents also fail independently: one agent hitting a problem doesn't delay the others.

**The gap:** each Quality Gate agent only sees its own PR. It cannot detect **cross-ticket regressions** — for example, two tickets that each modify the same shared utility in incompatible ways. Those conflicts show up as merge conflicts on GitHub, or as subtle runtime bugs after both PRs are merged. See [What Could Go Wrong](#what-could-go-wrong-and-what-happens) for how to handle this.

### How context is preserved across revision rounds

Each PR gets its own Quality Gate agent — a fresh process with no memory of prior sessions. When ARI-17 needs a second review after the engineer revises it, a brand new agent is spawned. Without any persistence mechanism, it would re-review the PR from scratch with no knowledge of what round 1 flagged.

The answer: **persistent review files**.

```
product/
  standup-logger-review-ARI-17.md     ← one file per ticket
```

Each review file is **append-only** — new rounds are added, never overwritten:

```markdown
# Quality Gate Review: ARI-17

## Review Round 1 — 2026-04-03
**Recommendation:** CHANGES REQUIRED
- Missing edge case test for empty input
- N+1 query in standup list endpoint

## Engineer Response — Round 1 — 2026-04-03
| Issue | Action Taken |
|---|---|
| Missing edge case test | Added test in entry-card.test.tsx |
| N+1 query | Replaced with Prisma include |

## Review Round 2 — 2026-04-04
**Recommendation:** APPROVED TO MERGE
- [x] Edge case test added — RESOLVED
- [x] Query optimized — RESOLVED
```

When a new Quality Gate agent is spawned for round 2, it reads this file first. It knows exactly what round 1 flagged, what the engineer says they fixed, and can focus its review on verifying those fixes — not re-reviewing the entire PR from scratch.

### Escalation

If a ticket bounces between engineer and reviewer **3 times** without getting approved, the orchestrator stops the loop and flags the ticket as "blocked" for human intervention. This prevents infinite revision cycles.

---

## Your Role as a Human

You are the decision-maker and quality backstop. The agents propose; you approve.

### What you do at each phase

| When | What to do |
|---|---|
| **Start a feature** | Write a brief (a few sentences describing what you want), initialize `state.json` |
| **PRD is ready** | Read the PRD. Does it capture the right problem? Are the acceptance criteria specific enough? Approve or ask for changes. |
| **Design is ready** | Read the design spec. Does the flow make sense? Are all states accounted for? Approve, skip (for backend-only), or ask for changes. |
| **Tech design is ready** | Read the tech design and ticket breakdown. Does the approach make sense? Are tickets scoped well? Approve. |
| **During engineering** | Mostly hands-off. The orchestrator handles spawning engineers and the quality gate. |
| **Escalation** | If a ticket gets flagged as blocked (3 failed reviews or an ambiguous spec), you step in to unblock it. |
| **Completion** | Merge the approved PRs. The orchestrator detects this and marks the pipeline complete. |

### How you approve

Edit `product/state.json` directly. For example, to approve the PRD:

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

Once you've updated `state.json`, go back to your terminal and press Enter at the orchestrator prompt. It reads the file once to verify the approval and immediately spawns the next agent.

---

## How State Tracking Works

Everything the pipeline needs to know lives in one file: `product/state.json`.

```
product/
  state.json              ← THE source of truth for the pipeline
  briefs/                 ← your raw feature briefs
  prd/                    ← PM agent output
  design/                 ← UX agent output
  tech-design/            ← Chief Engineer output
  tickets/                ← ticket markdown files (backup)
  *-review-*.md           ← quality gate review files
  archive/                ← completed feature state snapshots
```

### What state.json tracks

| Section | What it contains |
|---|---|
| **Feature info** | Name, ID, creation date |
| **Pipeline phase** | Which phase we're in (briefing, prd, design, tech_design, engineering, review, complete) |
| **Pipeline status** | Current status (in_progress, awaiting_human_approval, blocked, complete) |
| **Artifacts** | Path and status of each document (brief, PRD, design, tech design) |
| **Tickets** | Every implementation ticket — ID, status, branch, PR URL, acceptance criteria, quality gate result |
| **Review queue** | Tracks which PRs are waiting for review, currently being reviewed, or need revisions |
| **Agent log** | Audit trail of every agent session — who ran, when, what they did, what they produced |

### The agent log

Every agent adds an entry to `agent_log` before ending its session. This gives you a complete audit trail:

```json
{
  "agent": "chief_engineer",
  "timestamp": "2026-04-03T13:30:00Z",
  "action": "Produced tech design and 10 tickets",
  "output": "product/tech-design/standup-logger-tech-design.md",
  "notes": "Chose SQLite + Prisma. 10 tickets on critical path. Risk: SQLite is single-server only."
}
```

---

## Setting Up a New Project

### First time setup (one-time)

1. Install the Claude CLI:
   ```bash
   npm install -g @anthropic-ai/claude-code
   ```

2. Copy the team definitions to your Claude home directory:
   ```bash
   cp -r agents/ ~/.claude/teams/product-dev/
   cp -r pipeline/ ~/.claude/teams/product-dev/
   ```

### For each new project

```bash
cd my-new-project
bash ~/.claude/bootstrap-project.sh --team product-dev
```

This creates the folder structure, copies the pipeline schema, and sets up a template `CLAUDE.md` for you to fill in with your project's tech stack and conventions.

### Starting a new feature

1. Copy the state template:
   ```bash
   cp product/state.template.json product/state.json
   ```

2. Fill in `feature`, `feature_id`, and `created` in `state.json`

3. Write your brief to `product/briefs/[feature-name].md`

4. Set `artifacts.brief.status` to `"ready"` in `state.json`

5. Start the orchestrator:
   ```bash
   bash ~/.claude/teams/product-dev/run-pipeline.sh
   ```

The orchestrator detects the ready brief and spawns the PM Agent automatically.

---

## Running a Feature End to End

Here's a concrete walkthrough using the Daily Standup Logger project as an example:

```
Day 1, Morning
───────────────
 1. You write a 5-line brief: "We want a simple daily standup web app..."
 2. You mark the brief as ready in state.json
 3. Orchestrator spawns PM Agent
 4. PM Agent produces a full PRD (problem statement, user stories, acceptance criteria, edge cases)
 5. You read the PRD, approve it

Day 1, Afternoon
─────────────────
 6. Orchestrator spawns UX Agent
 7. UX Agent produces a design spec (3 screens, 5 states each, responsive layout, accessibility)
 8. You read the design spec, approve it
 9. Orchestrator spawns Chief Engineer
10. Chief Engineer reads the codebase, produces tech design + 10 tickets
11. You review the approach and ticket breakdown, approve it

Day 1-2, Engineering
─────────────────────
12. Orchestrator spawns Engineer Agents for all independent tickets in parallel (wave 1)
    - Each engineer gets its own isolated git worktree (/tmp/worktree-ARI-14, etc.)
    - Engineer A: project scaffold
    - Engineer C: skeleton card component (no dependencies, runs in parallel with A)
    - Engineer B waits — it has a declared dependency on A
13. As each engineer opens a PR, the orchestrator immediately spawns a Quality Gate agent for it
14. Quality Gate agents run in parallel across all open PRs:
    - ARI-18 (skeleton card): APPROVED ✅
    - ARI-14 (scaffold): CHANGES REQUIRED — missing .gitignore entry
      → Engineer respawned in revision mode, fixes it, re-reviewed: APPROVED ✅
    - Wave 2 unlocks: Engineer B spawns once A's ticket is merged
15. This continues until all 10 tickets are approved

Day 2-3
────────
16. All PRs approved and merged
17. Orchestrator marks pipeline as complete
18. You have a working Daily Standup Logger app
```

---

## What Could Go Wrong (and What Happens)

| Scenario | What happens | Your action needed? |
|---|---|---|
| Agent can't start because a prerequisite isn't met | Agent stops, writes "blocked" to agent_log, explains why | Read the log, fix the precondition |
| Engineer discovers the ticket is ambiguous | Engineer stops, writes "blocked" note | Clarify the ticket, restart |
| Quality Gate requests changes | Engineer is respawned in revision mode automatically | No (unless escalated) |
| PR fails review 3 times | Orchestrator marks ticket as "blocked" and stops retrying | You investigate and unblock |
| Orchestrator script crashes | Pipeline pauses — no handoffs happen. On restart it reads `pipeline_phase` from `state.json` and picks up exactly where it left off | Re-run: `bash ~/.claude/teams/product-dev/run-pipeline.sh` |
| Two engineers modify the same file in different tickets | Each agent has its own git worktree, so branches stay clean. Merge conflicts appear on GitHub when PRs target the same files | Resolve the merge conflict manually |
| Two engineers modify the same file in **compatible** ways that break together | Each Quality Gate only sees its own PR, so neither flags the interaction. The bug surfaces after both are merged | Manual testing or a post-merge integration step; see [The Review Loop](#the-review-loop) |
| An agent produces bad output | The next agent or quality gate will likely catch it. Worst case, you catch it at the approval gate | Reject and re-run the phase |
| Concurrent state.json writes corrupt the file | `state-lock.py` uses POSIX file locking — concurrent writes queue and complete safely | No action needed |

---

## Future Scope

### Vision

The long-term vision is to make it trivially easy to deploy this agentic development team on any project, in any Cursor workspace. Today it works for a single project with some manual setup. Tomorrow it should be a one-command deployment with sensible defaults and progressive customization.

### Near-term improvements

**Easier project onboarding**
- A guided setup wizard that asks for your tech stack and generates `CLAUDE.md` automatically
- Auto-detection of existing project conventions (linting config, test framework, folder structure) so you don't have to specify them manually
- One-click "Start Feature" flow in Cursor that creates the brief template, initializes `state.json`, and starts the orchestrator

**Smarter orchestration**
- Replace the shell script with a lightweight Node.js orchestrator that can run as a background process in Cursor
- Real-time status dashboard in Cursor's sidebar showing pipeline phase, active agents, and review queue
- Notification system — get a Cursor notification or Slack message when a phase needs your approval
- Budget controls — set a per-feature or per-day token spending limit, and the orchestrator pauses when it's reached

**Better human approval experience**
- A simple UI for approving artifacts instead of editing JSON by hand (could be a Cursor extension panel or a local web UI)
- Inline diff view for PRDs and design specs so you can see what changed between versions
- "Approve with comments" — leave notes for downstream agents without blocking

### Multi-project support

**Shared team definitions, per-project state**
- The agent personas and pipeline schema already live globally (`~/.claude/teams/product-dev/`), separate from any specific project. This means deploying to a new project is already just `bootstrap-project.sh --team product-dev`.
- Each project gets its own `product/state.json` — features are tracked independently per project.
- Future: a global dashboard that shows pipeline status across all active projects.

**Project-specific agent tuning**
- Override agent behavior per project via `CLAUDE.md` (already supported — agents read this file and follow its conventions)
- Future: per-project agent config that can adjust model selection, max parallel engineers, review strictness, etc.

### Pipeline customization

**Pluggable phases**
- Not every project needs a UX design phase (backend services, CLIs, infrastructure). The "skip" mechanism exists today for design, but it should generalize to any phase.
- Future: define your own pipeline stages via a simple config file. Example: add a "security review" phase between engineering and merge for sensitive projects.

**Custom agent roles**
- The team structure (PM → UX → Chief Eng → Engineers → QG) is a good default, but some organizations may want different roles: a dedicated security reviewer, a docs writer, a migration specialist.
- Future: define custom agents by dropping a new `[role]-agent.md` file in the team directory and wiring it into the pipeline schema.

### Multiple concurrent features

Today the pipeline runs one feature at a time per project. Future improvements:

- **Feature branches for the pipeline itself** — each feature gets its own `state.json` on its own branch, so multiple features can progress in parallel without conflicting
- **Resource allocation** — if two features are in engineering simultaneously, the orchestrator should balance engineer agents across them rather than starving one
- **Cross-feature dependency tracking** — if Feature B depends on Feature A's data model changes, the orchestrator should enforce ordering

### Team-level analytics

- Track cycle time per phase: how long does PRD → approval typically take? Where are bottlenecks?
- Track review pass rates: are tickets getting approved on first review, or consistently needing 2-3 rounds? (If the latter, the Chief Engineer's ticket specs may need improvement.)
- Track agent reliability: which agents get blocked most often, and why?

### Additional team types

The infrastructure already supports multiple team types (`~/.claude/teams/`). Planned additions:

- **Competitive Research team** — agents that research competitors, analyze features, and produce comparison reports
- **Bug Triage team** — agents that reproduce reported bugs, identify root cause, and propose fixes
- **Documentation team** — agents that read code changes and produce/update user-facing documentation

### Integration roadmap

| Integration | Purpose | Status |
|---|---|---|
| **Linear** | Ticket creation and tracking | Working (via MCP) |
| **GitHub** | PR creation, review comments | Working (via CLI) |
| **Figma** | Design reference and creation | Partial (via MCP, read-only) |
| **Slack** | Notifications for approvals and escalations | Planned |
| **Cursor extension** | Native UI for pipeline status and approvals | Planned |
| **CI/CD** | Auto-run tests on PR, feed results to Quality Gate | Planned |
