# The Agentic Product Development Team

An AI-powered product development pipeline built on Claude Code. Five specialized agents — PM, UX Designer, Chief Engineer, Software Engineers, and Quality Gate reviewer — take a feature from brief to merged pull requests with minimal human intervention.

You write the brief. You approve at each phase. Everything in between runs automatically.

---

## How it works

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
│                                                   │             │
│                                          ┌────────▼─────────┐  │
│                                          │  Quality Gate    │  │
│                                          └────────┬─────────┘  │
│                                                   │             │
│                                          Approved / Revise      │
│                                                   ▼             │
│                                              ✅ Merge           │
└─────────────────────────────────────────────────────────────────┘
                    ▲                    ▲
                    │  Human approval    │
                    │  gates between     │
                    │  each phase        │
```

---

## Four design principles

### 1. Orchestration over chat

A single AI assistant asked to "build a feature" loses context, compounds errors, and can't run things in parallel. This system uses a shell orchestrator that reads pipeline state, spawns the right agent at the right time, and drives the whole pipeline automatically. No manual handoffs.

### 2. Human quality gates at every phase boundary

The pipeline pauses at every major transition and waits for your approval before proceeding. You review the PRD before design starts. You review the design before engineering starts. You approve the technical plan before a single line of code is written. Automation handles execution; humans handle decisions.

### 3. Parallel agents with isolated workspaces

Independent engineering tickets run simultaneously — one agent per ticket, each in its own isolated git worktree so they can't corrupt each other's branches. Quality Gate agents review all open PRs in parallel. All concurrent state writes go through `state-lock.py`, an atomic file-locking layer that prevents race conditions.

### 4. Self-validation at every layer

- Engineers self-review against acceptance criteria before opening a PR
- Quality Gate agents independently check every criterion, test coverage, security, and regressions
- The pipeline schema enforces phase transition rules — no agent can start unless upstream phases are approved
- The orchestrator re-reads and verifies state after every human approval

---

## The agents

| Agent | Model | Input | Output |
|---|---|---|---|
| **PM Agent** | Claude Opus 4.6 | Your feature brief | Complete PRD with acceptance criteria |
| **UX Agent** | Claude Sonnet 4.6 | Approved PRD | Design spec (every screen, every state) |
| **Chief Engineer** | Claude Opus 4.6 | PRD + design + codebase | Tech design + scoped implementation tickets |
| **Engineer(s)** | Claude Sonnet 4.6 | One ticket each | Git branch + tests + pull request |
| **Quality Gate** | Claude Sonnet 4.6 | Each pull request | Structured review: approve or request changes |

Opus is used where quality of reasoning matters most (architecture decisions and product specs compound downstream). Sonnet is used where speed and execution matter.

---

## What's in this repo

```
agents/
  pm-agent.md                ← PM agent persona
  ux-agent.md                ← UX agent persona
  chief-engineer-agent.md    ← Chief Engineer agent persona
  engineer-agent.md          ← Engineer agent persona
  quality-gate-agent.md      ← Quality Gate agent persona

pipeline/
  PIPELINE-SCHEMA.md         ← Phase transitions and status rules
  state.template.json        ← State file template for new features
  run-pipeline.sh            ← Orchestrator script
  state-lock.py              ← Atomic state.json writer for parallel agents

docs/
  agentic-dev-team.md        ← Usage guide: how to run features through the pipeline
  agentic-dev-team-internals.md  ← Internals: file structure, agent personas, state format
```

---

## Setup

### Prerequisites

- [Claude Code CLI](https://docs.anthropic.com/en/docs/claude-code) installed (`npm install -g @anthropic-ai/claude-code`)
- A Claude API key
- Git and GitHub CLI (`gh`) configured

### Install the team definitions

Copy the agent personas and pipeline infrastructure to your Claude home directory:

```bash
mkdir -p ~/.claude/teams/product-dev
cp agents/*.md ~/.claude/teams/product-dev/
cp pipeline/* ~/.claude/teams/product-dev/
```

### Set up a project

In your project directory, create the pipeline folder structure:

```bash
cd my-project
mkdir -p product/briefs product/prd product/design product/tech-design product/tickets
cp ~/.claude/teams/product-dev/state.template.json product/state.json
```

Create a `CLAUDE.md` in your project root describing your tech stack and conventions. The agents read this file before making any decisions.

### Start a feature

1. Write your feature brief to `product/briefs/[feature-name].md`
2. Edit `product/state.json` — fill in `feature`, `feature_id`, `created`, and set `artifacts.brief.status` to `"ready"`
3. Run the orchestrator:

```bash
bash ~/.claude/teams/product-dev/run-pipeline.sh
```

The orchestrator spawns the PM Agent, then pauses and sends a macOS notification when the PRD is ready for your review. Approve it, press Enter, and the pipeline continues automatically.

---

## The review loop

The most critical part of the pipeline is the engineering → review loop. When an engineer opens a PR, a Quality Gate agent reviews it. If changes are required, the engineer is respawned in revision mode. This loops up to 3 times before the ticket is escalated to you.

Each review round is appended to a persistent review file (`product/[feature-name]-review-[TICKET-ID].md`). When a new Quality Gate agent is spawned for round 2, it reads what round 1 flagged and focuses its review on verifying those fixes — giving the system memory across stateless agent sessions.

---

## State

Everything lives in `product/state.json` — the pipeline phase, every artifact's status, every ticket's branch and PR URL, every review outcome, and a complete audit log of every agent session.

Agents never write this file directly. All updates go through `pipeline/state-lock.py`, which uses POSIX file locking and atomic rename to make concurrent writes safe.

---

## Documentation

- [Usage guide](docs/agentic-dev-team.md) — how features move through the pipeline, the review loop, your role as a human, and future scope
- [Internals reference](docs/agentic-dev-team-internals.md) — file structure, how agents are loaded, `state-lock.py`, git worktree isolation, and the full state schema

---

## Built with

- [Claude Code](https://docs.anthropic.com/en/docs/claude-code) — the AI coding agent runtime
- [Claude Opus 4.6](https://www.anthropic.com/claude) — for PM and Chief Engineer agents
- [Claude Sonnet 4.6](https://www.anthropic.com/claude) — for UX, Engineer, and Quality Gate agents
- [Linear MCP](https://linear.app) — ticket creation and tracking
- [GitHub CLI](https://cli.github.com) — PR creation and management
- [Figma MCP](https://figma.com) — design reference (read-only)
