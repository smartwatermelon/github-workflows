#!/usr/bin/env bash
# Tests dependabot-auto-merge.yml's policy, gate, merge and label run:
# blocks, extracted with yq, against tests/stub-dependabot/gh.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
wf="${here}/../.github/workflows/dependabot-auto-merge.yml"
unset -f gh 2>/dev/null || true
unset BASH_ENV
pass=0; fail=0
tmp_dirs=()
trap 'rm -rf "${tmp_dirs[@]}"' EXIT
_ok() { echo "  ok   $1"; pass=$((pass + 1)); }
_bad() { echo "  FAIL $1"; fail=$((fail + 1)); }

_step() { # _step NAME: the run: block of the named step
  yq ".jobs.auto-merge.steps[] | select(.name == \"$1\") | .run" "${wf}"
}
policy_sh="$(_step 'Decide if PR can be evaluated')"
gate_sh="$(_step 'Wait for all checks')"
merge_sh="$(_step 'Approve and merge')"
label_sh="$(_step 'Label blocked PR')"
for s in "${policy_sh}" "${gate_sh}" "${merge_sh}" "${label_sh}"; do
  [[ -n "${s}" && "${s}" != "null" ]] || { echo "could not extract run blocks"; exit 1; }
done

_fixture() {
  STUB_DIR="$(mktemp -d)"; export STUB_DIR
  tmp_dirs+=("${STUB_DIR}")
  : >"${STUB_DIR}/calls.log"
  : >"${STUB_DIR}/out"
}
_out() { sed -n "s/^$1=//p" "${STUB_DIR}/out"; }
_called() { grep -qF -- "$1" "${STUB_DIR}/calls.log"; }

# --- policy step -------------------------------------------------------
# _dep NAME PREV NEW: one updated-dependencies-json entry, as fetch-metadata writes it.
_dep() { jq -cn --arg n "$1" --arg p "$2" --arg v "$3" '{dependencyName: $n, prevVersion: $p, newVersion: $v}'; }
# _file NAME PATCH: one entry of the PR files API. PATCH "-" means no patch (too large).
_file() {
  if [[ "$2" == "-" ]]; then jq -cn --arg f "$1" '{filename: $f}'; return; fi
  jq -cn --arg f "$1" --arg p "$2" '{filename: $f, patch: $p}'
}
_deps() { # _deps NAME PREV NEW ...: an updated-dependencies-json array
  local all="[]"
  while (($# >= 3)); do
    all="$(jq -c --arg n "$1" --arg p "$2" --arg v "$3" '. + [{dependencyName: $n, prevVersion: $p, newVersion: $v}]' <<<"${all}")"
    shift 3
  done
  printf '%s\n' "${all}"
}
_files() { # _files NAME PATCH ...: a PR files API body
  local all="[]" one
  while (($# >= 2)); do
    one="$(_file "$1" "$2")"
    all="$(jq -c --argjson o "${one}" '. + [$o]' <<<"${all}")"
    shift 2
  done
  printf '%s\n' "${all}"
}
default_files="$(_files package.json $'@@ -1 +1 @@\n-  "x": "1.0.0"\n+  "x": "1.0.1"')"
# policy PREV NEW DEPS: sets decision, reason, out. Env: DEPS_JSON, FILES (files API body), FILES_FAIL=1.
policy() {
  _fixture
  local deps_json="${DEPS_JSON-}" name
  if [[ -z "${DEPS_JSON+x}" ]]; then
    deps_json="$(
      tr ',' '\n' <<<"$3" | sed -E 's@^[[:space:]]+|[[:space:]]+$@@g' | { grep -v '^$' || true; } \
        | while IFS= read -r name; do _dep "${name}" "$1" "$2"; done | jq -sc .
    )"
  fi
  printf '%s\n' "${FILES-${default_files}}" >"${STUB_DIR}/files.json"
  if [[ -n "${FILES_FAIL-}" ]]; then : >"${STUB_DIR}/fail.api"; fi
  rc=0
  out="$(PATH="${here}/stub-dependabot:${PATH}" GH_TOKEN=ambient REPO=acme/site PR_NUMBER=7 \
    PREV_VERSION="$1" NEW_VERSION="$2" DEP_NAMES="$3" ALLOW_MAJOR="${4-false}" \
    DEPS_JSON="${deps_json}" SANITY_CHECKS="${SANITY-tests}" PR_BODY="${BODY-}" \
    TRUSTED_NAMESPACES="${5-}" GITHUB_OUTPUT="${STUB_DIR}/out" \
    bash -c "${policy_sh}" 2>&1)" || rc=$?
  decision="$(_out decision)"; reason="$(_out reason)"
}
_expect_policy() { # label expected-decision [notice-substring]
  if [[ "${rc}" -eq 0 && "${decision}" == "$2" ]] && grep -qF -- "${3-}" <<<"${out}"; then
    _ok "$1"
  else
    _bad "$1: rc=${rc} decision='${decision}' out=${out}"
  fi
}
_expect_reason() { # label reason [notice-substring]: blocked with that reason
  if [[ "${rc}" -eq 0 && "${decision}" == blocked && "${reason}" == "$2" ]] \
    && grep -qF -- "${3-}" <<<"${out}"; then
    _ok "$1"
  else
    _bad "$1: rc=${rc} decision='${decision}' reason='${reason}' out=${out}"
  fi
}
_expect_downgrade() { # label [notice-substring]: blocked, reason downgrade
  _expect_reason "$1" downgrade "${2-}"
}

policy 5.9.3 6.0.3 typescript
_expect_policy "single untrusted major -> gate (was skip in v2)" gate "major v5 -> v6"
policy 5.9.3 6.0.3 "typescript, eslint"
_expect_policy "grouped PR -> gate (was skip in v2)" gate "group of 2"
policy 5.9.3 5.10.0 typescript
_expect_policy "single minor -> gate, not --auto" gate "patch/minor within v5"
if _called "api repos/acme/site/pulls/7/files --paginate [token=ambient]"; then
  _ok "policy reads the PR's changed files through the API"
else
  _bad "files API not read: $(<"${STUB_DIR}/calls.log")"
fi
policy abc def typescript
_expect_downgrade "unparseable versions -> downgrade (fail closed, was gate in v3.1)" "typescript abc -> def"

# --- downgrade: metadata check (v3.2) ---
# The 2026-11-02 PRs: tag dependabot-auto-merge-v2.1.0 read as newer than v3.1.0.
gate_pin=smartwatermelon/github-workflows/.github/workflows/dependabot-auto-merge.yml
policy dependabot-auto-merge-v3.1.0 2.1.0 "${gate_pin}"
_expect_downgrade "dependabot-auto-merge-v3.1.0 -> 2.1.0 -> downgrade" \
  "${gate_pin} dependabot-auto-merge-v3.1.0 -> 2.1.0"
# fetch-metadata's "from v?\d" regex drops a prefixed tag, so prev may arrive empty.
policy "" 2.1.0 "${gate_pin}"
_expect_downgrade "empty previous version -> downgrade" "${gate_pin}"
policy 1.0.0 "" foo
_expect_downgrade "empty new version -> downgrade" "foo 1.0.0 -> "
fx="$(_deps typescript 5.9.3 5.10.0 eslint 9.1.0 9.0.5 vite 8.2.2 8.3.4)"
DEPS_JSON="${fx}" policy 5.9.3 5.10.0 "typescript, eslint, vite"
_expect_downgrade "group with one dependency going down -> downgrade" "eslint 9.1.0 -> 9.0.5"
policy v3 dependabot-auto-merge-v3 foo
_expect_downgrade "tag prefix change -> downgrade" "foo v3 -> dependabot-auto-merge-v3"
policy v3.1.0 dependabot-auto-merge-v3.1.0 foo
_expect_downgrade "equal versions, different prefixes -> downgrade"
policy dependabot-auto-merge-v3.1.0 dependabot-auto-merge-v3.0.9 foo
_expect_downgrade "same prefix, lower version -> downgrade"
policy 2.0.0 1.9.9 foo
_expect_downgrade "plain lower version -> downgrade"
policy 1.10.0 1.9.0 foo
_expect_downgrade "1.10.0 -> 1.9.0 is numeric, not lexical -> downgrade"
policy 1.0.0 1.0.0 foo
_expect_downgrade "equal versions -> downgrade (no increase)"
policy 1.2.0 1.2.0-rc1 foo
_expect_downgrade "release -> prerelease of the same base -> downgrade"
policy 1.2.0-rc2 1.2.0-rc1 foo
_expect_downgrade "later prerelease -> earlier prerelease -> downgrade"
policy 5fda3b95a4ea91299a34e894583c3862153e4b97 6d4fd22b20465ccc0f7354476588e8df7c9ca0e0 actions/setup-python
_expect_downgrade "commit SHAs are not comparable -> downgrade"
policy abcdef1 abcdef2 foo
_expect_downgrade "short SHAs with shared leading letters are not versions -> downgrade"
policy eef6144 b4ffde6 foo
_expect_downgrade "short SHAs starting with letters -> downgrade"
# "Removes `uuid`" PRs (tensegrity#136): the parent upgrade drops uuid; fetch-metadata gives it no versions.
rm_body=$'Removes [uuid](https://x). It\'s no longer used.\n\nRemoves `uuid`\nUpdates `@expo/config-plugins` from 54.0.4 to 54.0.6'
fx="$(_deps uuid "" "" @expo/config-plugins 54.0.4 54.0.6)"
BODY="${rm_body}" DEPS_JSON="${fx}" policy "" "" "uuid, @expo/config-plugins"
_expect_policy "removed dependency named in a Removes line -> gate" gate "uuid removed"
DEPS_JSON="${fx}" policy "" "" "uuid, @expo/config-plugins"
_expect_downgrade "no versions and no Removes line -> downgrade" "uuid"
BODY=$'Removes `lodash`' DEPS_JSON="${fx}" policy "" "" "uuid, @expo/config-plugins"
_expect_downgrade "Removes line names another package -> downgrade" "uuid"
BODY=$'see Removes `uuid` above' DEPS_JSON="${fx}" policy "" "" "uuid, @expo/config-plugins"
_expect_downgrade "Removes text not on its own line -> downgrade" "uuid"
fx="$(_deps uuid "" "" @expo/config-plugins 54.0.6 54.0.4)"
BODY="${rm_body}" DEPS_JSON="${fx}" policy "" "" "uuid, @expo/config-plugins"
_expect_downgrade "removal plus a parent going down -> downgrade" "@expo/config-plugins 54.0.6 -> 54.0.4"
BODY=$'Removes `foo`' policy "" 2.1.0 foo
_expect_downgrade "Removes line does not excuse an empty previous version" "foo  -> 2.1.0"
BODY=$'Removes `foo`' policy 1.0.0 "" foo
_expect_downgrade "Removes line does not excuse a lone empty new version" "foo 1.0.0 -> "
DEPS_JSON="not json" policy 1.0.0 1.0.1 foo
if [[ "${decision}" == blocked && "${reason}" == cannot-evaluate ]]; then
  _ok "unreadable updated-dependencies-json -> cannot-evaluate"
else
  _bad "unreadable deps json: decision='${decision}' reason='${reason}' out=${out}"
fi
fx="[]"
DEPS_JSON="${fx}" policy 1.0.0 1.0.1 foo
if [[ "${decision}" == blocked && "${reason}" == cannot-evaluate ]]; then
  _ok "empty updated-dependencies-json -> cannot-evaluate"
else
  _bad "empty deps json: decision='${decision}' reason='${reason}' out=${out}"
fi
SANITY="" policy 2.0.0 1.0.0 foo
_expect_downgrade "a downgrade is labeled downgrade even with no sanity_checks"
for pair in 7.0.0:7.1.0 v4:v5 1.0.261:1.0.262 2026.8.19:2026.10.21 83.0.0:84.1.0 1.3.3:1.4.2 \
  1.2.0-rc1:1.2.0 1.2.0-rc1:1.2.0-rc2 1.2.0:1.3.0-rc1 dependabot-auto-merge-v3.1.0:dependabot-auto-merge-v3.2.0; do
  policy "${pair%%:*}" "${pair#*:}" foo
  _expect_policy "upgrade ${pair%%:*} -> ${pair#*:} still reaches the gate" gate "foo ${pair%%:*} -> ${pair#*:}"
done
# The same name twice with two version pairs (tensegrity#125): each pair is checked.
fx="$(_deps fflate 0.8.2 0.8.3 fflate 0.6.10 0.6.11)"
DEPS_JSON="${fx}" policy 0.8.2 0.8.3 "fflate, fflate"
_expect_policy "same dependency twice, both up -> gate" gate "fflate 0.6.10 -> 0.6.11"

# --- downgrade: diff check (v3.2) -------------------------------------
pin_old="    uses: ${gate_pin}@dependabot-auto-merge-v3.1.0"
pin_new="    uses: ${gate_pin}@dependabot-auto-merge-v3.2.0"
fx="$(_files .github/workflows/dependabot-auto-merge.yml $'@@ -1 +1 @@\n-'"${pin_old}"$'\n+'"${pin_new}")"
FILES="${fx}" policy dependabot-auto-merge-v3.1.0 dependabot-auto-merge-v3.2.0 "${gate_pin}"
_expect_reason "first-party pin going up -> first-party-pin, never labeled downgrade (v3.3)" first-party-pin \
  "${gate_pin} dependabot-auto-merge-v3.1.0 -> dependabot-auto-merge-v3.2.0"
fx="$(_files .github/workflows/ci.yml $'@@ -1 +1 @@\n-      - uses: "SmartWatermelon/github-workflows@v1"\n+      - uses: "SmartWatermelon/github-workflows@v2"')"
FILES="${fx}" policy 1.0.0 2.0.0 foo
_expect_reason "first-party pin match is case-insensitive, quoted, repo-root action" first-party-pin

# --- first-party pins, name/vX.Y.Z tags (v3.3, dev-env#229) ---
_fp() { # _fp OLD_REF NEW_REF [OLD_COMMENT NEW_COMMENT]: a files body moving the gate pin
  local o="    uses: ${gate_pin}@$1" n="    uses: ${gate_pin}@$2"
  [[ -n "${3-}" ]] && o+=" # $3" && n+=" # $4"
  _files .github/workflows/dependabot-auto-merge.yml $'@@ -1 +1 @@\n-'"${o}"$'\n+'"${n}"
}
policy dependabot-auto-merge/v3.3.0 dependabot-auto-merge/v3.4.0 foo
_expect_policy "metadata: name/v3.3.0 -> name/v3.4.0 is an upgrade -> gate" gate
policy dependabot-auto-merge/v3.3.0 dependabot-auto-merge/v3.2.0 foo
_expect_downgrade "metadata: name/v3.3.0 -> name/v3.2.0 -> downgrade"
policy dependabot-auto-merge-v3.2.0 dependabot-auto-merge/v3.3.0 foo
_expect_downgrade "metadata: old name-v tag -> new name/v tag changes family -> downgrade"
fx="$(_fp dependabot-auto-merge/v3.3.0 dependabot-auto-merge/v3.4.0)"
FILES="${fx}" policy 3.3.0 3.4.0 "${gate_pin}"
_expect_reason "diff: name/v pin goes up -> first-party-pin" first-party-pin \
  "${gate_pin} dependabot-auto-merge/v3.3.0 -> dependabot-auto-merge/v3.4.0"
fx="$(_fp dependabot-auto-merge/v3.4.0 dependabot-auto-merge/v3.3.0)"
FILES="${fx}" policy 3.3.0 3.4.0 "${gate_pin}"
_expect_downgrade "diff: name/v pin goes down while metadata says up -> downgrade" "first-party pin down"
fx="$(_fp dependabot-auto-merge-v3.2.0 dependabot-auto-merge/v3.3.0)"
FILES="${fx}" policy 3.2.0 3.3.0 "${gate_pin}"
_expect_downgrade "diff: old -> new tag scheme is another family -> downgrade"
fx="$(_fp dependabot-auto-merge/v3.3.0 dependabot-auto-merge/v3.4.0 v9 v1)"
FILES="${fx}" policy 3.3.0 3.4.0 "${gate_pin}"
_expect_reason "diff: a first-party pin is judged by its ref, not a trailing comment" first-party-pin
fx="$(_fp dependabot-auto-merge/v3.4.0 dependabot-auto-merge/v3.3.0 v1 v9)"
FILES="${fx}" policy 3.3.0 3.4.0 "${gate_pin}"
_expect_downgrade "diff: a rising comment cannot hide a first-party ref going down"
fx="$(_fp 5fda3b95a4ea91299a34e894583c3862153e4b97 6d4fd22b20465ccc0f7354476588e8df7c9ca0e0)"
FILES="${fx}" policy 3.3.0 3.4.0 "${gate_pin}"
_expect_reason "diff: first-party SHA pins have no direction -> cannot-evaluate" cannot-evaluate
fx="$(_fp dependabot-auto-merge/v3.3.0 dependabot-auto-merge/v3.3.0)"
FILES="${fx}" policy 3.3.0 3.4.0 "${gate_pin}"
_expect_reason "diff: first-party pin unchanged but rewritten -> cannot-evaluate" cannot-evaluate
fx="$(_files .github/workflows/x.yml $'@@ -1 +1,2 @@\n+    uses: '"${gate_pin}"$'@dependabot-auto-merge/v3.4.0')"
FILES="${fx}" policy 3.3.0 3.4.0 "${gate_pin}"
_expect_reason "diff: a first-party pin added with no removed pin -> cannot-evaluate" cannot-evaluate
fx="$(_files .github/workflows/a.yml $'@@ -1 +1 @@\n-    uses: '"${gate_pin}"$'@dependabot-auto-merge/v3.3.0' \
  .github/workflows/b.yml $'@@ -1 +1 @@\n+    uses: '"${gate_pin}"$'@dependabot-auto-merge/v3.4.0')"
FILES="${fx}" policy 3.3.0 3.4.0 "${gate_pin}"
_expect_reason "diff: first-party removal and addition in different files do not pair -> cannot-evaluate" cannot-evaluate
fx="$(_files .github/workflows/ci.yml $'@@ -1,2 +1,2 @@\n-    uses: '"${gate_pin}"$'@dependabot-auto-merge/v3.3.0\n+    uses: '"${gate_pin}"$'@dependabot-auto-merge/v3.4.0\n-    - uses: actions/checkout@v5\n+    - uses: actions/checkout@v4')"
FILES="${fx}" policy 3.3.0 3.4.0 "${gate_pin}"
_expect_downgrade "diff: first-party up plus a third-party down -> downgrade" "actions/checkout v5 -> v4"
up_patch=$'@@ -19,7 +19,7 @@\n         with:\n-      - uses: actions/setup-python@5fda3b95a4ea91299a34e894583c3862153e4b97 # v7.0.0\n+      - uses: actions/setup-python@6d4fd22b20465ccc0f7354476588e8df7c9ca0e0 # v7.1.0'
fx="$(_files .github/workflows/ci.yml "${up_patch}")"
FILES="${fx}" policy 7.0.0 7.1.0 actions/setup-python
_expect_policy "SHA pin with a rising version comment -> gate" gate
down_patch=$'@@ -1 +1 @@\n-      - uses: actions/setup-python@6d4fd22b20465ccc0f7354476588e8df7c9ca0e0 # v7.1.0\n+      - uses: actions/setup-python@5fda3b95a4ea91299a34e894583c3862153e4b97 # v7.0.0'
fx="$(_files .github/workflows/ci.yml "${down_patch}")"
FILES="${fx}" policy 7.0.0 7.1.0 actions/setup-python
_expect_downgrade "version comment goes down in the diff, metadata says up -> downgrade" "actions/setup-python v7.1.0 -> v7.0.0"
fx="$(_files .github/workflows/ci.yml $'@@ -1 +1 @@\n-    - uses: actions/checkout@v5\n+    - uses: actions/checkout@v4')"
FILES="${fx}" policy 4 5 actions/checkout
_expect_downgrade "tag ref goes down in the diff -> downgrade" "actions/checkout v5 -> v4"
two_pins=$'@@ -1,4 +1,4 @@\n-  - uses: actions/setup-node@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa # v7.0.0\n+  - uses: actions/setup-node@bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb # v7.1.0\n   x\n-  - uses: actions/setup-node@cccccccccccccccccccccccccccccccccccccccc # v6.0.0\n+  - uses: actions/setup-node@dddddddddddddddddddddddddddddddddddddddd # v6.1.0'
fx="$(_files .github/workflows/ci.yml "${two_pins}")"
FILES="${fx}" policy 7.0.0 7.1.0 actions/setup-node
_expect_policy "two pins of one action, both up, are paired in order -> gate" gate
fx="$(_files .github/workflows/ci.yml -)"
FILES="${fx}" policy 1.0.0 1.0.1 foo
if [[ "${decision}" == blocked && "${reason}" == cannot-evaluate ]]; then
  _ok "YAML file with no readable patch -> cannot-evaluate"
else
  _bad "yaml without patch: decision='${decision}' reason='${reason}' out=${out}"
fi
fx="$(_files package-lock.json - package.json $'@@ -1 +1 @@\n-1\n+2')"
FILES="${fx}" policy 1.0.0 1.0.1 foo
_expect_policy "large lockfile with no patch is not a workflow -> gate" gate
# reliquarist#116: a 1,610-line pnpm-lock.yaml change came back with no patch.
fx="$(_files pnpm-lock.yaml - package.json $'@@ -1 +1 @@\n-1\n+2')"
FILES="${fx}" policy 1.3.3 1.4.2 node-forge
_expect_policy "large YAML lockfile with no patch is not a workflow -> gate" gate
for f in .github/workflows/ci.yaml action.yml .github/actions/setup/action.yaml; do
  fx="$(_files "${f}" -)"
  FILES="${fx}" policy 1.0.0 1.0.1 foo
  _expect_reason "${f} with no readable patch -> cannot-evaluate" cannot-evaluate
done
fx="$(_files docs/workflows/notes.yml - .github/workflows/sub/x.yml -)"
FILES="${fx}" policy 1.0.0 1.0.1 foo
_expect_policy "YAML outside .github/workflows and action.yml -> gate" gate
FILES_FAIL=1 policy 1.0.0 1.0.1 foo
if [[ "${decision}" == blocked && "${reason}" == cannot-evaluate ]]; then
  _ok "unreadable PR files -> cannot-evaluate"
else
  _bad "files API failure: decision='${decision}' reason='${reason}' out=${out}"
fi
FILES="not json" policy 1.0.0 1.0.1 foo
if [[ "${decision}" == blocked && "${reason}" == cannot-evaluate ]]; then
  _ok "PR files not JSON -> cannot-evaluate"
else
  _bad "files not json: decision='${decision}' reason='${reason}' out=${out}"
fi
fx="[]"
FILES="${fx}" policy 1.0.0 1.0.1 foo
if [[ "${decision}" == blocked && "${reason}" == cannot-evaluate ]]; then
  _ok "PR with no changed files -> cannot-evaluate"
else
  _bad "no files: decision='${decision}' reason='${reason}' out=${out}"
fi
policy 1.0.0 2.0.0 smartwatermelon/thing true smartwatermelon
_expect_policy "v2 inputs are accepted and reported as ignored" gate "ignored since v3"
policy 1.0.0 2.0.0 ""
_expect_policy "empty dependency-names -> blocked" blocked "empty dependency-names"
if [[ "${reason}" == "cannot-evaluate" ]]; then _ok "empty deps reason is cannot-evaluate"; else _bad "empty deps reason='${reason}'"; fi
policy 1.0.0 2.0.0 "  "
_expect_policy "whitespace-only dependency-names -> blocked" blocked
SANITY="" policy 5.9.3 5.10.0 typescript
_expect_policy "no sanity_checks -> blocked before any wait" blocked "names no sanity_checks"
if [[ "${reason}" == "no-sanity-check" ]]; then _ok "reason is no-sanity-check"; else _bad "reason='${reason}'"; fi
SANITY=" , " policy 5.9.3 5.10.0 typescript
_expect_policy "blank sanity_checks entries -> blocked" blocked "names no sanity_checks"

# --- gate step ---------------------------------------------------------
sha="0123456789abcdef0123456789abcdef01234567"
run_id="4242"
self_link="https://github.com/acme/site/actions/runs/${run_id}/job/1"
# _checks N SPEC...: nth checks call. SPEC: "self" or NAME|BUCKET[|WORKFLOW].
_checks() {
  local n="$1"; shift
  local spec name bucket wfname rows="[]"
  for spec in "$@"; do
    if [[ "${spec}" == "self" ]]; then
      rows="$(jq -c --arg l "${self_link}" \
        '. + [{name: "dependabot-auto-merge / auto-merge", workflow: "Dependabot Auto-Merge", bucket: "pending", link: $l}]' \
        <<<"${rows}")"
      continue
    fi
    IFS='|' read -r name bucket wfname <<<"${spec}"
    rows="$(jq -c --arg n "${name}" --arg b "${bucket}" --arg w "${wfname:-CI}" \
      '. + [{name: $n, workflow: $w, bucket: $b, link: "https://github.com/acme/site/actions/runs/99/job/2"}]' \
      <<<"${rows}")"
  done
  printf '%s\n' "${rows}" >"${STUB_DIR}/checks.${n}.json"
}
_raw_checks() { printf '%s\n' "$2" >"${STUB_DIR}/checks.$1.json"; }
gate() {
  rc=0
  out="$(PATH="${here}/stub-dependabot:${PATH}" GITHUB_OUTPUT="${STUB_DIR}/out" \
    PR_URL=https://github.com/acme/site/pull/7 HEAD_SHA="${sha}" RUN_ID="${run_id}" \
    REPO=acme/site BASE_REF=main SANITY_CHECKS="${SANITY-build}" GH_TOKEN="${TOKEN-checks-token}" \
    SELF_WORKFLOW="Dependabot Auto-Merge" SETTLE_SECONDS=0 POLL_SECONDS=0.1 \
    WAIT_SECONDS="${WAIT:-3}" bash -c "${gate_sh}" 2>&1)" || rc=$?
  result="$(_out gate)"; reason="$(_out reason)"
}
_expect_gate() { # label expected [reason] [notice-substring]
  if [[ "${rc}" -eq 0 && "${result}" == "$2" && "${reason}" == "${3-}" ]] \
    && grep -qF -- "${4-}" <<<"${out}"; then
    _ok "$1"
  else
    _bad "$1: rc=${rc} gate='${result}' reason='${reason}' out=${out}"
  fi
}

# 1. pending, then all green: passes only after two identical finished polls
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|pending"
_checks 2 self "build|pass" "Pages changed|skipping"
gate
_expect_gate "pending then green (NEUTRAL/skipped allowed) -> pass" pass "" "All 2 other checks"
polls="$(<"${STUB_DIR}/checks.count")"
if [[ "${polls}" -ge 3 ]]; then _ok "needs two identical finished polls"; else _bad "passed after ${polls} polls"; fi
if _called "pr checks https://github.com/acme/site/pull/7 --json name,workflow,bucket,link [token=checks-token]" \
  && _called "headRefOid [token=checks-token]" \
  && ! grep -qvF "[token=checks-token]" "${STUB_DIR}/calls.log"; then
  _ok "every gate read runs as the App token, so private repos can see checks"
else
  _bad "gate tokens: $(<"${STUB_DIR}/calls.log")"
fi

# 1b. no App token for the reads -> merge-failed before any wait, never a GITHUB_TOKEN read
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|pass"
TOKEN="" gate
_expect_gate "no App token for check reads -> merge-failed" blocked merge-failed "No App token to read checks"
if [[ ! -s "${STUB_DIR}/calls.log" ]]; then _ok "no gh call without the App token"; else _bad "calls: $(<"${STUB_DIR}/calls.log")"; fi

# 2. a failing non-required check blocks, and names it; main is green
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|fail" "standards|pass"
gate
_expect_gate "failing build, green main -> red-check" blocked red-check "failing or cancelled checks (red-check): build"

# 3. cancelled counts as bad
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|cancel"
gate
_expect_gate "cancelled check -> red-check" blocked red-check "build"

# 4. cannot see its own check run -> fail closed even though the rest is green
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 "build|pass"
gate
_expect_gate "own check run not visible -> cannot-evaluate" blocked cannot-evaluate "cannot see its own check run"

# 5. still pending at the deadline
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|pending"
WAIT=1 gate
_expect_gate "pending past the deadline -> timeout" blocked timeout "checks still running"

# 6. only this workflow's own checks present: never passes on nothing
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "dependabot-auto-merge / other|pass|Dependabot Auto-Merge"
WAIT=1 gate
_expect_gate "no other checks -> no-checks at deadline, not pass" blocked no-checks "add a required check"

# 7. head moved -> the new run decides, no label reason
_fixture; echo "fedcba9876543210fedcba9876543210fedcba98" >"${STUB_DIR}/head"
_checks 1 self "build|pass"
gate
_expect_gate "head moved -> superseded" superseded "" "the run for the new head decides"

# 8. unreadable checks output -> blocked, not pass
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_raw_checks 1 "not json"
gate
_expect_gate "unreadable checks -> cannot-evaluate" blocked cannot-evaluate "could not read"

# 9. an unknown bucket counts as pending, not as pass
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|pass" "odd|weird"
WAIT=1 gate
_expect_gate "unknown bucket never passes" blocked timeout "checks still running"

# 10. every failing check also fails on main -> main-red (check-runs and statuses)
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build (20.x, ubuntu)|fail" "netlify/site/deploy-preview|fail" "standards|pass"
printf '%s\n' "build (20.x, ubuntu)" "lint" >"${STUB_DIR}/main-runs"
printf '%s\n' "netlify/site/deploy-preview" >"${STUB_DIR}/main-statuses"
gate
_expect_gate "failures all red on main too -> main-red" blocked main-red "build (20.x, ubuntu), netlify/site/deploy-preview"
if _called "commits/main/check-runs"; then _ok "main-red reads the base branch"; else _bad "base branch not read"; fi
if _called "commits/main/status" && ! grep -qvF "[token=checks-token]" < <(grep -F "[token=" "${STUB_DIR}/calls.log"); then
  _ok "base-branch reads run as the App token"
else
  _bad "base-branch tokens: $(<"${STUB_DIR}/calls.log")"
fi

# 11. one failure is only on the PR -> red-check
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|fail" "test|fail"
printf '%s\n' "build" >"${STUB_DIR}/main-runs"
gate
_expect_gate "a failure not on main -> red-check" blocked red-check "build, test"

# 12. base branch unreadable -> red-check, never main-red
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|fail"
printf '%s\n' "build" >"${STUB_DIR}/main-runs"
: >"${STUB_DIR}/fail.api"
gate
_expect_gate "base branch unreadable -> red-check" blocked red-check "build"

# 13. unreadable head -> labeled, never an unlabeled superseded
_fixture; : >"${STUB_DIR}/head"
_checks 1 self "build|pass"
gate
_expect_gate "unreadable head -> cannot-evaluate" blocked cannot-evaluate "could not read the PR head"

# 14. every other check skipped -> no-checks once settled, not timeout
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|skipping" "deploy|skipping"
WAIT=30 gate
_expect_gate "all other checks skipped -> no-checks" blocked no-checks "all 2 other checks were skipped"

# 15. matrix job name matches its sanity entry
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "test (3.11)|pass" "test (3.12)|pass" "standards|pass"
SANITY="test" gate
_expect_gate "matrix 'test (3.12)' satisfies sanity 'test'" pass "" "All 3 other checks"

# 16. all green, but the named sanity check never ran -> no-sanity-check at the deadline
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "standards|pass"
SANITY="build, tests" WAIT=1 gate
_expect_gate "sanity checks missing -> no-sanity-check" blocked no-sanity-check "sanity checks never passed: build, tests"

# 17. sanity check skipped -> it never passed
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|skipping" "standards|pass"
WAIT=1 gate
_expect_gate "skipped sanity check -> no-sanity-check" blocked no-sanity-check "build"

# 18. sanity check registers late -> keeps polling, then passes
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "standards|pass"
_checks 3 self "standards|pass" "build|pass"
WAIT=5 gate
_expect_gate "late sanity check -> pass" pass "" "All 2 other checks"

# 19. a prefix that is not a matrix suffix does not match
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build-docs|pass"
WAIT=1 gate
_expect_gate "'build-docs' does not satisfy 'build'" blocked no-sanity-check "build"

# 20. a multi-line sanity_checks (YAML block scalar) splits on newlines too
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|pass" "tests|pass"
SANITY=$'build\ntests\n' gate
_expect_gate "multi-line sanity_checks -> pass" pass "" "All 2 other checks"

# --- merge step --------------------------------------------------------
_mpr() { # _mpr [JQ_EDIT]: pr.7.json for the merge step, an open Dependabot PR at ${sha} on main
  jq -n --arg h "${sha}" '{number: 7, user: {login: "dependabot[bot]"}, state: "open", merged: false,
    draft: false, head: {sha: $h}, base: {ref: "main"}} | '"${1:-.}" >"${STUB_DIR}/pr.7.json"
}
merge() { # Env: APP, READ, MPR (a _mpr edit)
  _mpr "${MPR:-.}"
  rc=0
  out="$(PATH="${here}/stub-dependabot:${PATH}" GITHUB_OUTPUT="${STUB_DIR}/out" \
    PR_URL=https://github.com/acme/site/pull/7 HEAD_SHA="${sha}" REPO=acme/site BASE_REF=main \
    GH_TOKEN=ambient APP_TOKEN="${APP-app-token}" READ_TOKEN="${READ-read-token}" \
    MERGE_ATTEMPTS=3 MERGE_PAUSE_SECONDS=0 \
    bash -c "${merge_sh}" 2>&1)" || rc=$?
  reason="$(_out reason)"
  merges="$(grep -c '^pr merge ' "${STUB_DIR}/calls.log" || true)"
  pinned="$(grep -c "^pr merge --squash --delete-branch --match-head-commit ${sha} " "${STUB_DIR}/calls.log" || true)"
  admins="$(grep -c "^pr merge .*--admin" "${STUB_DIR}/calls.log" || true)"
}
_rules() { # _rules CONTEXT...: rules.json with the ruleset rules on main and these required checks
  jq -n '$ARGS.positional as $c | [{type: "deletion"}, {type: "non_fast_forward"},
    {type: "pull_request", parameters: {require_code_owner_review: true}}]
    + (if ($c | length) > 0 then [{type: "required_status_checks",
        parameters: {required_status_checks: ($c | map({context: .}))}}] else [] end)' \
    --args "$@" >"${STUB_DIR}/rules.json"
}
base_err="GraphQL: Base branch was modified. Review and try the merge again. (mergePullRequest)"
# Unverified wording: GitHub's error when --match-head-commit no longer matches the head.
head_err="GraphQL: Head branch was modified. Review and try the merge again. (mergePullRequest)"
_fixture
printf '%s\n' "dependencies" "dependabot-blocked" "dependabot-blocked:timeout" >"${STUB_DIR}/labels"
merge
if [[ "${rc}" -eq 0 && -z "${reason}" ]] \
  && _called "pr merge --squash --delete-branch --match-head-commit ${sha}" \
  && ! _called "--auto"; then
  _ok "merge pins the head commit, never --auto"
else
  _bad "merge call: rc=${rc} reason='${reason}' calls=$(<"${STUB_DIR}/calls.log")"
fi
if _called "--remove-label dependabot-blocked,dependabot-blocked:timeout"; then
  _ok "merge clears blocked labels from earlier runs"
else
  _bad "stale labels kept: $(<"${STUB_DIR}/calls.log")"
fi
if _called "--match-head-commit ${sha} https://github.com/acme/site/pull/7 [token=app-token]"; then
  _ok "merge runs as the App, so push workflows start on main"
else
  _bad "merge token: $(<"${STUB_DIR}/calls.log")"
fi
if _called "pr review --approve https://github.com/acme/site/pull/7 [token=app-token]"; then
  _ok "approval runs as the App, so a required-review ruleset accepts it"
else
  _bad "approve token: $(<"${STUB_DIR}/calls.log")"
fi
if _called "--remove-label dependabot-blocked,dependabot-blocked:timeout [token=ambient]"; then
  _ok "labels keep the ambient token"
else
  _bad "label token: $(<"${STUB_DIR}/calls.log")"
fi

_fixture
APP="" merge
if [[ "${rc}" -eq 0 && "${reason}" == "merge-failed" ]] && ! _called "pr merge" \
  && grep -qF "No merge App token" <<<"${out}"; then
  _ok "no App token -> merge-failed, never a GITHUB_TOKEN merge"
else
  _bad "no App token: rc=${rc} reason='${reason}' calls=$(<"${STUB_DIR}/calls.log")"
fi
if _called "pr review --approve https://github.com/acme/site/pull/7 [token=ambient]"; then
  _ok "no App token -> approval falls back to the ambient token"
else
  _bad "no-App approve token: $(<"${STUB_DIR}/calls.log")"
fi

_fixture; : >"${STUB_DIR}/fail.pr-merge"
merge
if [[ "${rc}" -eq 0 && "${reason}" == "merge-failed" && "${merges}" -eq 1 ]]; then
  _ok "merge failure -> merge-failed once, never red, no retry"
else
  _bad "merge failure: rc=${rc} reason='${reason}' merges=${merges}"
fi
if _called "pr edit"; then _bad "unexpected pr edit"; else _ok "no label edit when none are stale"; fi

# --- merge retry after a base-branch race (#248) ---
_fixture; printf '%s\n' "${base_err}" ok >"${STUB_DIR}/merge.seq"
merge
if [[ "${rc}" -eq 0 && -z "${reason}" && "${merges}" -eq 2 && "${pinned}" -eq 2 ]] \
  && grep -qF "Base branch was modified" <<<"${out}"; then
  _ok "base branch modified, then success -> merged on attempt 2, head pinned on both"
else
  _bad "base race retry: rc=${rc} reason='${reason}' merges=${merges} pinned=${pinned} out=${out}"
fi
_fixture; printf '%s\n' "${base_err}" >"${STUB_DIR}/merge.seq"
merge
if [[ "${rc}" -eq 0 && "${reason}" == "merge-failed" && "${merges}" -eq 3 && "${pinned}" -eq 3 ]] \
  && grep -qF "3 attempts" <<<"${out}"; then
  _ok "base branch modified on every attempt -> merge-failed after 3 attempts"
else
  _bad "base race exhausted: rc=${rc} reason='${reason}' merges=${merges} pinned=${pinned} out=${out}"
fi
_fixture; printf '%s\n' "GraphQL: Pull request is not mergeable (mergePullRequest)" ok >"${STUB_DIR}/merge.seq"
merge
if [[ "${rc}" -eq 0 && "${reason}" == "merge-failed" && "${merges}" -eq 1 ]]; then
  _ok "other merge error -> merge-failed at once, no retry"
else
  _bad "other error: rc=${rc} reason='${reason}' merges=${merges}"
fi
_fixture; printf '%s\n' "${head_err}" ok >"${STUB_DIR}/merge.seq"
merge
if [[ "${rc}" -eq 0 && "${reason}" == "merge-failed" && "${merges}" -eq 1 ]]; then
  _ok "head branch modified -> merge-failed at once, no retry"
else
  _bad "head mismatch: rc=${rc} reason='${reason}' merges=${merges}"
fi
_fixture; printf '%s\n' "${base_err}" "${head_err}" ok >"${STUB_DIR}/merge.seq"
merge
if [[ "${rc}" -eq 0 && "${reason}" == "merge-failed" && "${merges}" -eq 2 ]]; then
  _ok "base race, then another error -> merge-failed, no further retry"
else
  _bad "race then other error: rc=${rc} reason='${reason}' merges=${merges}"
fi

# --- merge through the App's ruleset bypass (code-owner review the App cannot give) ---
_fixture; echo BLOCKED >"${STUB_DIR}/merge-state"; _rules "standards-check / run-standards-check"
printf '%s\n' '[{"name":"standards-check / run-standards-check","bucket":"pass"}]' >"${STUB_DIR}/checks.1.json"
merge
if [[ "${rc}" -eq 0 && -z "${reason}" && "${merges}" -eq 1 && "${admins}" -eq 1 && "${pinned}" -eq 1 ]] \
  && _called "--match-head-commit ${sha} --admin https://github.com/acme/site/pull/7 [token=app-token]" \
  && _called "pr checks https://github.com/acme/site/pull/7 --json name,bucket [token=read-token]"; then
  _ok "BLOCKED + required check passed -> one --admin merge, head pinned, checks re-read with the read token"
else
  _bad "bypass merge: rc=${rc} reason='${reason}' merges=${merges} admins=${admins} calls=$(<"${STUB_DIR}/calls.log")"
fi
_fixture; _rules "standards-check / run-standards-check"
printf '%s\n' '[{"name":"standards-check / run-standards-check","bucket":"pass"}]' >"${STUB_DIR}/checks.1.json"
merge
if [[ "${rc}" -eq 0 && -z "${reason}" && "${merges}" -eq 1 && "${admins}" -eq 0 ]]; then
  _ok "CLEAN -> plain merge, never --admin"
else
  _bad "clean merge: rc=${rc} reason='${reason}' merges=${merges} admins=${admins}"
fi
for bucket in pending fail; do
  _fixture; echo BLOCKED >"${STUB_DIR}/merge-state"; _rules "tests"
  printf '[{"name":"tests","bucket":"%s"}]\n' "${bucket}" >"${STUB_DIR}/checks.1.json"
  merge
  if [[ "${rc}" -eq 0 && "${reason}" == merge-failed && "${merges}" -eq 0 ]] \
    && grep -qF "required check 'tests' has not passed" <<<"${out}"; then
    _ok "BLOCKED + required check ${bucket} -> merge-failed, no merge"
  else
    _bad "required ${bucket}: rc=${rc} reason='${reason}' merges=${merges} out=${out}"
  fi
done
_fixture; echo BLOCKED >"${STUB_DIR}/merge-state"; _rules "tests"
printf '%s\n' '[{"name":"lint","bucket":"pass"}]' >"${STUB_DIR}/checks.1.json"
merge
if [[ "${reason}" == merge-failed && "${merges}" -eq 0 ]]; then
  _ok "BLOCKED + required check never reported -> merge-failed, no merge"
else
  _bad "required missing: reason='${reason}' merges=${merges}"
fi
_fixture; echo BLOCKED >"${STUB_DIR}/merge-state"; _rules
jq '. + [{type: "required_deployments"}]' "${STUB_DIR}/rules.json" >"${STUB_DIR}/r" && mv "${STUB_DIR}/r" "${STUB_DIR}/rules.json"
merge
if [[ "${reason}" == merge-failed && "${merges}" -eq 0 ]] && grep -qF "cannot re-check on main: rule required_deployments" <<<"${out}"; then
  _ok "BLOCKED + a rule type the gate cannot re-check -> merge-failed, no --admin"
else
  _bad "unknown rule: reason='${reason}' merges=${merges} out=${out}"
fi
_fixture; echo UNKNOWN >"${STUB_DIR}/merge-state"; _rules
jq '. + [{type: "merge_queue"}]' "${STUB_DIR}/rules.json" >"${STUB_DIR}/r" && mv "${STUB_DIR}/r" "${STUB_DIR}/rules.json"
merge
if [[ "${reason}" == merge-failed && "${merges}" -eq 0 ]]; then
  _ok "UNKNOWN (gh merges without asking) is held to the BLOCKED rule check"
else
  _bad "unknown state: reason='${reason}' merges=${merges}"
fi
# Rule parameters a bypass would skip: each accepted shape merges with --admin, each gap refuses.
live_pr='{"required_approving_review_count":1,"dismiss_stale_reviews_on_push":false,"required_reviewers":[],
  "require_code_owner_review":true,"dismissal_restriction":{"enabled":false,"allowed_actors":[]},
  "require_last_push_approval":true,"required_review_thread_resolution":false,
  "require_extra_approval_for_unattributed_changes":true,"allowed_merge_methods":["merge","squash","rebase"]}'
bypass() { # bypass LABEL WANT(merge|refuse) PR_PARAMS_EDIT [RSC_RULE_JSON] [NOTICE]
  _fixture; echo BLOCKED >"${STUB_DIR}/merge-state"
  jq -n --argjson p "${live_pr}" --argjson r "${4:-null}" \
    '[{type: "deletion"}, {type: "non_fast_forward"}, {type: "pull_request", parameters: ($p | '"$3"')}]
     + (if $r == null then [] else [$r] end)' >"${STUB_DIR}/rules.json"
  printf '%s\n' '[{"name":"ci","bucket":"pass"}]' >"${STUB_DIR}/checks.1.json"
  merge
  if [[ "$2" == merge && "${rc}" -eq 0 && -z "${reason}" && "${merges}" -eq 1 && "${admins}" -eq 1 ]] \
    || [[ "$2" == refuse && "${rc}" -eq 0 && "${reason}" == merge-failed && "${merges}" -eq 0 \
      && "${out}" == *"${5:-Not merged}"* ]]; then
    _ok "bypass: $1"
  else
    _bad "bypass: $1: rc=${rc} reason='${reason}' merges=${merges} admins=${admins} out=${out}"
  fi
}
bypass "the live ruleset's parameters -> --admin merge" merge '.'
bypass "squash-only merge methods -> --admin merge" merge '.allowed_merge_methods = ["squash"]'
bypass "two approvals required -> refused" refuse '.required_approving_review_count = 2' \
  "" "required_approving_review_count=2"
bypass "merge methods without squash -> refused" refuse '.allowed_merge_methods = ["merge"]' \
  "" "allowed_merge_methods without squash"
bypass "required reviewer teams -> refused" refuse '.required_reviewers = [{"reviewer":{"id":1}}]' \
  "" "required_reviewers"
bypass "an unknown pull_request parameter -> refused" refuse '.new_knob = true' \
  "" "pull_request parameter new_knob"
bypass "an unknown required_status_checks parameter -> refused" refuse '.' \
  '{"type":"required_status_checks","parameters":{"required_status_checks":[],"new_knob":1}}' \
  "required_status_checks parameter new_knob"
bypass "thread resolution, none open -> --admin merge" merge '.required_review_thread_resolution = true'
_threads_case() { # _threads_case COUNT
  _fixture; echo BLOCKED >"${STUB_DIR}/merge-state"; echo "$1" >"${STUB_DIR}/threads"
  jq -n --argjson p "${live_pr}" '[{type: "pull_request", parameters: ($p | .required_review_thread_resolution = true)}]' \
    >"${STUB_DIR}/rules.json"
  merge
}
for n in 2 -1; do
  _threads_case "${n}"
  want="${n/#-1/over 100, not counted}"
  if [[ "${reason}" == merge-failed && "${merges}" -eq 0 ]] && grep -qF "unresolved: '${want}'" <<<"${out}" \
    && _called "api graphql"; then
    _ok "bypass: thread resolution required, threads=${n} -> refused"
  else
    _bad "threads ${n}: reason='${reason}' merges=${merges} out=${out}"
  fi
done
strict='{"type":"required_status_checks","parameters":{"strict_required_status_checks_policy":true,
  "required_status_checks":[{"context":"ci"}]}}'
bypass "up to date required, not behind -> --admin merge" merge '.' "${strict}"
_fixture; echo BLOCKED >"${STUB_DIR}/merge-state"; echo 3 >"${STUB_DIR}/behind"
jq -n --argjson r "${strict}" '[$r]' >"${STUB_DIR}/rules.json"
printf '%s\n' '[{"name":"ci","bucket":"pass"}]' >"${STUB_DIR}/checks.1.json"
merge
if [[ "${reason}" == merge-failed && "${merges}" -eq 0 ]] && grep -qF "behind main by '3'" <<<"${out}"; then
  _ok "bypass: up to date required, behind by 3 -> refused, never --admin past it"
else
  _bad "strict behind: reason='${reason}' merges=${merges} out=${out}"
fi
_fixture; echo BEHIND >"${STUB_DIR}/merge-state"
printf '%s\n' "X Pull request acme/site#7 is not mergeable: the head branch is not up to date with the base branch." \
  >"${STUB_DIR}/merge.seq"
merge
if [[ "${reason}" == merge-failed && "${merges}" -eq 1 && "${admins}" -eq 0 ]]; then
  _ok "BEHIND -> gh's normal path without --admin, so gh refuses and the PR is labeled"
else
  _bad "behind state: reason='${reason}' merges=${merges} admins=${admins}"
fi
pinned_ci='{"type":"required_status_checks","parameters":{"required_status_checks":[{"context":"ci","integration_id":15368}]}}'
_app_case() { # _app_case APP_ID CONCLUSION
  _fixture; echo BLOCKED >"${STUB_DIR}/merge-state"
  jq -n --argjson r "${pinned_ci}" '[$r]' >"${STUB_DIR}/rules.json"
  printf '%s\n' '[{"name":"ci","bucket":"pass"}]' >"${STUB_DIR}/checks.1.json"
  jq -n --argjson a "$1" --arg c "$2" '{check_runs: [{name: "ci", app: {id: $a}, conclusion: $c}]}' \
    >"${STUB_DIR}/head-runs.json"
  merge
}
_app_case 15368 success
if [[ -z "${reason}" && "${merges}" -eq 1 && "${admins}" -eq 1 ]] \
  && _called "api -X GET repos/acme/site/commits/${sha}/check-runs -f check_name=ci -f per_page=100 [token=read-token]"; then
  _ok "bypass: required check pinned to an app, passed from that app -> --admin merge"
else
  _bad "pinned app ok: reason='${reason}' merges=${merges} out=${out} calls=$(<"${STUB_DIR}/calls.log")"
fi
_app_case 999 success
if [[ "${reason}" == merge-failed && "${merges}" -eq 0 ]] && grep -qF "from app 15368" <<<"${out}"; then
  _ok "bypass: required check pinned to an app, passed from another app -> refused"
else
  _bad "pinned app other: reason='${reason}' merges=${merges} out=${out}"
fi
_fixture; echo BLOCKED >"${STUB_DIR}/merge-state"; : >"${STUB_DIR}/fail.pr-review"
merge
if [[ "${reason}" == merge-failed && "${merges}" -eq 0 ]] && grep -qF "approval failed, so a bypass" <<<"${out}"; then
  _ok "bypass: the App's approval failed -> refused, no --admin"
else
  _bad "approval failed: reason='${reason}' merges=${merges} out=${out}"
fi

_fixture; echo BLOCKED >"${STUB_DIR}/merge-state"; : >"${STUB_DIR}/fail.rules"
merge
if [[ "${reason}" == merge-failed && "${merges}" -eq 0 ]] && grep -qF "could not read the rules on main" <<<"${out}"; then
  _ok "unreadable branch rules -> merge-failed, no merge"
else
  _bad "rules unreadable: reason='${reason}' merges=${merges} out=${out}"
fi
_fixture; echo BLOCKED >"${STUB_DIR}/merge-state"; _rules "tests"
READ="" merge
if [[ "${reason}" == merge-failed && "${merges}" -eq 0 ]] && grep -qF "no App token to re-read" <<<"${out}"; then
  _ok "required checks but no read token -> merge-failed, no merge"
else
  _bad "no read token: reason='${reason}' merges=${merges} out=${out}"
fi
for edit in '.user.login = "someone"' '.state = "closed"' '.draft = true' ".head.sha = \"fedcba9876543210fedcba9876543210fedcba98\"" '.base.ref = "release"'; do
  _fixture
  MPR="${edit}" merge
  if [[ "${rc}" -eq 0 && "${reason}" == merge-failed && "${merges}" -eq 0 ]]; then
    _ok "pre-merge re-read refuses: ${edit}"
  else
    _bad "pre-merge ${edit}: rc=${rc} reason='${reason}' merges=${merges} out=${out}"
  fi
done
_fixture; MPR='.merged = true | .state = "closed"' merge
if [[ "${rc}" -eq 0 && -z "${reason}" && "${merges}" -eq 0 ]]; then
  _ok "already merged -> nothing to do, no label"
else
  _bad "already merged: rc=${rc} reason='${reason}' merges=${merges}"
fi
_fixture; : >"${STUB_DIR}/fail.api"
merge
if [[ "${reason}" == merge-failed && "${merges}" -eq 0 ]] && grep -qF "could not re-read the PR" <<<"${out}"; then
  _ok "unreadable PR before merging -> merge-failed, no merge"
else
  _bad "PR unreadable: reason='${reason}' merges=${merges}"
fi

# --- merge-failed diagnostic: GitHub's state and gh's own words, never a guess ---
_fixture; echo BLOCKED >"${STUB_DIR}/merge-state"; echo REVIEW_REQUIRED >"${STUB_DIR}/review-decision"
printf '%s\n' "X Pull request acme/site#7 is not mergeable: the base branch policy prohibits the merge." >"${STUB_DIR}/merge.seq"
merge
if [[ "${reason}" == merge-failed ]] \
  && grep -qF "mergeStateStatus=BLOCKED reviewDecision=REVIEW_REQUIRED" <<<"${out}" \
  && grep -qF "gh: X Pull request acme/site#7 is not mergeable" <<<"${out}" \
  && ! grep -qF "app-token" <<<"${out}" && ! grep -qF "head moved, approval missing" <<<"${out}"; then
  _ok "merge failure logs mergeStateStatus, reviewDecision and gh's error, no token"
else
  _bad "diagnostic: out=${out}"
fi
_fixture; : >"${STUB_DIR}/fail.pr-merge"; : >"${STUB_DIR}/fail.merge-state"
merge
if [[ "${rc}" -eq 0 && "${reason}" == merge-failed && "${merges}" -eq 1 ]] \
  && grep -qF "mergeStateStatus and reviewDecision unreadable" <<<"${out}"; then
  _ok "diagnostic read fails -> still merge-failed once, never red"
else
  _bad "diagnostic read failure: rc=${rc} reason='${reason}' merges=${merges} out=${out}"
fi

# --- label step --------------------------------------------------------
label() { # label REASON
  rc=0
  out="$(PATH="${here}/stub-dependabot:${PATH}" GH_REPO=acme/site GH_TOKEN=ambient \
    PR_URL=https://github.com/acme/site/pull/7 REASON="$1" \
    bash -c "${label_sh}" 2>&1)" || rc=$?
}
_fixture
printf '%s\n' "dependabot-blocked" "dependabot-blocked:timeout" >"${STUB_DIR}/labels"
label red-check
if [[ "${rc}" -eq 0 ]] && _called "label create dependabot-blocked:red-check" \
  && _called "pr edit https://github.com/acme/site/pull/7 --add-label dependabot-blocked,dependabot-blocked:red-check --remove-label dependabot-blocked:timeout"; then
  _ok "labels the reason and drops the stale reason"
else
  _bad "label: rc=${rc} calls=$(<"${STUB_DIR}/calls.log")"
fi

_fixture
label no-sanity-check
if _called "--add-label dependabot-blocked,dependabot-blocked:no-sanity-check"; then
  _ok "no-sanity-check is a known reason"
else
  _bad "no-sanity-check label: $(<"${STUB_DIR}/calls.log")"
fi

_fixture
label 'bogus;reason'
if _called "--add-label dependabot-blocked,dependabot-blocked:cannot-evaluate"; then
  _ok "unknown reason -> cannot-evaluate"
else
  _bad "unknown reason: $(<"${STUB_DIR}/calls.log")"
fi

_fixture
label downgrade
if _called "--add-label dependabot-blocked,dependabot-blocked:downgrade"; then
  _ok "downgrade is a known reason"
else
  _bad "downgrade label: $(<"${STUB_DIR}/calls.log")"
fi

_fixture
label first-party-pin
if _called "--add-label dependabot-blocked,dependabot-blocked:first-party-pin"; then
  _ok "first-party-pin is a known reason"
else
  _bad "first-party-pin label: $(<"${STUB_DIR}/calls.log")"
fi

_fixture; : >"${STUB_DIR}/fail.pr-edit"; : >"${STUB_DIR}/fail.label-create"
label timeout
if [[ "${rc}" -eq 0 ]] && grep -qF "::warning::Could not label" <<<"${out}"; then
  _ok "label failures warn, never red"
else
  _bad "label failure: rc=${rc} out=${out}"
fi

# --- workflow wiring (v3.2) --------------------------------------------
_yq() { yq "$1" "${wf}"; }
steps_q='.jobs.auto-merge.steps'
idx() { _yq "${steps_q} | to_entries | map(select(.value.name == \"$1\")) | .[0].key"; }
i_policy="$(idx 'Decide if PR can be evaluated')"
i_read="$(idx 'Mint App token for check reads')"
i_gate="$(idx 'Wait for all checks')"
i_merge_tok="$(idx 'Mint merge App token')"
i_merge="$(idx 'Approve and merge')"
if [[ "${i_policy}" =~ ^[0-9]+$ && "${i_read}" =~ ^[0-9]+$ && "${i_gate}" =~ ^[0-9]+$ ]] \
  && ((i_policy < i_read && i_read < i_gate && i_gate < i_merge_tok && i_merge_tok + 1 == i_merge)); then
  _ok "downgrade checks, read token, wait, then a fresh merge token right before the merge"
else
  _bad "step order: policy=${i_policy} read=${i_read} gate=${i_gate} merge-token=${i_merge_tok} merge=${i_merge}"
fi
for v in i_policy i_read i_gate i_merge_tok i_merge; do
  [[ "${!v}" =~ ^[0-9]+$ ]] || printf -v "${v}" '%s' 0
done
read_id="$(_yq "${steps_q}[${i_read}].id")"
merge_tok_id="$(_yq "${steps_q}[${i_merge_tok}].id")"
gate_token="$(_yq "${steps_q}[${i_gate}].env.GH_TOKEN")"
merge_token="$(_yq "${steps_q}[${i_merge}].env.APP_TOKEN")"
if [[ "${read_id}" != "${merge_tok_id}" ]] \
  && [[ "${gate_token}" == "\${{ steps.${read_id}.outputs.token }}" ]] \
  && [[ "${merge_token}" == "\${{ steps.${merge_tok_id}.outputs.token }}" ]]; then
  _ok "the wait reads checks with the read token; the merge uses the re-minted token"
else
  _bad "token wiring: read=${read_id} merge=${merge_tok_id} gate=${gate_token} merge=${merge_token}"
fi
read_with="$(_yq "${steps_q}[${i_read}].with | to_entries | map(.key + \"=\" + .value) | join(\" \")")"
if [[ " ${read_with} " == *" permission-checks=read "* \
  && " ${read_with} " == *" permission-statuses=read "* \
  && " ${read_with} " == *" permission-actions=read "* \
  && " ${read_with} " == *" repositories=\${{ github.event.repository.name }} "* ]]; then
  _ok "read token is scoped to this repository with checks, statuses and actions: read"
else
  _bad "read token permissions: ${read_with}"
fi
secret_steps="$(_yq "[${steps_q}[] | select(tostring | test(\"secrets\\.MERGE_APP\")) | .name] | join(\",\")")"
if [[ "${secret_steps}" == "Mint App token for the policy status,Mint App token for check reads,Mint merge App token" ]]; then
  _ok "only the three token steps read the App secrets"
else
  _bad "steps reading App secrets: ${secret_steps}"
fi
settle="$(_yq "${steps_q}[${i_gate}].env.SETTLE_SECONDS")"
wait_s="$(_yq "${steps_q}[${i_gate}].env.WAIT_SECONDS")"
if [[ "${settle}" =~ ^[0-9]+$ && "${wait_s}" =~ ^[0-9]+$ ]] && ((wait_s <= 3600 - 300)) && ((settle < wait_s)); then
  _ok "the wait (${wait_s}s, settle included) ends at least 5 min before the 1-hour read token expires"
else
  _bad "wait ${wait_s}s settle ${settle}s outlives the 1-hour App token"
fi
attempts="$(_yq "${steps_q}[${i_merge}].env.MERGE_ATTEMPTS")"
pause="$(_yq "${steps_q}[${i_merge}].env.MERGE_PAUSE_SECONDS")"
if [[ "${attempts}" =~ ^[0-9]+$ && "${pause}" =~ ^[0-9]+$ ]] \
  && ((attempts >= 2 && attempts <= 5 && pause >= 10 && (attempts - 1) * pause <= 300)); then
  _ok "merge retry: ${attempts} attempts, ${pause}s apart, under 5 min of the job budget"
else
  _bad "merge retry env: attempts='${attempts}' pause='${pause}'"
fi
gate_if="$(_yq "${steps_q}[${i_gate}].if")"
if [[ "${gate_if}" == *"steps.policy.outputs.decision == 'gate'"* ]]; then
  _ok "the wait runs only after both downgrade checks pass"
else
  _bad "gate if: ${gate_if}"
fi
policy_deps="$(_yq "${steps_q}[${i_policy}].env.DEPS_JSON")"
if [[ "${policy_deps}" == *"updated-dependencies-json"* ]]; then
  _ok "metadata check reads every dependency from updated-dependencies-json"
else
  _bad "policy DEPS_JSON not wired: ${policy_deps}"
fi

# --- event mode (v3.4, smartwatermelon/dev-env#352) ----------------------
_estep() { yq ".jobs.evaluate.steps[] | select(.name == \"$1\") | .run" "${wf}"; }
record_sh="$(_step 'Record policy result')"
find_sh="$(_estep 'Find the PR and its policy pass')"
once_sh="$(_estep 'Evaluate checks once')"
for s in "${record_sh}" "${find_sh}" "${once_sh}"; do
  [[ -n "${s}" && "${s}" != "null" ]] || { echo "could not extract event mode run blocks"; exit 1; }
done
ctx=dependabot-gate/policy
other_sha="fedcba9876543210fedcba9876543210fedcba98"

# Policy run: records the result on the head SHA as the merge App.
record() { # record DECISION. Env: TOKEN, STATUS_FAIL=1
  _fixture
  if [[ -n "${STATUS_FAIL-}" ]]; then : >"${STUB_DIR}/fail.status-post"; fi
  rc=0
  out="$(PATH="${here}/stub-dependabot:${PATH}" GITHUB_OUTPUT="${STUB_DIR}/out" GH_TOKEN="${TOKEN-status-token}" \
    REPO=acme/site HEAD_SHA="${sha}" DECISION="$1" POLICY_CONTEXT="${ctx}" \
    RUN_URL="https://github.com/acme/site/actions/runs/${run_id}" bash -c "${record_sh}" 2>&1)" || rc=$?
  recorded="$(_out passed)"; lost="$(_out lost_block)"; reason="$(_out reason)"
}
record gate
if [[ "${rc}" -eq 0 && "${recorded}" == true && -z "${reason}" ]] \
  && _called "api repos/acme/site/statuses/${sha} --method POST --silent -f state=success -f context=${ctx}" \
  && _called "[token=status-token]"; then
  _ok "policy pass writes ${ctx}=success on the head SHA as the App"
else
  _bad "record pass: rc=${rc} recorded='${recorded}' reason='${reason}' calls=$(<"${STUB_DIR}/calls.log")"
fi
record blocked
if [[ "${rc}" -eq 0 && -z "${recorded}" && -z "${reason}" ]] \
  && _called "statuses/${sha} --method POST --silent -f state=failure -f context=${ctx}"; then
  _ok "policy block writes failure, so it replaces an older pass on the same SHA"
else
  _bad "record block: rc=${rc} recorded='${recorded}' reason='${reason}' calls=$(<"${STUB_DIR}/calls.log")"
fi
TOKEN="" record gate
if [[ "${rc}" -eq 0 && -z "${recorded}" && "${reason}" == merge-failed && ! -s "${STUB_DIR}/calls.log" ]] \
  && grep -qF "Commit statuses: Read and write" <<<"${out}"; then
  _ok "no status token -> merge-failed, never a silent pass"
else
  _bad "record no token: rc=${rc} recorded='${recorded}' reason='${reason}' out=${out}"
fi
STATUS_FAIL=1 record gate
if [[ "${rc}" -eq 0 && -z "${recorded}" && "${reason}" == merge-failed ]]; then
  _ok "status write refused -> merge-failed"
else
  _bad "record refused: rc=${rc} recorded='${recorded}' reason='${reason}' out=${out}"
fi
STATUS_FAIL=1 record blocked
if [[ "${rc}" -eq 0 && "${lost}" == true && -z "${reason}" ]]; then
  _ok "block status write refused -> lost_block, so the job fails after labeling"
else
  _bad "lost block: rc=${rc} lost='${lost}' reason='${reason}' out=${out}"
fi
# Wiring: the label step still runs for that block, and the red step comes after it.
fail_if="$(_yq "${steps_q}[] | select(.name == \"Fail on a lost block status\") | .if")"
fail_run="$(_step 'Fail on a lost block status')"
i_label="$(idx 'Label blocked PR')"; i_fail="$(idx 'Fail on a lost block status')"
label_if="$(_yq "${steps_q}[] | select(.name == \"Label blocked PR\") | .if")"
if [[ "${fail_if}" == "steps.record.outputs.lost_block == 'true'" && "${fail_run}" == *"exit 1"* \
  && "${i_fail}" =~ ^[0-9]+$ && "${i_label}" =~ ^[0-9]+$ && i_fail -gt i_label \
  && "${label_if}" == *"steps.policy.outputs.decision == 'blocked'"* ]]; then
  _ok "a lost block status: labeled first, then the job fails red"
else
  _bad "lost-block wiring: if='${fail_if}' label=${i_label} fail=${i_fail}"
fi
# A pass clears blocked labels from earlier runs before evaluate looks.
clear_sh="$(_step 'Clear blocked labels after a policy pass')"
_fixture
printf '%s\n' dependencies dependabot-blocked dependabot-blocked:red-check >"${STUB_DIR}/labels"
rc=0
out="$(PATH="${here}/stub-dependabot:${PATH}" GITHUB_OUTPUT="${STUB_DIR}/out" GH_TOKEN=ambient \
  PR_URL=https://github.com/acme/site/pull/7 bash -c "${clear_sh}" 2>&1)" || rc=$?
if [[ "${rc}" -eq 0 && "$(_out recorded)" == true ]] \
  && _called "pr edit https://github.com/acme/site/pull/7 --remove-label dependabot-blocked,dependabot-blocked:red-check [token=ambient]" \
  && [[ "$(_yq '.jobs.auto-merge.outputs.recorded')" == "\${{ steps.clear.outputs.recorded }}" ]]; then
  _ok "policy pass clears stale blocked labels, then hands over to evaluate"
else
  _bad "clear: rc=${rc} out=$(<"${STUB_DIR}/out") calls=$(<"${STUB_DIR}/calls.log")"
fi

# Event run: find the PR and its policy pass.
_pr() { # _pr N LOGIN STATE HEAD [BASE_REPO [LABELS]]: LABELS comma-separated
  jq -n --argjson n "$1" --arg l "$2" --arg s "$3" --arg h "$4" --arg b "${5:-acme/site}" --arg lb "${6-}" \
    '{number: $n, user: {login: $l}, state: $s, merged: false, draft: false, head: {sha: $h}, base: {ref: "main", repo: {full_name: $b}},
      html_url: "https://github.com/acme/site/pull/\($n)",
      labels: ($lb | split(",") | map(select(length > 0) | {name: .}))}' >"${STUB_DIR}/pr.$1.json"
}
_statuses() { # _statuses FILE (CONTEXT STATE LOGIN TYPE)...: a statuses list, newest first
  local f="$1" all="[]"; shift
  while (($# >= 4)); do
    all="$(jq -c --arg c "$1" --arg s "$2" --arg l "$3" --arg t "$4" \
      '. + [{context: $c, state: $s, creator: {login: $l, type: $t}}]' <<<"${all}")"
    shift 4
  done
  printf '%s\n' "${all}" >"${STUB_DIR}/${f}"
}
app_bot="dependabot-merge-swm[bot]"
_event_fixture() { # an open Dependabot PR 7 at ${sha} with an App-written pass
  _fixture
  _pr 7 "dependabot[bot]" open "${sha}"
  _statuses statuses.json "${ctx}" success "${app_bot}" Bot
}
find_pr() { # Env: TOKEN, EV_SHA, EV_PR, EV_PRS, SLUG
  rc=0
  out="$(PATH="${here}/stub-dependabot:${PATH}" GITHUB_OUTPUT="${STUB_DIR}/out" GH_TOKEN="${TOKEN-checks-token}" \
    REPO=acme/site HEAD_SHA="${EV_SHA-${sha}}" EVENT_PR="${EV_PR-}" RUN_PRS="${EV_PRS-[7]}" \
    APP_SLUG="${SLUG-dependabot-merge-swm}" POLICY_CONTEXT="${ctx}" bash -c "${find_sh}" 2>&1)" || rc=$?
  result="$(_out decision)"
}
_expect_find() { # label expected-decision [notice-substring]
  if [[ "${rc}" -eq 0 && "${result}" == "$2" ]] && grep -qF -- "${3-}" <<<"${out}"; then
    _ok "$1"
  else
    _bad "$1: rc=${rc} decision='${result}' out=${out}"
  fi
}

_event_fixture
find_pr
_expect_find "open Dependabot PR at the event SHA with an App-written pass -> evaluate" evaluate
if [[ "$(_out pr_url)" == https://github.com/acme/site/pull/7 && "$(_out head_sha)" == "${sha}" \
  && "$(_out base_ref)" == main ]] && _called "api repos/acme/site/commits/${sha}/statuses?per_page=100 --paginate"; then
  _ok "evaluate gets the PR, base and head from the API; statuses are read for the event SHA"
else
  _bad "find outputs: $(<"${STUB_DIR}/out") calls=$(<"${STUB_DIR}/calls.log")"
fi
_event_fixture; _statuses statuses.json
find_pr
_expect_find "no policy status -> skip quietly" skip "no ${ctx} pass by ${app_bot}"
_event_fixture; _statuses statuses.json; _statuses "statuses.${other_sha}.json" "${ctx}" success "${app_bot}" Bot
find_pr
_expect_find "policy pass only on another SHA -> skip" skip "(newest: none)"
_event_fixture; _statuses statuses.json "${ctx}" success "github-actions[bot]" Bot
find_pr
_expect_find "policy status not written by the App -> skip" skip "no ${ctx} pass by ${app_bot}"
_event_fixture; _statuses statuses.json "${ctx}" success "${app_bot}" User
find_pr
_expect_find "App login on a non-Bot creator -> skip" skip "(newest: none)"
_event_fixture; _statuses statuses.json "${ctx}" failure "${app_bot}" Bot "${ctx}" success "${app_bot}" Bot
find_pr
_expect_find "newest App status is a block -> skip, an older pass does not count" skip "(newest: failure)"
_event_fixture; _statuses statuses.json "${ctx}" success mallory User "${ctx}" failure "${app_bot}" Bot
find_pr
_expect_find "a newer pass by another account cannot replace the App's block" skip "(newest: failure)"
_event_fixture; _statuses statuses.json "${ctx}" pending "${app_bot}" Bot
find_pr
_expect_find "App status not success -> skip" skip "(newest: pending)"
_event_fixture; _pr 7 "dependabot[bot]" open "${sha}" acme/site "dependencies,dependabot-blocked,dependabot-blocked:downgrade"
find_pr
_expect_find "App-written pass plus a blocked label -> refuse (fail closed)" skip \
  "carries dependabot-blocked,dependabot-blocked:downgrade"
_event_fixture; _pr 7 "dependabot[bot]" open "${sha}" acme/site "dependencies"
find_pr
_expect_find "unrelated labels do not block" evaluate
_event_fixture; _pr 7 "dependabot[bot]" open "${other_sha}"
find_pr
_expect_find "PR head moved past the event SHA -> skip, superseded never merges" skip "the event for the new head decides"
_event_fixture; _pr 7 "mallory" open "${sha}"
find_pr
_expect_find "PR not opened by Dependabot -> skip" skip "not dependabot[bot]"
_event_fixture; _pr 7 "dependabot[bot]" closed "${sha}"
find_pr
_expect_find "PR already merged or closed -> skip (a second event after the merge does nothing)" skip "PR #7 is closed"
if ! grep -qF "statuses" "${STUB_DIR}/calls.log"; then _ok "a closed PR stops before the status read"; else _bad "calls: $(<"${STUB_DIR}/calls.log")"; fi
_event_fixture; _pr 7 "dependabot[bot]" open "${sha}" evil/fork
find_pr
_expect_find "PR into another repository -> skip" skip "targets 'evil/fork'"
_event_fixture; printf '%s\n' '[{"number": 7}]' >"${STUB_DIR}/commit-pulls.json"
EV_PRS="[]" find_pr
_expect_find "empty workflow_run.pull_requests -> PR found from the commit" evaluate
if _called "api repos/acme/site/commits/${sha}/pulls"; then _ok "fallback asks which PRs hold the commit"; else _bad "no fallback: $(<"${STUB_DIR}/calls.log")"; fi
_event_fixture; _pr 9 "dependabot[bot]" open "${sha}"
EV_PR=9 EV_PRS="null" find_pr
if [[ "${result}" == evaluate && "$(_out pr_url)" == https://github.com/acme/site/pull/9 ]]; then
  _ok "pull_request_target path uses the event's PR number"
else
  _bad "event PR: decision='${result}' out=${out}"
fi
_event_fixture
TOKEN="" find_pr
_expect_find "no App token -> skip with a warning, no reads" skip "no App token"
if [[ ! -s "${STUB_DIR}/calls.log" ]]; then _ok "no gh call without the App token"; else _bad "calls: $(<"${STUB_DIR}/calls.log")"; fi
_event_fixture
SLUG="" find_pr
_expect_find "no app-slug -> skip: the status author cannot be checked" skip
_event_fixture
EV_SHA="main" find_pr
_expect_find "event head is not a commit SHA -> skip" skip "names no head commit"

# Event run: one look at the checks.
once() { # Env: SANITY, PROOF, READS_N
  rc=0
  out="$(PATH="${here}/stub-dependabot:${PATH}" GITHUB_OUTPUT="${STUB_DIR}/out" \
    PR_URL=https://github.com/acme/site/pull/7 HEAD_SHA="${sha}" REPO=acme/site BASE_REF=main \
    PROOF_RUN_ID="${PROOF-99}" SELF_WORKFLOW="Dependabot Auto-Merge" SANITY_CHECKS="${SANITY-build}" \
    GH_TOKEN=checks-token POLICY_CONTEXT="${ctx}" SETTLE_SECONDS=0 POLL_SECONDS=0 READS="${READS_N-4}" \
    bash -c "${once_sh}" 2>&1)" || rc=$?
  result="$(_out gate)"; reason="$(_out reason)"
  polls="$(cat "${STUB_DIR}/checks.count" 2>/dev/null || echo 0)"
}
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|pass" "${ctx}|pass"
once
_expect_gate "event: every check green -> pass after the settle and two identical reads" pass "" "All 1 other checks"
if [[ "${polls}" -eq 3 ]]; then _ok "event: first look, then two identical reads"; else _bad "event pass after ${polls} reads"; fi
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|pending" "standards|pass"
once
_expect_gate "event: a check still running -> wait quietly, no label" wait "" "1 of 2 checks still running"
if [[ "${polls}" -eq 1 ]]; then _ok "event: a running check costs one read, no settle"; else _bad "pending read ${polls} times"; fi
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|fail" "standards|pass"
once
_expect_gate "event: failed check -> red-check label" blocked red-check "build"
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|fail"
printf '%s\n' "build" >"${STUB_DIR}/main-runs"
once
_expect_gate "event: failure also red on main -> main-red" blocked main-red "build"
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "${ctx}|pass"
once
_expect_gate "event: the policy status alone is not a passing check -> wait" wait "" "0 of 0 checks"
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|skipping" "${ctx}|pass"
once
_expect_gate "event: policy status does not count as a pass -> no-checks" blocked no-checks "all 1 other checks were skipped"
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|pass"
PROOF=555 once
_expect_gate "event: triggering run not in the PR's checks -> cannot-evaluate" blocked cannot-evaluate "do not show run 555"
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|pass"
PROOF="${run_id}" once
_expect_gate "event: on pull_request_target this run's own check is the proof" pass ""
_fixture; echo "${other_sha}" >"${STUB_DIR}/head"
_checks 1 self "build|pass"
once
_expect_gate "event: head moved -> superseded, no merge" superseded "" "the event for the new head decides"
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "standards|pass"
SANITY="build" once
_expect_gate "event: all finished, sanity check never passed -> labeled at once" blocked no-sanity-check "build"
_fixture; echo "${sha}" >"${STUB_DIR}/head"
for n in 1 2 3 4 5 6; do _checks "${n}" self "build|pass" "late-${n}|pass"; done
once
_expect_gate "event: checks keep changing -> wait, never a pass on an unstable list" wait "" "kept changing across 4 reads"
_fixture; : >"${STUB_DIR}/head"
_checks 1 self "build|pass"
once
_expect_gate "event: unreadable head -> cannot-evaluate" blocked cannot-evaluate "could not read the PR head"
# Both the block status and the label write failed: the red policy job alone stops the merge.
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 "dependabot-auto-merge / auto-merge|fail|Dependabot Auto-Merge" "build|pass"
once
_expect_gate "event: a red gate job on this head -> refused, no merge, no label" refused "" "re-run the policy run"
_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 "dependabot-auto-merge / evaluate|cancel|Dependabot Auto-Merge" self "build|pass"
once
_expect_gate "event: a cancelled evaluate job (concurrency) does not refuse" pass ""

# Two events for one PR, run in turn: the second finds the PR closed. One merge, head pinned.
evaluate_merge_sh="$(_estep 'Approve and merge')"
_event_fixture; echo "${sha}" >"${STUB_DIR}/head"
_checks 1 self "build|pass"
find_pr; first_find="${result}"
once; first_gate="${result}"
if [[ "${first_find}" == evaluate && "${first_gate}" == pass ]]; then
  PATH="${here}/stub-dependabot:${PATH}" GITHUB_OUTPUT="${STUB_DIR}/out2" PR_URL="$(_out pr_url)" \
    HEAD_SHA="$(_out head_sha)" REPO=acme/site BASE_REF="$(_out base_ref)" READ_TOKEN=read-token \
    GH_TOKEN=ambient APP_TOKEN=app-token MERGE_ATTEMPTS=3 MERGE_PAUSE_SECONDS=0 \
    bash -c "${evaluate_merge_sh}" >/dev/null 2>&1 || true
fi
_pr 7 "dependabot[bot]" closed "${sha}"
: >"${STUB_DIR}/out"
find_pr
merges="$(grep -c '^pr merge ' "${STUB_DIR}/calls.log" || true)"
pinned="$(grep -c "^pr merge --squash --delete-branch --match-head-commit ${sha} .*\[token=app-token\]" "${STUB_DIR}/calls.log" || true)"
if [[ "${result}" == skip && "${merges}" -eq 1 && "${pinned}" -eq 1 ]]; then
  _ok "two events for one PR -> one merge, pinned to the head, as the App"
else
  _bad "two events: first=${first_find}/${first_gate} second=${result} merges=${merges} pinned=${pinned}"
fi

# Event mode wiring.
ejob='.jobs.evaluate'
for name in "Approve and merge" "Label blocked PR"; do
  a="$(yq ".jobs.auto-merge.steps[] | select(.name == \"${name}\") | .run" "${wf}")"
  b="$(_estep "${name}")"
  if [[ -n "${a}" && "${a}" == "${b}" ]]; then
    _ok "evaluate's '${name}' run block is byte-identical to auto-merge's"
  else
    _bad "'${name}' differs between the two jobs"
  fi
done
e_merge_env="$(_yq "${ejob}.steps[] | select(.name == \"Approve and merge\") | .env | to_entries | map(.key + \"=\" + .value) | join(\" \")")"
if [[ "${e_merge_env}" == *"HEAD_SHA=\${{ steps.find.outputs.head_sha }}"* \
  && "${e_merge_env}" == *"PR_URL=\${{ steps.find.outputs.pr_url }}"* \
  && "${e_merge_env}" == *"APP_TOKEN=\${{ steps.app-token.outputs.token }}"* ]]; then
  _ok "event merge pins the head the Find step checked, as the App"
else
  _bad "evaluate merge env: ${e_merge_env}"
fi
e_secret_steps="$(_yq "[${ejob}.steps[] | select(tostring | test(\"secrets\\.MERGE_APP\")) | .name] | join(\",\")")"
if [[ "${e_secret_steps}" == "Mint App token for check reads,Mint merge App token" ]]; then
  _ok "evaluate: only the two token steps read the App secrets"
else
  _bad "evaluate steps reading App secrets: ${e_secret_steps}"
fi
group="$(_yq "${ejob}.concurrency.group")"
cancel="$(_yq "${ejob}.concurrency.cancel-in-progress")"
if [[ "${group}" == *"github.event.pull_request.head.sha"* && "${group}" == *"github.event.workflow_run.head_sha"* \
  && "${group}" != *"number"* && "${cancel}" == false ]]; then
  _ok "evaluate runs one at a time per head SHA and never cancels a running merge"
else
  _bad "concurrency: group='${group}' cancel='${cancel}'"
fi
e_if="$(_yq "${ejob}.if")"
if [[ "${e_if}" == *"inputs.mode == 'event'"* && "${e_if}" == *"needs.auto-merge.outputs.recorded == 'true'"* \
  && "${e_if}" == *"github.event_name == 'workflow_run'"* && "${e_if}" != *"github.actor"* \
  && "${e_if}" != *"workflow_run.event =="* ]]; then
  _ok "evaluate runs only in event mode, after a recorded pass or on workflow_run, never on github.actor"
else
  _bad "evaluate if: ${e_if}"
fi
mode_default="$(_yq '.on.workflow_call.inputs.mode.default')"
runner_default="$(_yq '.on.workflow_call.inputs.runner.default')"
am_runs_on="$(_yq '.jobs.auto-merge.runs-on')"
if [[ "${mode_default}" == poll && "${runner_default}" == ubuntu-latest \
  && "${am_runs_on}" == "\${{ inputs.mode == 'event' && inputs.runner || 'ubuntu-latest' }}" \
  && "$(_yq "${ejob}.runs-on")" == "\${{ inputs.runner }}" ]]; then
  _ok "default: poll mode on ubuntu-latest; only event mode takes the runner input"
else
  _bad "defaults: mode=${mode_default} runner=${runner_default} runs-on=${am_runs_on}"
fi
default_ok=1
for name in "Mint App token for check reads" "Wait for all checks"; do
  [[ "$(_yq "${steps_q}[] | select(.name == \"${name}\") | .if")" == *"inputs.mode != 'event'"* ]] || default_ok=0
done
for name in "Mint App token for the policy status" "Record policy result"; do
  [[ "$(_yq "${steps_q}[] | select(.name == \"${name}\") | .if")" == *"inputs.mode == 'event'"* ]] || default_ok=0
done
if ((default_ok)); then
  _ok "default: the poll runs unless mode is event; the status steps run only in event mode"
else
  _bad "mode guards on auto-merge steps"
fi
checkouts="$(_yq '[.jobs[].steps[] | .uses // "" | select(test("actions/checkout"))] | length')"
guard="$(yq '.jobs.guard-no-checkout.steps[] | select(.run != null) | .run' "${here}/../.github/workflows/self-review.yml")"
if [[ "${checkouts}" == 0 && "${guard}" == *".github/workflows/dependabot-auto-merge.yml"* \
  && "$(grep -v '^\s*#' "${wf}" | grep -cE 'uses:\s*actions/checkout' || true)" == 0 ]]; then
  _ok "no job checks out code; guard-no-checkout greps the whole file, evaluate included"
else
  _bad "checkout: steps=${checkouts}"
fi
injected="$(_yq '[.jobs[].steps[] | .run // "" | select(test("[$][{][{]"))] | length')"
if [[ "${injected}" == 0 ]]; then
  _ok "no run: block interpolates an expression; event fields arrive through env"
else
  _bad "${injected} run blocks contain \${{ }}"
fi

echo "${pass} passed, ${fail} failed"
[[ "${fail}" -eq 0 ]]
