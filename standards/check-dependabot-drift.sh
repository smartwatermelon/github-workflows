#!/usr/bin/env bash
# check-dependabot-drift.sh <repo-dir>: warn-only; see github-workflows#231.
set -euo pipefail

# Expected values come from smartwatermelon/repo-template; hardcoded, no fetch.

repo="${1:?usage: check-dependabot-drift.sh <repo-dir>}"
want_interval="daily"
want_days="3"
want_ignore="smartwatermelon/github-workflows*"
title="dependabot-drift"

# Encode %, CR, LF for annotations.
_esc() {
  local s="$1"
  s="${s//'%'/%25}"
  s="${s//$'\r'/%0D}"
  s="${s//$'\n'/%0A}"
  printf '%s' "${s}"
}
_warn() { echo "::warning title=${title}::$(_esc "$1")"; }

cfg=""
for f in "${repo}/.github/dependabot.yml" "${repo}/.github/dependabot.yaml"; do
  if [[ -f "${f}" ]]; then cfg="${f}"; break; fi
done
if [[ -z "${cfg}" ]]; then
  echo "::notice::no .github/dependabot.yml"
  exit 0
fi
where="${cfg#"${repo}"/}"

# Warn-only, but never skip silently.
if ! command -v yq >/dev/null; then
  _warn "${where} is present but yq is not installed; drift not checked"
  exit 0
fi

# One row per entry; the unit separator never collapses an empty field.
sep=$'\x1f'
errf="$(mktemp)"
trap 'rm -f "${errf}"' EXIT
if ! rows="$(SEP="${sep}" WANT_IGNORE="${want_ignore}" yq -r '
    .updates // [] | to_entries | .[] |
    select((.value | type) != "!!map") |= (.value = {"package-ecosystem": "NOT-A-MAPPING"}) |
    [ (.key | tostring),
      (.value["package-ecosystem"] // "?"),
      ((.value.directory // (.value.directories // [] | join(","))) | (select(. != "") // "(no directory)")),
      (.value.schedule.interval // "(missing)" | tostring),
      (.value.cooldown["default-days"] // "(missing)" | tostring),
      ((.value.ignore // []) | map(select(.["dependency-name"] == strenv(WANT_IGNORE))) | length > 0 | tostring)
    ] | join(strenv(SEP))' "${cfg}" 2>"${errf}")"; then
  _warn "${where}: could not parse, drift not checked: ${rows} $(<"${errf}")"
  exit 0
fi
if [[ -s "${errf}" ]]; then
  _warn "${where}: yq wrote to stderr: $(<"${errf}")"
fi

warned=0
while IFS="${sep}" read -r idx eco dir interval days has_ignore; do
  [[ -n "${idx}" ]] || continue
  label="${where} updates[${idx}] (${eco} ${dir})"
  if [[ "${eco}" == "NOT-A-MAPPING" ]]; then
    _warn "${where} updates[${idx}]: entry is not a mapping, could not parse; drift not checked"
    warned=$((warned + 1))
    continue
  fi
  if [[ "${interval}" != "${want_interval}" ]]; then
    _warn "${label}: schedule.interval found ${interval}, expected ${want_interval} (smartwatermelon/repo-template)"
    warned=$((warned + 1))
  fi
  if [[ "${days}" != "${want_days}" ]]; then
    _warn "${label}: cooldown.default-days found ${days}, expected ${want_days} (smartwatermelon/repo-template)"
    warned=$((warned + 1))
  fi
  if [[ "${eco}" == "github-actions" && "${has_ignore}" != "true" ]]; then
    _warn "${label}: ignore found no dependency-name ${want_ignore}, expected it listed (smartwatermelon/repo-template)"
    warned=$((warned + 1))
  fi
done <<<"${rows}"

if ((warned == 0)); then
  echo "dependabot drift: no drift from the template (${where})"
fi
exit 0
