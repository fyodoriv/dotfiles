#!/bin/bash
# task-backend.sh — read the task backend a repo declares. Source it; do not run it.
# dotfiles: sourced-library (callers set PATH; the endpoint PATH bootstrap check skips it)
#
# One repo has one task source. A repo names it in the first of these files
# (read at the repo root):
#   1. Agentfile.yaml             top-level `task_backend:` (+ `repo:`)
#   2. .agents/tasks.config.yaml  the same keys
#   3. .tasksmd.json              `backend` (+ `repo`)
# Values: tasks-md (the default: the TASKS.md file), git-native,
# github-issues, jira.
#
# Used by agent-hooks/block-tasks-md-edit.sh, bin/add-task, and
# .github/scripts/check-one-task-source.sh. Plain sed, no yq or jq, so it is
# fast in a hook and works on the Ubuntu lint runner.

# _task_backend_yaml_key <file> <key>: the value of one top-level YAML key.
_task_backend_yaml_key() {
  [ -f "$1" ] || return 0
  sed -n -E "s/^$2:[[:space:]]*[\"']?([A-Za-z0-9._/-]+)[\"']?[[:space:]]*(#.*)?$/\\1/p" "$1" | head -n 1
}

# _task_backend_json_key <file> <key>: the value of one string key in a JSON file.
_task_backend_json_key() {
  [ -f "$1" ] || return 0
  tr '\n' ' ' < "$1" | sed -n -E "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"([^\"]*)\".*/\\1/p" | head -n 1
}

# task_backend_declared <root>: print the declared backend (tasks-md when
# nothing declares one). Return 3, with a message on stderr, when two files
# declare different backends.
task_backend_declared() {
  local root="$1" first="" source="" value file
  for file in Agentfile.yaml .agents/tasks.config.yaml .tasksmd.json; do
    case "$file" in
      *.json) value="$(_task_backend_json_key "$root/$file" backend)" ;;
      *) value="$(_task_backend_yaml_key "$root/$file" task_backend)" ;;
    esac
    [ -n "$value" ] || continue
    if [ -z "$first" ]; then
      first="$value"
      source="$file"
    elif [ "$value" != "$first" ]; then
      echo "task backend declarations disagree in $root: $source says $first, $file says $value" >&2
      printf '%s\n' "$first"
      return 3
    fi
  done
  printf '%s\n' "${first:-tasks-md}"
}

# task_backend_repo <root>: print the declared `owner/repo`, or nothing.
task_backend_repo() {
  local root="$1" value file
  for file in Agentfile.yaml .agents/tasks.config.yaml .tasksmd.json; do
    case "$file" in
      *.json) value="$(_task_backend_json_key "$root/$file" repo)" ;;
      *) value="$(_task_backend_yaml_key "$root/$file" repo)" ;;
    esac
    if [ -n "$value" ]; then
      printf '%s\n' "$value"
      return 0
    fi
  done
}
