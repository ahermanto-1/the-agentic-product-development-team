#!/bin/bash
# ============================================================================
# Agentic Product Development Pipeline Orchestrator
# ============================================================================
#
# Runs the full pipeline from brief to merged PRs.
# Pauses at human approval gates and sends macOS notifications.
# Automates everything else — including parallel engineer agents.
#
# Usage:
#   bash ~/.claude/teams/product-dev/run-pipeline.sh
#
# Run from inside your project directory. Requires:
#   - product/state.json initialised with brief status "ready"
#   - CLAUDE.md filled in with project details
#   - Claude Code CLI installed (`claude` command available)
#
# ============================================================================

set -e

TEAMS_DIR="$HOME/.claude/teams/product-dev"
PROJECT_DIR=$(pwd)
STATE_FILE="$PROJECT_DIR/product/state.json"

# Colors for terminal output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# ----------------------------------------------------------------------------
# Helpers
# ----------------------------------------------------------------------------

log_phase() {
  echo ""
  echo -e "${BLUE}═══════════════════════════════════════════════════════════${NC}"
  echo -e "${BLUE}  $1${NC}"
  echo -e "${BLUE}═══════════════════════════════════════════════════════════${NC}"
  echo ""
}

log_info() {
  echo -e "${GREEN}[INFO]${NC} $1"
}

log_warn() {
  echo -e "${YELLOW}[WAITING]${NC} $1"
}

log_error() {
  echo -e "${RED}[ERROR]${NC} $1"
}

notify() {
  # macOS notification
  osascript -e "display notification \"$2\" with title \"Pipeline: $1\"" 2>/dev/null || true
  # Also beep the terminal
  echo -e "\a"
}

read_state_field() {
  # Read a field from state.json using python (available on all Macs)
  python3 -c "
import json, sys
with open('$STATE_FILE') as f:
    data = json.load(f)
keys = '$1'.split('.')
val = data
for k in keys:
    if isinstance(val, dict):
        val = val.get(k, '')
    else:
        val = ''
        break
print(val)
"
}

get_revision_count() {
  # Returns revision_count for a ticket from review_queue; 0 if not yet tracked
  python3 -c "
import json
with open('$STATE_FILE') as f:
    data = json.load(f)
for r in data.get('review_queue', []):
    if r.get('ticket_id') == '$1':
        print(r.get('revision_count', 0))
        break
else:
    print(0)
"
}

update_ticket_for_revision() {
  # Sets ticket status to in_progress and increments revision_count in review_queue
  local ticket_id="$1"
  python3 -c "
import json
with open('$STATE_FILE') as f:
    data = json.load(f)
for t in data.get('tickets', []):
    if t['id'] == '${ticket_id}':
        t['status'] = 'in_progress'
        break
found = False
for r in data.get('review_queue', []):
    if r.get('ticket_id') == '${ticket_id}':
        r['revision_count'] = r.get('revision_count', 0) + 1
        found = True
        break
if not found:
    data.setdefault('review_queue', []).append({'ticket_id': '${ticket_id}', 'revision_count': 1, 'review_history': []})
with open('$STATE_FILE', 'w') as f:
    json.dump(data, f, indent=2)
"
}

block_ticket() {
  # Marks a ticket as blocked in state.json
  local ticket_id="$1"
  python3 -c "
import json
with open('$STATE_FILE') as f:
    data = json.load(f)
for t in data.get('tickets', []):
    if t['id'] == '${ticket_id}':
        t['status'] = 'blocked'
        break
with open('$STATE_FILE', 'w') as f:
    json.dump(data, f, indent=2)
"
  log_error "Ticket ${ticket_id} blocked after exhausting maximum revision cycles."
}

wait_for_approval() {
  local phase_name="$1"
  local artifact_path="$2"

  echo ""
  log_warn "═══════════════════════════════════════════════════════════"
  log_warn "  HUMAN APPROVAL REQUIRED: $phase_name"
  log_warn "═══════════════════════════════════════════════════════════"
  echo ""
  echo "  Review the artifact at: $artifact_path"
  echo ""
  echo "  To approve:"
  echo "    1. Review the file above"
  echo "    2. Edit product/state.json — set the artifact status to \"approved\""
  echo "       and add your name + date to approved_by / approved_date"
  echo "    3. Come back here and press Enter to continue"
  echo ""

  notify "$phase_name Ready for Review" "Open $artifact_path to review"

  read -p "  Press Enter after you've approved in state.json... "

  # Verify approval actually happened
  local status
  case "$phase_name" in
    "PRD")     status=$(read_state_field "artifacts.prd.status") ;;
    "Design")  status=$(read_state_field "artifacts.design.status") ;;
    "Tech Design") status=$(read_state_field "artifacts.tech_design.status") ;;
  esac

  if [ "$status" != "approved" ] && [ "$status" != "skipped" ]; then
    log_error "Artifact status is '$status', not 'approved'. Please update state.json and try again."
    read -p "  Press Enter after fixing state.json... "
  fi

  log_info "$phase_name approved. Continuing pipeline."
}

build_agent_prompt() {
  local persona_file="$1"
  local extra_instructions="$2"
  local persona_content
  persona_content=$(cat "$persona_file")

  cat <<EOF
You are an agent in the product development pipeline.

The project is at: $PROJECT_DIR

$persona_content

$extra_instructions
EOF
}

run_agent() {
  local agent_name="$1"
  local model="$2"
  local persona_file="$3"
  local extra_instructions="$4"
  local max_turns="${5:-50}"

  log_info "Starting $agent_name agent (model: $model, max-turns: $max_turns)..."
  log_info "  → Fresh context window (no prior conversation history)"

  local prompt
  prompt=$(build_agent_prompt "$persona_file" "$extra_instructions")

  # Each `claude -p` invocation is a completely isolated process.
  # No session state, no conversation history — only CLAUDE.md (auto-loaded)
  # and the prompt below enter the context window.
  claude --model "$model" \
    --print \
    --verbose \
    --max-turns "$max_turns" \
    -p "$prompt" \
    2>&1 | tee "/tmp/pipeline-${agent_name}-$(date +%s).log"

  log_info "$agent_name agent completed."
}

# ----------------------------------------------------------------------------
# Pipeline phases
# ----------------------------------------------------------------------------

run_pm_phase() {
  log_phase "PHASE 1: PM Agent — Producing PRD"

  run_agent "pm" "claude-opus-4-6" \
    "$TEAMS_DIR/pm-agent.md" \
    "The brief is ready. Read state.json, find the brief, and produce the PRD. Begin immediately." \
    30

  wait_for_approval "PRD" "$(read_state_field 'artifacts.prd.path')"
}

run_design_phase() {
  local design_status
  design_status=$(read_state_field "artifacts.design.status")

  if [ "$design_status" = "skipped" ]; then
    log_info "Design phase skipped (status: skipped). Moving to tech design."
    return
  fi

  log_phase "PHASE 2: UX Agent — Producing Design Spec"

  run_agent "ux" "claude-sonnet-4-6" \
    "$TEAMS_DIR/ux-agent.md" \
    "The PRD is approved. Read state.json and produce the design spec. Begin immediately." \
    30

  wait_for_approval "Design" "$(read_state_field 'artifacts.design.path')"
}

run_tech_design_phase() {
  log_phase "PHASE 3: Chief Engineer — Producing Tech Design + Tickets"

  run_agent "chief-engineer" "claude-opus-4-6" \
    "$TEAMS_DIR/chief-engineer-agent.md" \
    "The design is approved. Read state.json, read the codebase, and produce the tech design and tickets. Begin immediately."

  wait_for_approval "Tech Design" "$(read_state_field 'artifacts.tech_design.path')"
}

get_merged_ticket_ids() {
  # Returns space-separated list of ticket IDs with status == merged
  python3 -c "
import json
with open('$STATE_FILE') as f:
    data = json.load(f)
ids = [t['id'] for t in data.get('tickets', []) if t.get('status') == 'merged']
print(' '.join(ids))
"
}

wait_for_wave_merges() {
  # Pause and wait for the human to merge the approved PRs from this wave
  local wave_ticket_ids="$1"

  echo ""
  log_warn "═══════════════════════════════════════════════════════════"
  log_warn "  MERGE REQUIRED before next wave can start"
  log_warn "═══════════════════════════════════════════════════════════"
  echo ""
  echo "  Tickets in this wave that need merging:"
  while IFS= read -r tid; do
    [ -z "$tid" ] && continue
    local pr_url
    pr_url=$(python3 -c "
import json
with open('$STATE_FILE') as f:
    data = json.load(f)
for t in data.get('tickets', []):
    if t['id'] == '$tid':
        print(t.get('pr_url') or 'no PR yet')
        break
")
    echo "    - $tid: $pr_url"
  done <<< "$wave_ticket_ids"
  echo ""
  echo "  To continue:"
  echo "    1. Merge each approved PR on GitHub"
  echo "    2. Update product/state.json — set each ticket's status to \"merged\""
  echo "    3. Press Enter to continue to the next wave"
  echo ""

  notify "Wave Complete — Merge Required" "Merge approved PRs, then press Enter in the terminal"

  read -p "  Press Enter after merging and updating state.json... "

  log_info "Continuing to next wave."
}

run_engineering_phase() {
  log_phase "PHASE 4: Engineer Agents — Implementing Tickets (Parallel Waves)"

  # Extract ticket IDs, titles, and dependencies from state.json
  local tickets
  tickets=$(python3 -c "
import json
with open('$STATE_FILE') as f:
    data = json.load(f)
for t in data.get('tickets', []):
    if t['status'] in ('ready', 'blocked'):
        # Reset blocked tickets that may have been blocked due to missing deps last run
        deps = t.get('dependencies', [])
        print(f\"{t['id']}|{t['title']}|{','.join(deps) if deps else 'none'}\")
")

  if [ -z "$tickets" ]; then
    log_info "No tickets with status 'ready' found — checking for in_review tickets."
    return 0
  fi

  # Separate tickets into waves based on dependencies
  # Wave 1: tickets with no dependencies (or deps already merged)
  # Wave 2+: tickets whose dependencies complete in earlier waves
  local wave=1
  local remaining="$tickets"

  while [ -n "$remaining" ]; do
    # Get currently merged ticket IDs from state.json (source of truth)
    local completed_ids
    completed_ids=$(get_merged_ticket_ids)

    log_info "Starting engineering wave $wave (merged so far: ${completed_ids:-none})..."

    local wave_tickets=""
    local next_remaining=""

    while IFS= read -r line; do
      local tid title deps
      tid=$(echo "$line" | cut -d'|' -f1)
      title=$(echo "$line" | cut -d'|' -f2)
      deps=$(echo "$line" | cut -d'|' -f3)

      local deps_met=true
      if [ "$deps" != "none" ]; then
        IFS=',' read -ra dep_array <<< "$deps"
        for dep in "${dep_array[@]}"; do
          if [[ ! " $completed_ids " == *" $dep "* ]]; then
            deps_met=false
            break
          fi
        done
      fi

      if [ "$deps_met" = true ]; then
        wave_tickets+="$line"$'\n'
      else
        next_remaining+="$line"$'\n'
      fi
    done <<< "$remaining"

    # Remove trailing newlines
    wave_tickets=$(echo "$wave_tickets" | sed '/^$/d')
    next_remaining=$(echo "$next_remaining" | sed '/^$/d')

    if [ -z "$wave_tickets" ]; then
      log_error "Dependency deadlock: remaining tickets have unmet dependencies."
      log_error "Remaining tickets: $next_remaining"
      log_error "Merged tickets: $completed_ids"
      log_error "Check state.json — dependent tickets may need their status set to 'merged'."
      return 1
    fi

    # Reset any blocked tickets in this wave back to ready before launching
    while IFS= read -r line; do
      local tid
      tid=$(echo "$line" | cut -d'|' -f1)
      python3 -c "
import json
with open('$STATE_FILE') as f:
    data = json.load(f)
for t in data.get('tickets', []):
    if t['id'] == '$tid' and t['status'] == 'blocked':
        t['status'] = 'ready'
        break
with open('$STATE_FILE', 'w') as f:
    json.dump(data, f, indent=2)
"
    done <<< "$wave_tickets"

    # Launch this wave's tickets in parallel
    local pids=()
    local wave_ids=""
    while IFS= read -r line; do
      local tid title
      tid=$(echo "$line" | cut -d'|' -f1)
      title=$(echo "$line" | cut -d'|' -f2)
      wave_ids+="$tid"$'\n'

      log_info "  Launching engineer for $tid: $title"

      run_agent "engineer-$tid" "claude-haiku-4-5-20251001" \
        "$TEAMS_DIR/engineer-agent.md" \
        "Your ticket is $tid. Read state.json, find the ticket, and implement it. Create a branch, write code, write tests, and open a PR. Begin immediately." &

      pids+=($!)
    done <<< "$wave_tickets"

    # Wait for all parallel agents in this wave to finish
    for pid in "${pids[@]}"; do
      wait "$pid" || log_warn "Agent process $pid exited with non-zero status"
    done

    log_info "Engineering wave $wave agents complete. Running quality gate..."

    # Run quality gate for this wave's PRs
    run_review_loop

    # If there are more waves, wait for human to merge before continuing
    next_remaining=$(echo "$next_remaining" | sed '/^$/d')
    if [ -n "$next_remaining" ]; then
      wave_ids=$(echo "$wave_ids" | sed '/^$/d')
      wait_for_wave_merges "$wave_ids"
    fi

    log_info "Wave $wave complete."
    remaining="$next_remaining"
    wave=$((wave + 1))
  done

  log_info "All engineering waves complete."
}

run_review_phase() {
  log_phase "PHASE 5: Quality Gate — Reviewing PRs"

  # Find tickets that are in_review
  local review_tickets
  review_tickets=$(python3 -c "
import json
with open('$STATE_FILE') as f:
    data = json.load(f)
for t in data.get('tickets', []):
    if t['status'] == 'in_review' and t.get('pr_url'):
        print(f\"{t['id']}|{t['pr_url']}\")
")

  if [ -z "$review_tickets" ]; then
    log_warn "No tickets in 'in_review' status. Skipping review phase."
    return
  fi

  # Run quality gate for each PR (parallel)
  local pids=()
  while IFS= read -r line; do
    local tid pr_url
    tid=$(echo "$line" | cut -d'|' -f1)
    pr_url=$(echo "$line" | cut -d'|' -f2)

    log_info "  Launching quality gate for $tid (PR: $pr_url)"

    run_agent "quality-gate-$tid" "claude-haiku-4-5-20251001" \
      "$TEAMS_DIR/quality-gate-agent.md" \
      "Review the PR for ticket $tid. The PR is at: $pr_url. Read state.json for the ticket's acceptance criteria. Begin immediately." &

    pids+=($!)
  done <<< "$review_tickets"

  # Wait for all reviews
  for pid in "${pids[@]}"; do
    wait "$pid" || log_warn "Quality gate process $pid exited with non-zero status"
  done

  log_info "All quality gate reviews complete."
}

run_revision_phase() {
  # Run engineer agents in revision mode for a newline-separated list of ticket IDs
  local ticket_ids_list="$1"

  log_phase "REVISION: Engineer Agents — Addressing Review Feedback (Parallel)"

  local pids=()
  while IFS= read -r tid; do
    [ -z "$tid" ] && continue

    local rev_count
    rev_count=$(get_revision_count "$tid")
    log_info "  Launching revision engineer for $tid (revision ${rev_count})"

    run_agent "engineer-revision-$tid" "claude-haiku-4-5-20251001" \
      "$TEAMS_DIR/engineer-agent.md" \
      "Your ticket is $tid. You are in REVISION MODE (revision ${rev_count}). The quality gate has requested changes. Find the review file for your ticket in the product/ directory (it will contain your ticket ID, e.g. product/*-review-${tid}.md), check out the existing branch (do NOT create a new branch), address each flagged issue, append a response table to the review file, and push to the existing PR. Do not open a new PR. Begin immediately." &

    pids+=($!)
  done <<< "$ticket_ids_list"

  for pid in "${pids[@]}"; do
    wait "$pid" || log_warn "Revision agent process $pid exited with non-zero status"
  done

  log_info "All revision engineering complete."
}

run_review_loop() {
  # Runs review, checks results, and retries engineering for any tickets that need
  # changes — repeating until all tickets are approved or revision limit is reached.
  local max_revisions=3

  while true; do
    run_review_phase

    # Find tickets the quality gate flagged for changes
    local changes_required
    changes_required=$(python3 -c "
import json
with open('$STATE_FILE') as f:
    data = json.load(f)
for t in data.get('tickets', []):
    if t.get('quality_gate', {}).get('recommendation') == 'changes_required' and t.get('status') == 'in_review':
        print(t['id'])
")

    if [ -z "$changes_required" ]; then
      log_info "All reviewed tickets approved. Review loop complete."
      break
    fi

    # Classify: retry or block
    local tickets_to_revise=""
    while IFS= read -r tid; do
      [ -z "$tid" ] && continue

      local rev_count
      rev_count=$(get_revision_count "$tid")

      if [ "$rev_count" -ge "$max_revisions" ]; then
        log_error "Ticket $tid has exhausted ${max_revisions} revision attempts."
        block_ticket "$tid"
      else
        update_ticket_for_revision "$tid"
        tickets_to_revise+="$tid"$'\n'
      fi
    done <<< "$changes_required"

    tickets_to_revise=$(echo "$tickets_to_revise" | sed '/^$/d')

    if [ -z "$tickets_to_revise" ]; then
      log_warn "All remaining tickets with changes_required have been blocked. Exiting review loop."
      break
    fi

    run_revision_phase "$tickets_to_revise"
  done
}

run_engineering_review_loop() {
  # Quality gate now runs per-wave inside run_engineering_phase
  run_engineering_phase
}

# ----------------------------------------------------------------------------
# Main
# ----------------------------------------------------------------------------

main() {
  echo ""
  echo -e "${GREEN}╔═══════════════════════════════════════════════════════════╗${NC}"
  echo -e "${GREEN}║     Agentic Product Development Pipeline Orchestrator    ║${NC}"
  echo -e "${GREEN}╚═══════════════════════════════════════════════════════════╝${NC}"
  echo ""

  # Validate we're in a project with state.json
  if [ ! -f "$STATE_FILE" ]; then
    log_error "No product/state.json found in $PROJECT_DIR"
    log_error "Run: cp product/state.template.json product/state.json"
    exit 1
  fi

  local current_phase
  current_phase=$(read_state_field "pipeline_phase")
  local feature
  feature=$(read_state_field "feature")

  log_info "Feature: $feature"
  log_info "Current phase: $current_phase"
  log_info "Project: $PROJECT_DIR"
  echo ""

  # Resume from wherever the pipeline is
  case "$current_phase" in
    "briefing")
      run_pm_phase
      run_design_phase
      run_tech_design_phase
      run_engineering_review_loop
      ;;
    "prd")
      local prd_status
      prd_status=$(read_state_field "artifacts.prd.status")
      if [ "$prd_status" = "approved" ]; then
        run_design_phase
        run_tech_design_phase
        run_engineering_review_loop
      else
        wait_for_approval "PRD" "$(read_state_field 'artifacts.prd.path')"
        run_design_phase
        run_tech_design_phase
        run_engineering_review_loop
      fi
      ;;
    "design")
      local design_status
      design_status=$(read_state_field "artifacts.design.status")
      if [ "$design_status" = "approved" ] || [ "$design_status" = "skipped" ]; then
        run_tech_design_phase
        run_engineering_review_loop
      else
        wait_for_approval "Design" "$(read_state_field 'artifacts.design.path')"
        run_tech_design_phase
        run_engineering_review_loop
      fi
      ;;
    "tech_design")
      local td_status
      td_status=$(read_state_field "artifacts.tech_design.status")
      if [ "$td_status" = "approved" ]; then
        run_engineering_review_loop
      else
        wait_for_approval "Tech Design" "$(read_state_field 'artifacts.tech_design.path')"
        run_engineering_review_loop
      fi
      ;;
    "engineering")
      run_engineering_review_loop
      ;;
    "review")
      run_review_loop
      ;;
    "complete")
      log_info "Pipeline already complete for this feature."
      exit 0
      ;;
    *)
      log_error "Unknown phase: $current_phase"
      exit 1
      ;;
  esac

  # Final summary
  echo ""
  log_phase "PIPELINE COMPLETE"
  notify "Pipeline Complete" "$feature — all agents have finished."

  echo "  Next steps:"
  echo "    1. Review the quality gate results in state.json"
  echo "    2. Merge approved PRs"
  echo "    3. Archive: mv product/state.json product/archive/"
  echo ""
}

main "$@"
