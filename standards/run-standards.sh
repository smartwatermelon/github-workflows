#!/usr/bin/env bash
# run-standards.sh — the deterministic standards check.
#
#   run-standards.sh [--repo DIR] [--config-dir DIR] [--skip a,b,c] [--node-floor N]
#                    [--changed-since REF]
#
# Runs shellcheck, yamllint, actionlint, zizmor, markdownlint, and the
# Node-floor, Dependabot cooldown and release-age floor checks over the
# tracked files of DIR (default: cwd). Exit 0 only
# when every enabled linter is clean. A linter with nothing to lint passes
# with a notice — absence of files is not a failure.
#
# --changed-since REF narrows the file-based linters to files this branch
# actually changed, plus new untracked files. Without it the linters see every
# tracked file, which is the right behaviour for a deliberate hygiene sweep but
# the wrong one for a feature PR: pre-existing debt in a file the author never
# opened fails their unrelated change. Measured across the fleet, that was the
# single largest source of standards-check failures.
#
# claude-ignore: warn-only, whole-repo.
#
# Scope: the flag narrows the four linters that enumerate through _tracked
# (shellcheck, yamllint, zizmor, markdownlint). actionlint and the Node-floor
# check find their own inputs and stay whole-repo — both are cheap, and
# neither has ever produced a failure on this fleet.
#
# Config precedence, per linter: a config at the repo root wins; otherwise
# the canonical file under --config-dir (github-workflows/standards/) is
# used. zizmor's canonical config is ../zizmor.yml relative to --config-dir.
#
# Same script runs in CI (standards-check.yml) and locally.
set -euo pipefail

repo="$(pwd)"
config_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
skip=""
node_floor="22"
changed_since=""
while (($# > 0)); do
  case "$1" in
    --repo) repo="$2"; shift 2 ;;
    --config-dir) config_dir="$2"; shift 2 ;;
    --skip) skip="$2"; shift 2 ;;
    --node-floor) node_floor="$2"; shift 2 ;;
    --changed-since) changed_since="$2"; shift 2 ;;
    *) echo "::error::unknown argument: $1"; exit 2 ;;
  esac
done
repo="$(cd "${repo}" && pwd)"
config_dir="$(cd "${config_dir}" && pwd)"

# Fail loudly on a directory git cannot read. Every file-based linter
# enumerates through `_tracked || true`, so without this guard a non-repo (or
# a repo git refuses, e.g. dubious ownership) yields an empty file list and
# each linter reports a clean pass over nothing.
if ! git -C "${repo}" rev-parse --git-dir >/dev/null 2>&1; then
  echo "::error::--repo ${repo} is not a git repository"
  exit 2
fi

_skipped() { [[ ",${skip}," == *",$1,"* ]]; }
# Say which mode is in effect. A run that lints 3 files and one that lints 300
# both print "all enabled linters clean", so without this line the scope of a
# green check is not recoverable from its log.
if [[ -n "${changed_since}" ]]; then
  echo "scope: files changed since ${changed_since} (+ new untracked files)"
else
  echo "scope: all tracked files (whole-repo hygiene mode)"
fi
_header() { echo; echo "== $1"; }

# Say WHAT failed, not just that something did (dev-env#113). A red check
# whose only text is "shellcheck found problems" sends the reader into the raw
# job log to find the rule and the file. So each linter's output is captured
# as it streams, and a failure is reported three ways:
#   - the linter's ::error:: annotation carries the start of its findings, so
#     the check's annotation list shows the rule and the file;
#   - the final ::error:: line names every linter that failed;
#   - when GITHUB_STEP_SUMMARY is set (CI), the run summary gets each failed
#     linter's output. Nothing is written there on a clean run.
failed=()
out_dir="$(mktemp -d)"
trap 'rm -rf "${out_dir}"' EXIT
annotation_lines=20
summary_lines=200

# Workflow-command data must encode %, CR and LF, or a multi-line message is
# cut at the first newline and a literal "%0A" in the findings is misread.
_annotation_escape() {
  local s="$1"
  s="${s//'%'/%25}"
  s="${s//$'\r'/%0D}"
  s="${s//$'\n'/%0A}"
  printf '%s' "${s}"
}

# _fail NAME [LOG]: record a failed linter and annotate it with the head of
# its captured output.
_fail() {
  local name="$1" log="${2:-}" msg total
  failed+=("${name}")
  msg="${name} found problems"
  if [[ -n "${log}" && -s "${log}" ]]; then
    total="$(wc -l <"${log}" | tr -d ' ')"
    msg+=$'\n'"$(head -n "${annotation_lines}" "${log}")"
    if ((total > annotation_lines)); then
      msg+=$'\n'"... $((total - annotation_lines)) more line(s); see the job log or run summary"
    fi
  fi
  echo "::error title=${name}::$(_annotation_escape "${msg}")"
}

# _lint NAME CMD...: run CMD from the repo root, streaming its output to the
# log as before while keeping a copy for _fail. pipefail (set above) makes the
# pipeline's status the linter's, not tee's.
_lint() {
  local name="$1"
  shift
  if (cd "${repo}" && "$@") 2>&1 | tee "${out_dir}/${name}.log"; then
    return 0
  fi
  _fail "${name}" "${out_dir}/${name}.log"
}

_write_summary() {
  [[ -n "${GITHUB_STEP_SUMMARY:-}" ]] || return 0
  local name log total
  {
    echo "## standards-check failed: $(IFS=,; echo "${failed[*]}" | sed 's/,/, /g')"
    for name in "${failed[@]}"; do
      log="${out_dir}/${name}.log"
      echo
      echo "### ${name}"
      echo
      if [[ -s "${log}" ]]; then
        echo '````text'
        head -n "${summary_lines}" "${log}"
        echo '````'
        total="$(wc -l <"${log}" | tr -d ' ')"
        if ((total > summary_lines)); then
          echo
          echo "_Truncated: $((total - summary_lines)) more line(s) in the job log._"
        fi
      else
        echo "_No output captured; see the job log._"
      fi
    done
  } >>"${GITHUB_STEP_SUMMARY}"
}

# Fail loudly on a --changed-since ref git cannot resolve. Left to fall
# through, an unresolvable ref yields an empty changed set, every file-based
# linter reports a clean pass over nothing, and the check goes green having
# linted zero files — the same false-OK shape the non-repo guard above exists
# to prevent.
if [[ -n "${changed_since}" ]] &&
  ! git -C "${repo}" rev-parse --verify --quiet "${changed_since}^{commit}" >/dev/null; then
  echo "::error::--changed-since ${changed_since} is not a resolvable commit in ${repo}"
  exit 2
fi

# The file set every file-based linter enumerates.
#
# Default: all tracked and untracked-but-not-ignored files.
#
# With --changed-since REF: the files this branch changed, plus new untracked
# files. Both halves matter — the diff covers edits to existing files, and
# ls-files --others covers a file added but not yet committed, which has no
# diff entry against REF at all.
#
# The changed set is intersected with the default set rather than used
# directly, so .gitignore handling, deleted files (ACMR excludes D), and the
# "is this file even ours" question all keep exactly one answer.
_tracked_all() { git -C "${repo}" ls-files -z --cached --others --exclude-standard; }
_tracked() {
  if [[ -z "${changed_since}" ]]; then
    _tracked_all
    return
  fi
  local -A changed=()
  local f
  while IFS= read -r -d '' f; do changed["${f}"]=1; done < <(
    git -C "${repo}" diff --name-only -z --diff-filter=ACMR "${changed_since}" || true
  )
  while IFS= read -r -d '' f; do changed["${f}"]=1; done < <(
    git -C "${repo}" ls-files -z --others --exclude-standard || true
  )
  while IFS= read -r -d '' f; do
    [[ -n "${changed[${f}]:-}" ]] && printf '%s\0' "${f}"
  done < <(_tracked_all || true)
}

# Shell lint pass over *.sh, *.bash, and files whose shebang is a
# bourne-family shell. (Do not start this comment with the linter's name
# followed by a colon: that parses as a shellcheck directive, SC1073.)
if _skipped shellcheck; then echo "== shellcheck: skipped by input"; else
  _header shellcheck
  files=()
  while IFS= read -r -d '' f; do
    case "${f}" in
      *.sh|*.bash) files+=("${f}") ;;
      *)
        first=""
        [[ -f "${repo}/${f}" ]] && first="$(head -c 64 "${repo}/${f}" 2>/dev/null | head -1 || true)"
        if [[ -n "${first}" ]] && grep -qE '^#!.*\b(ba)?sh\b' <<<"${first}"; then
          files+=("${f}")
        fi
        ;;
    esac
  done < <(_tracked || true)
  if ((${#files[@]} == 0)); then echo "::notice::no shell files"; else
    # Config precedence, as for the other linters: a repo-root .shellcheckrc
    # wins, else the canonical file here. Passing it explicitly matters more
    # than elsewhere -- shellcheck searches ANCESTOR directories, so a bare
    # invocation under a checkout whose parent carries a .shellcheckrc picks
    # up settings CI never intended (claude-config#534).
    #
    # Note these do not merge: --rcfile replaces the search, and a repo-root
    # file halts it. A repo-local config therefore restates the whole policy.
    cfg=""
    if [[ -f "${repo}/.shellcheckrc" ]]; then cfg="${repo}/.shellcheckrc"; fi
    [[ -n "${cfg}" ]] || cfg="${config_dir}/shellcheckrc"
    _lint shellcheck shellcheck --rcfile "${cfg}" -S info "${files[@]}"
  fi
fi

# yamllint: *.yml, *.yaml
if _skipped yamllint; then echo "== yamllint: skipped by input"; else
  _header yamllint
  files=()
  while IFS= read -r -d '' f; do
    case "${f}" in
      *.yml|*.yaml) files+=("${f}") ;;
      *) ;;
    esac
  done < <(_tracked || true)
  if ((${#files[@]} == 0)); then echo "::notice::no YAML files"; else
    cfg=""
    for c in .yamllint .yamllint.yml .yamllint.yaml; do
      if [[ -f "${repo}/${c}" ]]; then cfg="${repo}/${c}"; break; fi
    done
    [[ -n "${cfg}" ]] || cfg="${config_dir}/yamllint.yml"
    _lint yamllint yamllint -c "${cfg}" -f parsable "${files[@]}"
  fi
fi

# actionlint: .github/workflows only; it finds them itself.
if _skipped actionlint; then echo "== actionlint: skipped by input"; else
  _header actionlint
  if compgen -G "${repo}/.github/workflows/*.y*ml" >/dev/null; then
    _lint actionlint actionlint -shellcheck= -pyflakes=
  else echo "::notice::no workflows"; fi
fi

# zizmor: .github/workflows/*.yml|*.yaml only (a tracked example workflow
# living elsewhere, e.g. docs/examples/.github/workflows/, is out of scope).
# Config: repo-root zizmor.yml, else the canonical policy one level above
# config-dir.
if _skipped zizmor; then echo "== zizmor: skipped by input"; else
  _header zizmor
  files=()
  while IFS= read -r -d '' f; do
    case "${f}" in
      .github/workflows/*.yml|.github/workflows/*.yaml) files+=("${f}") ;;
      *) ;;
    esac
  done < <(_tracked || true)
  if ((${#files[@]} == 0)); then echo "::notice::no workflows"; else
    cfg="${repo}/zizmor.yml"; [[ -f "${cfg}" ]] || cfg="${config_dir}/../zizmor.yml"
    _lint zizmor zizmor --config "${cfg}" --min-severity low --no-online-audits "${files[@]}"
  fi
fi

# markdownlint: *.md via markdownlint-cli2; repo config wins, else canonical.
if _skipped markdownlint; then echo "== markdownlint: skipped by input"; else
  _header markdownlint
  files=()
  while IFS= read -r -d '' f; do
    case "${f}" in
      *.md) files+=("${f}") ;;
      *) ;;
    esac
  done < <(_tracked || true)
  if ((${#files[@]} == 0)); then echo "::notice::no Markdown files"; else
    cfg=""
    for c in .markdownlint-cli2.jsonc .markdownlint-cli2.yaml .markdownlint-cli2.cjs .markdownlint.jsonc .markdownlint.json .markdownlint.yaml .markdownlint.yml .markdownlintrc; do
      if [[ -f "${repo}/${c}" ]]; then cfg="${repo}/${c}"; break; fi
    done
    [[ -n "${cfg}" ]] || cfg="${config_dir}/markdownlint.json"
    _lint markdownlint markdownlint-cli2 --config "${cfg}" "${files[@]}"
  fi
fi

# node-floor
if _skipped node-floor; then echo "== node-floor: skipped by input"; else
  _header node-floor
  _lint node-floor bash "${config_dir}/check-node-floor.sh" "${repo}" "${node_floor}"
fi

# dependabot-cooldown: each Dependabot entry needs a cooldown of 3+ days
# (dev-env, 2026-11-02).
if _skipped dependabot-cooldown; then echo "== dependabot-cooldown: skipped by input"; else
  _header dependabot-cooldown
  _lint dependabot-cooldown bash "${config_dir}/check-dependabot-cooldown.sh" "${repo}" 3
fi

# release-age: a set npm, pnpm or bun release age must be 3+ days. Unset
# passes by decision (dev-env, 2026-11-04).
if _skipped release-age; then echo "== release-age: skipped by input"; else
  _header release-age
  _lint release-age bash "${config_dir}/check-release-age.sh" "${repo}" 3
fi

# dependabot-drift: warning-only (github-workflows#231); never adds to failed[].
if _skipped dependabot-drift; then echo "== dependabot-drift: skipped by input"; else
  _header dependabot-drift
  bash "${config_dir}/check-dependabot-drift.sh" "${repo}"
fi

# claude-ignore: warning-only (dev-env#178); never adds to failed[].
if _skipped claude-ignore; then echo "== claude-ignore: skipped by input"; else
  _header claude-ignore
  bash "${config_dir}/check-claude-ignore.sh" "${repo}"
fi

echo
if ((${#failed[@]} > 0)); then
  _write_summary
  echo "::error::standards-check failed: $(IFS=,; echo "${failed[*]}" | sed 's/,/, /g')"
  exit 1
fi
echo "standards-check: all enabled linters clean"
