#!/usr/bin/env bash
# Known-bad validation for check-dependabot-drift.sh (warn-only: always exit 0).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
checker="${here}/../standards/check-dependabot-drift.sh"
tmp="$(mktemp -d)"
trap 'rm -rf "${tmp}"' EXIT
pass=0; fail=0
_ok() { echo "  ok   $1"; pass=$((pass + 1)); }
_bad() { echo "  FAIL $1"; fail=$((fail + 1)); }

fx=""
fixture() {
  mkdir -p "${tmp}/$1/.github"
  printf '%s\n' "$2" >"${tmp}/$1/.github/dependabot.yml"
  fx="${tmp}/$1"
}
# run REPO: sets out and rc.
out=""; rc=0
run() { rc=0; out="$(bash "${checker}" "$1" 2>&1)" || rc=$?; }
# A yq that writes to stderr on success, then runs the real one.
real_yq="$(command -v yq)"
mkdir -p "${tmp}/noisy"
printf '#!/usr/bin/env bash\necho "noisy yq note" >&2\nexec "%s" "$@"\n' "${real_yq}" >"${tmp}/noisy/yq"
chmod +x "${tmp}/noisy/yq"
# warns LABEL REPO PATTERN...: exit 0 and every PATTERN in the output.
warns() {
  local label="$1" repo="$2" p; shift 2
  run "${repo}"
  [[ "${rc}" -eq 0 ]] || { _bad "${label}: rc=${rc} out=${out}"; return; }
  [[ "${out}" == *"::warning title=dependabot-drift::"* ]] || { _bad "${label}: no warning: ${out}"; return; }
  for p in "$@"; do
    [[ "${out}" == *"${p}"* ]] || { _bad "${label}: missing '${p}' in: ${out}"; return; }
  done
  _ok "${label}"
}
# clean LABEL REPO: exit 0 and no warning.
clean() {
  run "$2"
  if [[ "${rc}" -eq 0 && "${out}" != *"::warning"* ]]; then _ok "$1"; else _bad "$1: rc=${rc} out=${out}"; fi
}

ign=$'    ignore:\n      - dependency-name: "smartwatermelon/github-workflows*"'
gha() { # gha INTERVAL DAYS-LINE-OR-EMPTY WITH-IGNORE(y/n)
  local s=$'version: 2\nupdates:\n  - package-ecosystem: github-actions\n    directory: /\n    schedule:\n      interval: '"$1"
  [[ -z "$2" ]] || s+=$'\n    cooldown:\n      default-days: '"$2"
  [[ "$3" != y ]] || s+=$'\n'"${ign}"
  printf '%s' "${s}"
}

fixture ok "$(gha daily 3 y)"
clean "matching template is clean" "${fx}"
fixture weekly "$(gha weekly 3 y)"
warns "weekly interval warns" "${fx}" "updates[0] (github-actions /)" "schedule.interval" "found weekly" "expected daily" "dependabot.yml"
fixture cd7 "$(gha daily 7 y)"
warns "cooldown 7 warns" "${fx}" "cooldown.default-days" "found 7" "expected 3"
fixture cd2 "$(gha daily 2 y)"
warns "cooldown 2 warns" "${fx}" "found 2" "expected 3"
fixture nocd "$(gha daily '' y)"
warns "missing cooldown warns" "${fx}" "cooldown.default-days" "found (missing)" "expected 3"
fixture noign "$(gha daily 3 n)"
warns "actions entry without the ignore warns" "${fx}" "ignore" "smartwatermelon/github-workflows*"
fixture otherign "$(gha daily 3 n)"$'\n    ignore:\n      - dependency-name: "actions/checkout"'
warns "an unrelated ignore does not satisfy it" "${fx}" "smartwatermelon/github-workflows*"
fixture extraign "$(gha daily 3 y)"$'\n      - dependency-name: "actions/checkout"'
clean "extra ignores are allowed" "${fx}"
fixture npm $'version: 2\nupdates:\n  - package-ecosystem: npm\n    directory: /app\n    schedule:\n      interval: daily\n    cooldown:\n      default-days: 3'
clean "non-actions ecosystem without the ignore does not warn" "${fx}"
fixture multi "$(gha daily 3 y)"$'\n  - package-ecosystem: npm\n    directory: /app\n    schedule:\n      interval: weekly\n    cooldown:\n      default-days: 3'
warns "multi-entry file: only the drifting entry warns" "${fx}" "updates[1] (npm /app)" "schedule.interval"
if [[ "${out}" == *"updates[0]"* ]]; then _bad "multi-entry: entry 0 was flagged: ${out}"; else _ok "multi-entry: clean entry is not flagged"; fi
fixture all3 "$(gha weekly 7 n)"
warns "three drifts in one entry give three warnings" "${fx}" "schedule.interval" "cooldown.default-days" "ignore"
if [[ "$(grep -c '::warning' <<<"${out}")" -eq 3 ]]; then _ok "exactly three warning lines"; else _bad "warning count: ${out}"; fi
fixture dirs $'version: 2\nupdates:\n  - package-ecosystem: npm\n    directories: [/a, /b]\n    schedule:\n      interval: weekly\n    cooldown:\n      default-days: 3'
warns "directories list is named" "${fx}" "npm /a,/b"
fixture broken $'updates: [\n  - {'
warns "malformed YAML is reported, not fatal" "${fx}" "could not parse"
fixture scalar $'version: 2\nupdates:\n  - just-a-string'
warns "non-mapping entry is reported, not fatal" "${fx}" "could not parse"
fixture emptydir $'version: 2\nupdates:\n  - package-ecosystem: npm\n    directory: ""\n    schedule:\n      interval: weekly\n    cooldown:\n      default-days: 3'
warns "empty directory gets a placeholder and keeps the columns" "${fx}" "updates[0] (npm (no directory))" "schedule.interval found weekly"
fixture nodir $'version: 2\nupdates:\n  - package-ecosystem: npm\n    schedule:\n      interval: weekly\n    cooldown:\n      default-days: 3'
warns "missing directory gets a placeholder and keeps the columns" "${fx}" "updates[0] (npm (no directory))" "schedule.interval found weekly"
fixture noisyok "$(gha daily 3 y)"
rc=0; out="$(PATH="${tmp}/noisy:${PATH}" bash "${checker}" "${fx}" 2>&1)" || rc=$?
if [[ "${rc}" -eq 0 && "${out}" == *"::warning title=dependabot-drift::"*"yq wrote to stderr: noisy yq note"* && "${out}" != *"expected"* ]]; then _ok "yq stderr on success is a warning, not a data row"; else _bad "noisy yq: rc=${rc} out=${out}"; fi
mkdir -p "${tmp}/nofile"
run "${tmp}/nofile"
if [[ "${rc}" -eq 0 && "${out}" == *"::notice::no .github/dependabot.yml"* && "${out}" != *"::warning"* ]]; then _ok "no dependabot.yml is a notice"; else _bad "no file: rc=${rc} out=${out}"; fi
mkdir -p "${tmp}/yaml/.github"
gha weekly 3 y >"${tmp}/yaml/.github/dependabot.yaml"
warns ".yaml extension is read too" "${tmp}/yaml" "dependabot.yaml"
fixture noupd 'version: 2'
clean "no updates entries is clean (the cooldown check owns that)" "${fx}"
rc=0; bash "${checker}" >/dev/null 2>&1 || rc=$?
if [[ "${rc}" -ne 0 ]]; then _ok "missing argument is rejected"; else _bad "missing argument accepted"; fi

echo "${pass} passed, ${fail} failed"
((fail == 0))
