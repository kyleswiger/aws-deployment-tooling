#!/usr/bin/env bash
#
# Apply the shared default-branch ruleset to one or more GitHub repositories.
#
#   ./scripts/apply-branch-ruleset.sh kyleswiger/repo-a kyleswiger/repo-b
#   ./scripts/apply-branch-ruleset.sh --ruleset ./my-ruleset.json owner/repo
#   ./scripts/apply-branch-ruleset.sh --dry-run owner/repo
#   ./scripts/apply-branch-ruleset.sh --replace-checks owner/repo
#
# Idempotent: matches an existing ruleset by its `name` and updates it in place,
# otherwise creates a new one. Re-running never produces duplicates.
#
# An update keeps the required status checks the repo already has that the
# template does not list (a repo's own test jobs), so re-applying the shared
# template never silently drops them. --replace-checks sends the template as is.
#
# Exits non-zero if any repo failed or was skipped.
#
# Requires: gh (authenticated), jq.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RULESET_FILE="${SCRIPT_DIR}/../templates/github-rulesets/default-branch-protection.json"
DRY_RUN=0
REPLACE_CHECKS=0
REPOS=()

usage() {
  sed -n '2,19p' "${BASH_SOURCE[0]}" | sed 's/^#\s\?//'
  exit "${1:-0}"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ruleset) RULESET_FILE="$2"; shift 2 ;;
    --dry-run) DRY_RUN=1; shift ;;
    --replace-checks) REPLACE_CHECKS=1; shift ;;
    -h|--help) usage 0 ;;
    -*) echo "unknown flag: $1" >&2; usage 1 ;;
    *) REPOS+=("$1"); shift ;;
  esac
done

[[ ${#REPOS[@]} -gt 0 ]] || usage 1

for cmd in gh jq; do
  command -v "$cmd" >/dev/null || { echo "error: $cmd is required" >&2; exit 1; }
done

[[ -f "$RULESET_FILE" ]] || { echo "error: no ruleset file at $RULESET_FILE" >&2; exit 1; }
jq empty "$RULESET_FILE" || { echo "error: $RULESET_FILE is not valid JSON" >&2; exit 1; }

RULESET_NAME="$(jq -r '.name' "$RULESET_FILE")"
failed=0

# Contexts required by the live ruleset ($cur, on stdin for the first filter)
# that the template does not list.
# shellcheck disable=SC2016
KEPT_CHECKS_FILTER='
  ([$tpl[0].rules[]? | select(.type == "required_status_checks")
    | .parameters.required_status_checks[]?.context]) as $want
  | [.rules[]? | select(.type == "required_status_checks")
     | .parameters.required_status_checks[]?.context]
  | map(select(. as $c | $want | index($c) | not)) | .[]'

# The template, with the live ruleset's extra checks added. The template wins
# for a context both list. If the template has no status-check rule at all, the
# live one is carried over whole.
# shellcheck disable=SC2016
MERGE_CHECKS_FILTER='
  ([$cur.rules[]? | select(.type == "required_status_checks")] | first) as $live
  | ($live.parameters.required_status_checks // []) as $have
  | if any(.rules[]?; .type == "required_status_checks") then
      .rules |= map(
        if .type == "required_status_checks" then
          .parameters.required_status_checks |= (
            . as $tplc
            | $tplc + ($have | map(select(.context as $c | $tplc | map(.context) | index($c) | not)))
          )
        else . end)
    elif $live != null then
      .rules += [$live]
    else . end'

for repo in "${REPOS[@]}"; do
  echo "==> ${repo}"

  # `gh api` exits non-zero on 4xx; capture the body so we can explain the
  # common failures (private repo without Pro, missing repo) instead of
  # dumping a raw REST error.
  if ! existing="$(gh api "repos/${repo}/rulesets" 2>&1)"; then
    if grep -q "Upgrade to GitHub Pro" <<<"$existing"; then
      echo "    SKIPPED: rulesets require GitHub Pro on private repos." >&2
      echo "    Make the repo public or upgrade, then re-run this script." >&2
      failed=1
    else
      echo "    FAILED: ${existing}" >&2
      failed=1
    fi
    continue
  fi

  ruleset_id="$(jq -r --arg n "$RULESET_NAME" \
    'map(select(.name == $n)) | first | .id // empty' <<<"$existing")"

  if [[ -n "$ruleset_id" ]]; then
    method=PUT
    endpoint="repos/${repo}/rulesets/${ruleset_id}"
    action="update existing ruleset ${ruleset_id}"
  else
    method=POST
    endpoint="repos/${repo}/rulesets"
    action="create ruleset"
  fi

  payload="$(cat "$RULESET_FILE")"
  if [[ "$method" == PUT && $REPLACE_CHECKS -eq 0 ]]; then
    # The list endpoint omits rules; read the ruleset itself.
    if ! current="$(gh api "$endpoint" 2>&1)"; then
      echo "    FAILED: could not read ruleset ${ruleset_id}: ${current}" >&2
      failed=1
      continue
    fi
    kept="$(jq -r --slurpfile tpl "$RULESET_FILE" "$KEPT_CHECKS_FILTER" <<<"$current")"
    if [[ -n "$kept" ]]; then
      echo "    keeping repo-specific required checks: ${kept//$'\n'/, }"
      payload="$(jq --argjson cur "$current" "$MERGE_CHECKS_FILTER" "$RULESET_FILE")"
    fi
  fi

  if [[ $DRY_RUN -eq 1 ]]; then
    echo "    DRY RUN: would ${action} via ${method} ${endpoint}"
    continue
  fi

  echo "    ${action}..."
  if ! result="$(gh api --method "$method" "$endpoint" --input - <<<"$payload" 2>&1)"; then
    echo "    FAILED: ${result}" >&2
    failed=1
    continue
  fi

  echo "    OK: $(jq -r '"\(.name) (id \(.id)) enforcement=\(.enforcement)"' <<<"$result")"
done

exit "$failed"
