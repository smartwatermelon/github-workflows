#!/usr/bin/env bash
# Bootstrap a new smartwatermelon or nightowlstudiollc repo. Usage and steps: README, "New-repo bootstrap script".

set -euo pipefail

if [[ "${BASH_VERSINFO[0]}" -lt 4 ]]; then
  printf "Error: bash 4.0+ required (found %s). Run as: ./%s\n" \
    "${BASH_VERSION}" "${0##*/}" >&2
  exit 1
fi

TEMPLATE="smartwatermelon/repo-template"

usage() {
  printf "Usage: %s <owner>/<name> [--public|--private]\n" "${0##*/}" >&2
  printf "  owner: smartwatermelon (default public) or nightowlstudiollc (default private)\n" >&2
  exit 1
}

[[ $# -ge 1 ]] || usage
REPO="$1"
shift

[[ "${REPO}" == */* ]] || {
  printf "Error: '%s' is not <owner>/<name>\n" "${REPO}" >&2
  usage
}
OWNER="${REPO%%/*}"
NAME="${REPO#*/}"

case "${OWNER}" in
  smartwatermelon) VISIBILITY="--public" ;;
  nightowlstudiollc) VISIBILITY="--private" ;;
  *)
    printf "Error: owner '%s' is not allowed. Use smartwatermelon or nightowlstudiollc.\n" "${OWNER}" >&2
    usage
    ;;
esac

[[ "${NAME}" =~ ^[a-zA-Z0-9_.-]+$ ]] || {
  printf "Error: invalid repo name '%s' - must match [a-zA-Z0-9_.-]+\n" "${NAME}" >&2
  usage
}

if [[ $# -gt 1 ]]; then
  printf "Error: too many arguments\n" >&2
  usage
fi
case "${1:-}" in
  "") ;;
  --public) VISIBILITY="--public" ;;
  --private) VISIBILITY="--private" ;;
  *)
    printf "Error: unrecognized argument '%s'\n" "${1}" >&2
    usage
    ;;
esac

# step NAME CMD...: run CMD; on failure name the step and stop.
step() {
  local name="$1"
  shift
  echo "==> ${name}"
  "$@" || {
    printf "Error: step failed: %s\n" "${name}" >&2
    exit 1
  }
}

step "Creating ${REPO} from ${TEMPLATE} (${VISIBILITY#--})" \
  gh repo create "${REPO}" --template "${TEMPLATE}" "${VISIBILITY}"

step "Setting can_approve_pull_request_reviews=true (required for dependabot-auto-merge.yml)" \
  gh api -X PUT "repos/${REPO}/actions/permissions/workflow" \
  -F can_approve_pull_request_reviews=true \
  -f default_workflow_permissions=read

step "Setting delete_branch_on_merge=true" \
  gh api -X PATCH "repos/${REPO}" -F delete_branch_on_merge=true

step "Enabling Dependabot alerts" \
  gh api -X PUT "repos/${REPO}/vulnerability-alerts"

step "Enabling Dependabot security updates" \
  gh api -X PUT "repos/${REPO}/automated-security-fixes"

cat <<EOT

==> ${REPO} created and configured.

Next steps for the owner (the script cannot do these):
  1. Apply the standard main ruleset to ${REPO}. Only the owner's personal
     account may write rulesets. Use the claude-wrapper ruleset (id 12712615)
     as the model.
  2. Add a CI workflow with a code check job. The Dependabot auto-merge gate
     merges nothing without one.
  3. If the repo needs review mode, add it to the merge-lock policy.
  4. Optional: add 'standards-check / run-standards-check' as a required
     status check.
EOT
