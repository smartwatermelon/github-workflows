#!/usr/bin/env bash
# Tests check-release-waiting.sh on throwaway repos with stub gh and curl.

# Never touches this repo's tags or issues.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="${here}/../release-waiting/check-release-waiting.sh"
stubs="${here}/stub-release-waiting"
# Isolate from the developer's global git config (hooks, signing, identity).
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.invalid
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.invalid
export PATH="${stubs}:${PATH}"
unset NTFY_TOPIC GH_TOKEN
export NOW=1800000000
tmp="$(mktemp -d "${TMPDIR:-/tmp}/release-waiting-test.XXXXXX")"
trap 'rm -rf "${tmp}"' EXIT
pass=0; fail=0
_ok() { echo "  ok   $1"; pass=$((pass + 1)); }
_bad() { echo "  FAIL $1"; fail=$((fail + 1)); }
_has() { if grep -qF -- "$2" "$3" 2>/dev/null; then _ok "$1"; else _bad "$1: '$2' not in ${3##*/}"; fi; }
_lacks() { if grep -qF -- "$2" "$3" 2>/dev/null; then _bad "$1: '$2' found in ${3##*/}"; else _ok "$1"; fi; }

config="${tmp}/families.tsv"
printf '%s\t%s\t%s\t%s\t%s\t%s\n' fam fam-v1 fam/v 1 \
  'o/canary:.github/workflows/fam.yml,o/private:.github/workflows/fam.yml' \
  'On each canary, one run on the release passed.' >"${config}"

# _case NAME: fresh fixture repo r with commits c1..c4 and an empty stub dir.
_case() {
  echo "== $1"
  r="${tmp}/$1"
  export STUB_DIR="${tmp}/$1.stub"
  mkdir -p "${STUB_DIR}/files"
  : >"${STUB_DIR}/calls.log"
  git init -q "${r}"
  local n
  c=()
  for n in 1 2 3 4; do
    GIT_COMMITTER_DATE="@$((1799000000 + n)) +0000" git -C "${r}" commit -q --allow-empty -m "c${n}"
    c[n]="$(git -C "${r}" rev-parse HEAD)"
  done
}

# _run [ARGS...]: run the script against r; sets rc and out.
_run() {
  rc=0
  out="${STUB_DIR}/out"
  bash "${script}" --repo-dir "${r}" --remote "${r}" --config "${config}" "$@" >"${out}" 2>&1 || rc=$?
}

_open_issue() { # _open_issue NUMBER TITLE BODYFILE
  jq -n --argjson n "$1" --arg t "$2" --rawfile b "$3" '[{number: $n, title: $t, body: $b}]' >"${STUB_DIR}/issues.json"
}

_case nolag
git -C "${r}" tag fam/v1.0.0 "${c[2]}"
git -C "${r}" tag fam-v1 "${c[2]}"
_run
if [[ "${rc}" -eq 0 ]]; then _ok "no lag exits 0"; else _bad "no lag exit ${rc}"; fi
_lacks "no lag opens no issue" "issue create" "${STUB_DIR}/calls.log"
printf '<!-- release-waiting:fam -->\nold\n' >"${STUB_DIR}/old"
_open_issue 7 "ACTION: release waiting: fam fam/v1.0.0 -> fam-v1" "${STUB_DIR}/old"
_run
_has "no lag closes the open issue" "issue close 7" "${STUB_DIR}/calls.log"
_has "close carries a comment" "--comment Closed by the release waiting check" "${STUB_DIR}/calls.log"

_case lag
git -C "${r}" tag fam/v1.0.0 "${c[1]}"
git -C "${r}" tag fam/v1.1.0 "${c[3]}"
git -C "${r}" tag fam-v1 "${c[1]}"
printf 'uses: smartwatermelon/github-workflows/.github/workflows/fam.yml@fam/v1.1.0\n' >"${STUB_DIR}/files/o__canary"
export NTFY_TOPIC=test-topic
_run
unset NTFY_TOPIC
b="${STUB_DIR}/created-body"
if [[ "${rc}" -eq 0 ]]; then _ok "lag exits 0"; else _bad "lag exit ${rc}"; fi
_has "issue created with the title prefix" "--title ACTION: release waiting: fam fam/v1.1.0 -> fam-v1" "${STUB_DIR}/calls.log"
_has "issue assigned" "--assignee twistedmelonman" "${STUB_DIR}/calls.log"
_has "issue labeled" "--label release-waiting" "${STUB_DIR}/calls.log"
_has "missing label is created" "label create release-waiting" "${STUB_DIR}/calls.log"
_has "body carries the marker" "<!-- release-waiting:fam -->" "${b}"
_has "lease names the floating tag's full SHA" "--force-with-lease=refs/tags/fam-v1:${c[1]}" "${b}"
_has "refspec pushes the release's full SHA" "origin ${c[3]}:refs/tags/fam-v1" "${b}"
_has "push disables followTags" "-c push.followTags=false push" "${b}"
_has "compare link" "/compare/${c[1]}...${c[3]}" "${b}"
_has "days waited from NOW" "It has waited 11 days" "${b}"
_has "readable canary on the release is checked" "- [x] o/canary pins \`fam/v1.1.0\`." "${b}"
_has "unreadable canary says check by hand" "- [ ] o/private: this token cannot read the caller file. Check by hand:" "${b}"
_has "proof step is an open box" "- [ ] On each canary, one run on the release passed." "${b}"
_lacks "release on a release commit: no warning" "[!WARNING]" "${b}"
if LC_ALL=C grep -q $'\xe2\x80\x94\|\xe2\x80\x93' "${b}"; then _bad "body has an em or en dash"; else _ok "body has no em or en dash"; fi
pushes="$(grep -c . "${STUB_DIR}/curl.log" || true)"
if [[ "${pushes}" -eq 1 ]]; then _ok "one ntfy push on first open"; else _bad "ntfy pushes: ${pushes}"; fi
_lacks "ntfy topic not printed" "test-topic" "${out}"
# Second run: the issue now exists with the same body; a later NOW changes only the days line.
_open_issue 101 "ACTION: release waiting: fam fam/v1.1.0 -> fam-v1" "${b}"
: >"${STUB_DIR}/calls.log"; : >"${STUB_DIR}/curl.log"
export NTFY_TOPIC=test-topic
NOW=1800500000 _run
unset NTFY_TOPIC
_lacks "unchanged body is not edited" "issue edit" "${STUB_DIR}/calls.log"
_lacks "no second issue" "issue create" "${STUB_DIR}/calls.log"
if [[ -s "${STUB_DIR}/curl.log" ]]; then _bad "ntfy pushed again for an open issue"; else _ok "no ntfy push while the issue stays open"; fi
_has "unchanged is reported" "unchanged #101" "${out}"
# Same release, real change (a canary pin moves): the edit keeps Andrew's tick.
sed -e 's/^- \[ \] On each canary/- [x] On each canary/' "${b}" >"${STUB_DIR}/ticked-lf"
_open_issue 101 "ACTION: release waiting: fam fam/v1.1.0 -> fam-v1" "${STUB_DIR}/ticked-lf"
printf 'uses: smartwatermelon/github-workflows/.github/workflows/fam.yml@fam/v1.0.0\n' >"${STUB_DIR}/files/o__canary"
: >"${STUB_DIR}/calls.log"
_run
_has "same release, changed canary: edited" "issue edit 101" "${STUB_DIR}/calls.log"
_has "same release: the edit keeps Andrew's tick" "- [x] On each canary, one run on the release passed." "${STUB_DIR}/edited-body"
_lacks "same release: no newer-release comment" "issue comment" "${STUB_DIR}/calls.log"
printf 'uses: smartwatermelon/github-workflows/.github/workflows/fam.yml@fam/v1.1.0\n' >"${STUB_DIR}/files/o__canary"
# Andrew ticks the proof box, and the body comes back with CRLF endings: still no edit.
sed -e 's/^- \[ \] On each canary/- [x] On each canary/' -e 's/$/\r/' "${b}" >"${STUB_DIR}/ticked"
_open_issue 101 "ACTION: release waiting: fam fam/v1.1.0 -> fam-v1" "${STUB_DIR}/ticked"
: >"${STUB_DIR}/calls.log"
_run
_lacks "a ticked box and CRLF endings cause no edit" "issue edit" "${STUB_DIR}/calls.log"
# A newer release changes the body: edit plus a comment, since an edit sends no mail.
git -C "${r}" tag fam/v1.2.0 "${c[4]}"
_run
_has "changed body is edited" "issue edit 101" "${STUB_DIR}/calls.log"
_has "newer release gets a comment" "issue comment 101" "${STUB_DIR}/calls.log"
_has "edited body names the newer release" "origin ${c[4]}:refs/tags/fam-v1" "${STUB_DIR}/edited-body"
_has "a newer release reopens the proof box" "- [ ] On each canary, one run on the release passed." "${STUB_DIR}/edited-body"

_case offrelease
git -C "${r}" tag fam/v1.0.0 "${c[1]}"
git -C "${r}" tag fam/v1.1.0 "${c[3]}"
git -C "${r}" tag fam-v1 "${c[2]}"
_run
_has "floating tag on no release: warning" "[!WARNING]" "${STUB_DIR}/created-body"
_has "floating tag on no release: says never released" "No \`fam/v1.X.Y\` release points at that commit." "${STUB_DIR}/created-body"
_has "floating tag on no release: still gives the move" "origin ${c[3]}:refs/tags/fam-v1" "${STUB_DIR}/created-body"

_case ahead
git -C "${r}" tag fam/v1.0.0 "${c[2]}"
git -C "${r}" tag fam-v1 "${c[4]}"
_run
_has "floating tag ahead of every release: issue" "--title ACTION: release waiting: fam fam-v1 is on no release" "${STUB_DIR}/calls.log"
_has "ahead: says never released" "Callers run code that was never released." "${STUB_DIR}/created-body"
_lacks "ahead: no command that walks the tag back" "force-with-lease" "${STUB_DIR}/created-body"

_case annotated
git -C "${r}" tag fam/v1.0.0 "${c[1]}"
GIT_COMMITTER_DATE="@1799500000 +0000" git -C "${r}" tag -a -m rel fam/v1.1.0 "${c[3]}"
git -C "${r}" tag fam-v1 "${c[1]}"
obj="$(git -C "${r}" rev-parse fam/v1.1.0)"
_run --dry-run
_has "annotated release resolves to its commit" "origin ${c[3]}:refs/tags/fam-v1" "${out}"
_lacks "annotated tag object never used" "${obj}" "${out}"
_has "annotated release dated by its tagger" "Released on 2027-01-09" "${out}"
_case annotatedok
GIT_COMMITTER_DATE="@1799500000 +0000" git -C "${r}" tag -a -m rel fam/v1.1.0 "${c[3]}"
git -C "${r}" tag fam-v1 "${c[3]}"
_run
_has "lightweight floating on annotated release is ok" "state=ok off_release=false" "${out}"

_case majors
git -C "${r}" tag fam/v1.1.0 "${c[3]}"
git -C "${r}" tag fam/v2.0.0 "${c[4]}"
git -C "${r}" tag fam/v10.0.0 "${c[4]}"
git -C "${r}" tag fam-v1 "${c[3]}"
_run
_has "newer majors ignored" "newest fam/v1.1.0=${c[3]:0:7} state=ok" "${out}"

_case othermajor
git -C "${r}" tag fam/v1.1.0 "${c[2]}"
git -C "${r}" tag fam/v2.0.0 "${c[4]}"
git -C "${r}" tag fam-v1 "${c[4]}"
_run
_has "floating tag on another major's release is flagged" "state=ahead off_release=true" "${out}"
_has "another major's release: title names it" "--title ACTION: release waiting: fam fam-v1 is on fam/v2.0.0" "${STUB_DIR}/calls.log"
_has "another major's release: body names it" "That is \`fam/v2.0.0\`, a release of another major." "${STUB_DIR}/created-body"
_lacks "another major's release: no never-released claim" "never released" "${STUB_DIR}/created-body"

_case versort
git -C "${r}" tag fam/v1.9.0 "${c[2]}"
git -C "${r}" tag fam/v1.10.0 "${c[3]}"
git -C "${r}" tag fam-v1 "${c[2]}"
_run --dry-run
_has "v1.10.0 sorts above v1.9.0" "newest fam/v1.10.0=${c[3]:0:7} state=lag" "${out}"
_lacks "dry run opens nothing" "issue create" "${STUB_DIR}/calls.log"
_lacks "dry run creates no label" "label create" "${STUB_DIR}/calls.log"
_has "dry run says what it would do" "dry run: would open: ACTION: release waiting: fam fam/v1.10.0 -> fam-v1" "${out}"

_case nosecret
git -C "${r}" tag fam/v1.1.0 "${c[3]}"
git -C "${r}" tag fam-v1 "${c[1]}"
_run
if [[ "${rc}" -eq 0 ]]; then _ok "missing NTFY_TOPIC still exits 0"; else _bad "missing NTFY_TOPIC exit ${rc}"; fi
_has "missing NTFY_TOPIC is logged" "NTFY_TOPIC is not set" "${out}"
if [[ -s "${STUB_DIR}/curl.log" ]]; then _bad "curl ran without a topic"; else _ok "no curl without a topic"; fi

_case stale
git -C "${r}" tag fam/v1.1.0 "${c[3]}"
git -C "${r}" tag fam-v1 "${c[1]}"
git clone -q "${r}" "${tmp}/stale-clone"
git -C "${r}" tag -f fam-v1 "${c[3]}" >/dev/null
rc=0
bash "${script}" --repo-dir "${tmp}/stale-clone" --remote "${r}" --config "${config}" >"${STUB_DIR}/out" 2>&1 || rc=$?
_has "remote positions win over a stale local tag" "fam: floating fam-v1=${c[3]:0:7}" "${STUB_DIR}/out"

_case nohistory
git -C "${r}" tag fam/v1.1.0 "${c[3]}"
git -C "${r}" tag fam-v1 "${c[1]}"
git init -q "${tmp}/empty"
rc=0
bash "${script}" --repo-dir "${tmp}/empty" --remote "${r}" --config "${config}" >"${STUB_DIR}/out" 2>&1 || rc=$?
if [[ "${rc}" -ne 0 ]]; then _ok "missing history fails, never a false lag"; else _bad "missing history exited 0"; fi
_has "missing history names the cause" "needs full history" "${STUB_DIR}/out"

echo "${pass} passed, ${fail} failed"
[[ "${fail}" -eq 0 ]]
