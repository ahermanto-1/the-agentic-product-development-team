#!/usr/bin/env python3
"""
Atomic state.json writer with file locking.

All agents must use this script to update state.json instead of writing it directly.
This prevents race conditions when multiple engineer/quality-gate agents run in parallel.

Usage:
  python3 ~/.claude/teams/product-dev/state-lock.py <command> [args...]

Commands:
  append-log        <state_file> <json_object>
  set-field         <state_file> <dot.path> <value_json>
  update-ticket     <state_file> <ticket_id> <json_patch_object>
  update-artifact   <state_file> <artifact_name> <json_patch_object>
  set-phase         <state_file> <phase> <status>
  upsert-review-queue <state_file> <json_object>

Examples:
  # Append a log entry
  python3 ~/.claude/teams/product-dev/state-lock.py append-log product/state.json \
    '{"agent":"engineer","timestamp":"2026-04-06T10:00:00Z","action":"opened PR","output":"https://...","notes":""}'

  # Update a ticket's fields
  python3 ~/.claude/teams/product-dev/state-lock.py update-ticket product/state.json ARI-25 \
    '{"status":"in_review","branch":"claude/ari-25-app-shell","pr_url":"https://github.com/..."}'

  # Update an artifact
  python3 ~/.claude/teams/product-dev/state-lock.py update-artifact product/state.json prd \
    '{"status":"approved","approved_by":"Arif","approved_date":"2026-04-06"}'

  # Set pipeline phase and status
  python3 ~/.claude/teams/product-dev/state-lock.py set-phase product/state.json engineering in_progress

  # Set any arbitrary field by dot-path
  python3 ~/.claude/teams/product-dev/state-lock.py set-field product/state.json human_approved true
"""

import fcntl
import json
import sys
import os
import time


def acquire_lock(lock_path: str, timeout: int = 30):
    """Acquire an exclusive lock file, waiting up to timeout seconds."""
    lock_file = open(lock_path, 'w')
    deadline = time.time() + timeout
    while True:
        try:
            fcntl.flock(lock_file, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return lock_file
        except BlockingIOError:
            if time.time() > deadline:
                lock_file.close()
                raise TimeoutError(f"Could not acquire lock on {lock_path} within {timeout}s")
            time.sleep(0.1)


def release_lock(lock_file):
    fcntl.flock(lock_file, fcntl.LOCK_UN)
    lock_file.close()


def read_state(state_file: str) -> dict:
    with open(state_file, 'r') as f:
        return json.load(f)


def write_state(state_file: str, data: dict):
    # Write to a temp file then rename for atomicity
    tmp = state_file + '.tmp'
    with open(tmp, 'w') as f:
        json.dump(data, f, indent=2)
    os.replace(tmp, state_file)


def with_lock(state_file: str, fn):
    lock_path = state_file + '.lock'
    lock_file = acquire_lock(lock_path)
    try:
        data = read_state(state_file)
        fn(data)
        write_state(state_file, data)
    finally:
        release_lock(lock_file)


def cmd_append_log(state_file: str, log_json: str):
    entry = json.loads(log_json)
    def apply(data):
        data.setdefault('agent_log', []).append(entry)
    with_lock(state_file, apply)
    print(f"[state-lock] Appended log entry: {entry.get('action', '?')}")


def cmd_set_field(state_file: str, dot_path: str, value_json: str):
    value = json.loads(value_json)
    keys = dot_path.split('.')
    def apply(data):
        obj = data
        for k in keys[:-1]:
            obj = obj.setdefault(k, {})
        obj[keys[-1]] = value
    with_lock(state_file, apply)
    print(f"[state-lock] Set {dot_path} = {value}")


def cmd_update_ticket(state_file: str, ticket_id: str, patch_json: str):
    patch = json.loads(patch_json)
    def apply(data):
        for t in data.get('tickets', []):
            if t['id'] == ticket_id:
                t.update(patch)
                return
        raise ValueError(f"Ticket {ticket_id} not found in state.json")
    with_lock(state_file, apply)
    print(f"[state-lock] Updated ticket {ticket_id}: {list(patch.keys())}")


def cmd_update_artifact(state_file: str, artifact_name: str, patch_json: str):
    patch = json.loads(patch_json)
    def apply(data):
        artifact = data.get('artifacts', {}).get(artifact_name)
        if artifact is None:
            raise ValueError(f"Artifact '{artifact_name}' not found in state.json")
        artifact.update(patch)
    with_lock(state_file, apply)
    print(f"[state-lock] Updated artifact {artifact_name}: {list(patch.keys())}")


def cmd_set_phase(state_file: str, phase: str, status: str):
    def apply(data):
        data['pipeline_phase'] = phase
        data['pipeline_status'] = status
    with_lock(state_file, apply)
    print(f"[state-lock] Set pipeline_phase={phase}, pipeline_status={status}")


def cmd_upsert_review_queue(state_file: str, entry_json: str):
    entry = json.loads(entry_json)
    ticket_id = entry.get('ticket_id')
    def apply(data):
        queue = data.setdefault('review_queue', [])
        for existing in queue:
            if existing.get('ticket_id') == ticket_id:
                existing.update(entry)
                return
        queue.append(entry)
    with_lock(state_file, apply)
    print(f"[state-lock] Upserted review_queue entry for {ticket_id}")


COMMANDS = {
    'append-log': cmd_append_log,
    'set-field': cmd_set_field,
    'update-ticket': cmd_update_ticket,
    'update-artifact': cmd_update_artifact,
    'set-phase': cmd_set_phase,
    'upsert-review-queue': cmd_upsert_review_queue,
}


def main():
    if len(sys.argv) < 2 or sys.argv[1] not in COMMANDS:
        print(__doc__)
        sys.exit(1)

    cmd = sys.argv[1]
    args = sys.argv[2:]

    try:
        COMMANDS[cmd](*args)
    except (TypeError, IndexError) as e:
        print(f"[state-lock] ERROR: wrong number of arguments for '{cmd}': {e}", file=sys.stderr)
        sys.exit(1)
    except ValueError as e:
        print(f"[state-lock] ERROR: {e}", file=sys.stderr)
        sys.exit(1)
    except TimeoutError as e:
        print(f"[state-lock] ERROR: lock timeout — {e}", file=sys.stderr)
        sys.exit(1)
    except json.JSONDecodeError as e:
        print(f"[state-lock] ERROR: invalid JSON argument — {e}", file=sys.stderr)
        sys.exit(1)


if __name__ == '__main__':
    main()
