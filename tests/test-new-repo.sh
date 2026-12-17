#!/usr/bin/env bash
# Tests new-repo.sh against tests/stub-new-repo/gh, which records its calls.
# The real gh is never called.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../new-repo.sh"
unset BASH_ENV
pass=0; fail=0
tmp_dirs=()
trap 'rm -rf "${tmp_dirs[@]}"' EXIT
_ok() { echo "  ok   $1"; pass=$((pass + 1)); }
_bad() { echo "  FAIL $1"; fail=$((fail + 1)); }

_fixture() {
  STUB_DIR="$(mktemp -d)"; export STUB_DIR
  tmp_dirs+=("${STUB_DIR}")
  : >"${STUB_DIR}/calls.log"
  unset STUB_FAIL_ON
}
# _run ARGS...: run the script with the stub gh first on PATH; sets rc and output.
_run() {
  rc=0
  output="$(PATH="${here}/stub-new-repo:${PATH}" bash "${script}" "$@" 2>&1)" || rc=$?
}
_called() { grep -qxF -- "$1" "${STUB_DIR}/calls.log"; }
_t() { # _t DESC CMD...: ok if CMD succeeds, FAIL otherwise
  local d="$1"
  shift
  if "$@"; then _ok "${d}"; else _bad "${d}"; fi
}
_not() { if "$@"; then return 1; else return 0; fi; }
_rc_zero() { [[ "${rc}" -eq 0 ]]; }
_rc_nonzero() { [[ "${rc}" -ne 0 ]]; }
_out_has() { grep -q -- "$1" <<<"${output}"; }
_no_calls() { [[ ! -s "${STUB_DIR}/calls.log" ]]; }
_ncalls() { [[ "$(grep -c '' "${STUB_DIR}/calls.log")" -eq "$1" ]]; }
_calls_lack() { ! grep -qi -- "$1" "${STUB_DIR}/calls.log"; }

# --- smartwatermelon: all calls, default public ------------------------
_fixture
_run smartwatermelon/foo
_t "swm exits 0" _rc_zero
_t "swm create is public by default" _called "repo create smartwatermelon/foo --template smartwatermelon/repo-template --public"
_t "swm can_approve call" _called "api -X PUT repos/smartwatermelon/foo/actions/permissions/workflow -F can_approve_pull_request_reviews=true -f default_workflow_permissions=read"
_t "swm delete_branch_on_merge call" _called "api -X PATCH repos/smartwatermelon/foo -F delete_branch_on_merge=true"
_t "swm vulnerability-alerts call" _called "api -X PUT repos/smartwatermelon/foo/vulnerability-alerts"
_t "swm automated-security-fixes call" _called "api -X PUT repos/smartwatermelon/foo/automated-security-fixes"
_t "swm makes exactly 5 gh calls" _ncalls 5
_t "swm prints next steps" _out_has "Next steps for the owner"
_t "next steps name the model ruleset" _out_has "12712615"
_t "no ruleset call is made" _calls_lack "rulesets"

# --- nightowlstudiollc: default private, same settings ----------------
_fixture
_run nightowlstudiollc/bar
_t "nos exits 0" _rc_zero
_t "nos create is private by default" _called "repo create nightowlstudiollc/bar --template smartwatermelon/repo-template --private"
_t "nos delete_branch_on_merge call" _called "api -X PATCH repos/nightowlstudiollc/bar -F delete_branch_on_merge=true"
_t "nos vulnerability-alerts call" _called "api -X PUT repos/nightowlstudiollc/bar/vulnerability-alerts"
_t "nos automated-security-fixes call" _called "api -X PUT repos/nightowlstudiollc/bar/automated-security-fixes"

# --- explicit visibility overrides the default ------------------------
_fixture
_run nightowlstudiollc/site --public
_t "nos --public override" _called "repo create nightowlstudiollc/site --template smartwatermelon/repo-template --public"
_fixture
_run smartwatermelon/foo --private
_t "swm --private override" _called "repo create smartwatermelon/foo --template smartwatermelon/repo-template --private"

# --- refusals make no gh call -----------------------------------------
_fixture
_run someoneelse/foo
_t "unknown owner refused" _rc_nonzero
_t "unknown owner message is clear" _out_has "not allowed"
_t "unknown owner makes no gh call" _no_calls

_fixture
_run smartwatermelon/bad/name
_t "name with a slash refused" _rc_nonzero
_run "smartwatermelon/bad name"
_t "name with a space refused" _rc_nonzero
_run foo
_t "missing owner refused" _rc_nonzero
_run smartwatermelon/foo --bogus
_t "unknown flag refused" _rc_nonzero
_t "bad input makes no gh call" _no_calls

# --- a failing step stops the script, naming the step -----------------
for pair in "repo create|Creating" "delete_branch_on_merge|delete_branch_on_merge" \
  "vulnerability-alerts|Dependabot alerts" "automated-security-fixes|security updates" \
  "actions/permissions/workflow|can_approve"; do
  _fixture
  STUB_FAIL_ON="${pair%%|*}"; export STUB_FAIL_ON
  _run smartwatermelon/foo
  _t "failure on '${pair%%|*}' exits non-zero" _rc_nonzero
  _t "failure on '${pair%%|*}' names the step" _out_has "step failed: .*${pair##*|}"
  _t "failure on '${pair%%|*}' prints no success block" _not _out_has "Next steps for the owner"
done
# A late failure stops after the earlier calls and runs nothing after.
_fixture
STUB_FAIL_ON="vulnerability-alerts"; export STUB_FAIL_ON
_run smartwatermelon/foo
_t "no step runs after a failure" _not _called "api -X PUT repos/smartwatermelon/foo/automated-security-fixes"

echo "${pass} passed, ${fail} failed"
[[ "${fail}" -eq 0 ]]
