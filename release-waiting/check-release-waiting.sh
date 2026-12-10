#!/usr/bin/env bash
# One issue per release that waits for its floating tag. README.md "Release waiting alerts".

# Args: [--dry-run] [--repo-dir DIR] [--remote REMOTE] [--config FILE]

# Env: GH_TOKEN, ISSUE_REPO, ASSIGNEE, LABEL, NTFY_TOPIC (optional), NTFY_BASE, NOW (epoch, tests).

# Tag positions come from ls-remote, never local refs, so a stale checkout cannot hide a lag.

set -euo pipefail
shopt -s inherit_errexit

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
dry_run=false
repo_dir="."
remote="origin"
config="${here}/families.tsv"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) dry_run=true; shift ;;
    --repo-dir) repo_dir="$2"; shift 2 ;;
    --remote) remote="$2"; shift 2 ;;
    --config) config="$2"; shift 2 ;;
    *) echo "check-release-waiting.sh: unknown argument: $1" >&2; exit 2 ;;
  esac
done

issue_repo="${ISSUE_REPO:-smartwatermelon/github-workflows}"
assignee="${ASSIGNEE:-twistedmelonman}"
label="${LABEL:-release-waiting}"
now="${NOW:-$(date +%s)}"
title_prefix="ACTION: release waiting:"
tilde='~' # printed for Andrew's terminal, never expanded here
clone_path="${tilde}/Developer/github-workflows"
failed=0

[[ -f "${config}" ]] || { echo "check-release-waiting.sh: config not found: ${config}" >&2; exit 2; }

# tag name -> commit SHA, peeled through annotated tags; tag name -> tag object for annotated tags.
declare -A tag_commit=() tag_object=()
if ! remote_refs="$(git -C "${repo_dir}" ls-remote --tags "${remote}")"; then
  echo "check-release-waiting.sh: git ls-remote --tags ${remote} failed" >&2
  exit 1
fi
while read -r sha ref; do
  [[ -z "${ref}" ]] && continue
  name="${ref#refs/tags/}"
  if [[ "${name}" == *'^{}' ]]; then
    name="${name%'^{}'}"
    tag_object["${name}"]="${tag_commit[${name}]-}"
    tag_commit["${name}"]="${sha}"
  elif [[ -z "${tag_commit[${name}]-}" ]]; then
    tag_commit["${name}"]="${sha}"
  else
    # The peeled line came first; this line is the tag object.
    tag_object["${name}"]="${sha}"
  fi
done <<<"${remote_refs}"

day() { TZ=UTC printf '%(%Y-%m-%d)T' "$1"; }

# release_epoch TAG: tagger time of an annotated tag, else the commit time.
release_epoch() {
  local tag="$1" obj="${tag_object[$1]-}" t=""
  if [[ -n "${obj}" ]]; then
    t="$(git -C "${repo_dir}" cat-file -p "${obj}" 2>/dev/null | sed -n 's/^tagger .* \([0-9][0-9]*\) [-+][0-9]*$/\1/p' | head -1)"
  fi
  [[ -n "${t}" ]] || t="$(git -C "${repo_dir}" log -1 --format=%ct "${tag_commit[${tag}]}")"
  printf '%s' "${t}"
}

# is_ancestor A B: 0 when A is an ancestor of or equal to B, 1 when not. Missing history exits the script.
is_ancestor() {
  local rc=0
  git -C "${repo_dir}" merge-base --is-ancestor "$1" "$2" 2>/dev/null || rc=$?
  if [[ "${rc}" -gt 1 ]]; then
    echo "check-release-waiting.sh: cannot compare $1 and $2 (exit ${rc}); the checkout needs full history and tags" >&2
    exit 1
  fi
  return "${rc}"
}

# canary_lines FAMILY RELEASE CANARIES: one checklist line per canary caller file.
canary_lines() {
  local family="$1" release="$2" list="$3" entry repo path link content pin
  [[ "${list}" == "-" ]] && { echo "- [ ] This family has no standing canary. Prove the release on one caller by hand."; return 0; }
  IFS=',' read -r -a entries <<<"${list}"
  for entry in "${entries[@]}"; do
    repo="${entry%%:*}"; path="${entry#*:}"
    link="https://github.com/${repo}/blob/HEAD/${path}"
    if ! content="$(gh api -H 'Accept: application/vnd.github.raw' "repos/${repo}/contents/${path}" 2>/dev/null)"; then
      echo "- [ ] ${repo}: this token cannot read the caller file. Check by hand: ${link}"
      continue
    fi
    pin="$(grep -oE "smartwatermelon/github-workflows/\.github/workflows/${family}\.yml@[^[:space:]\"']+" <<<"${content}" | head -1 || true)"
    pin="${pin#*@}"
    if [[ -z "${pin}" ]]; then
      echo "- [ ] ${repo}: no pin of ${family}.yml found. Check by hand: ${link}"
    elif [[ "${pin}" == "${release}" ]]; then
      echo "- [x] ${repo} pins \`${pin}\`."
    else
      echo "- [ ] ${repo} pins \`${pin}\`, not \`${release}\`. Pin it to the release first: ${link}"
    fi
  done
}

# Every open issue, read once. The issue is found by its body marker, never by its title.
if ! open_issues="$(gh issue list -R "${issue_repo}" --state open --limit 500 --json number,title,body)"; then
  echo "check-release-waiting.sh: could not list open issues in ${issue_repo}; refusing to continue, a new issue could duplicate one" >&2
  exit 1
fi

# find_issue FAMILY: number of the open issue whose body carries the family marker, or empty.
find_issue() {
  jq -r --arg m "<!-- release-waiting:$1 -->" \
    '[.[] | select(.body | contains($m))] | sort_by(.number) | .[0].number // empty' <<<"${open_issues}"
}

issue_field() { jq -r --argjson n "$1" --arg f "$2" '.[] | select(.number == $n) | .[$f]' <<<"${open_issues}"; }

# comparable: drops CRs and the daily days line, and unticks boxes, so ticks and new days cause no rewrite.
comparable() { sed -e 's/\r$//' -e 's/^- \[x\] /- [ ] /' | grep -v '^- Released on ' || true; }

# keep_ticks OLD_BODY: prints the new body from stdin with every box ticked in OLD_BODY still ticked.
keep_ticks() {
  local old="$1" line
  local -A ticked=()
  while IFS= read -r line; do
    line="${line%$'\r'}"
    [[ "${line}" == '- [x] '* ]] && ticked["${line#'- [x] '}"]=1
  done <<<"${old}"
  while IFS= read -r line; do
    if [[ "${line}" == '- [ ] '* && -n "${ticked[${line#'- [ ] '}]-}" ]]; then line="- [x] ${line#'- [ ] '}"; fi
    printf '%s\n' "${line}"
  done
}

label_ready=false
ensure_label() {
  [[ "${label_ready}" == true ]] && return 0
  if ! gh api "repos/${issue_repo}/labels/${label}" >/dev/null 2>&1; then
    gh label create "${label}" -R "${issue_repo}" --color D93F0B \
      --description "A release waits for its floating tag to move" >/dev/null
    echo "created label ${label}"
  fi
  label_ready=true
}

notify() {
  local title="$1" message="$2" url="$3" priority="$4"
  if [[ -z "${NTFY_TOPIC-}" ]]; then
    echo "::notice::NTFY_TOPIC is not set; no push sent for '${title}'. The issue still notifies by mail."
    return 0
  fi
  # The topic is the secret. It goes only in the URL; curl output is discarded so no error can echo it.
  if ! printf '%s' "${message}" | curl -fsS --max-time 20 --retry 2 \
    -H "Title: ${title}" -H "Priority: ${priority}" -H "Tags: label" -H "Click: ${url}" \
    --data-binary @- "${NTFY_BASE:-https://ntfy.sh}/${NTFY_TOPIC}" >/dev/null 2>&1; then
    echo "::error::ntfy delivery failed for '${title}'"
    failed=1
    return 0
  fi
  echo "ntfy: sent priority ${priority}: ${title}"
}

# render_body: prints the issue body from the per-family globals set in the main loop.
render_body() {
  local fs="${float_sha:0:7}" rs="${rel_sha:0:7}" rel_day now_day
  rel_day="$(day "${rel_epoch}")"
  now_day="$(day "${now}")"
  echo "<!-- release-waiting:${family} -->"
  echo "<!-- release-waiting-release:${release} -->"
  echo
  echo "## What is waiting"
  echo
  if [[ "${state}" == ahead ]]; then
    echo "The floating tag \`${floating}\` points at \`${fs}\`. ${off_text}"
    echo "It is ahead of the newest release of its major, \`${release}\` at \`${rs}\`."
  else
    echo "The release \`${release}\` is ready. The floating tag \`${floating}\` does not point at it yet."
    echo "Callers that pin \`${floating}\` do not get this release until the tag moves."
  fi
  echo
  echo "- Release: \`${release}\` at \`${rel_sha}\`"
  echo "- Floating tag: \`${floating}\` at \`${float_sha}\`"
  echo "- Changes: [compare ${fs}...${rs}](https://github.com/${issue_repo}/compare/${float_sha}...${rel_sha})"
  echo "- Released on ${rel_day}. It has waited ${waited} days, as of ${now_day}."
  if [[ "${off_release}" == true && "${state}" != ahead ]]; then
    echo
    echo "> [!WARNING]"
    echo "> \`${floating}\` points at \`${fs}\`. ${off_text}"
  fi
  echo
  echo "## Canary status"
  echo
  canary_lines "${family}" "${release}" "${canaries}"
  echo "- [ ] ${proof}"
  echo
  if [[ "${state}" == ahead ]]; then
    echo "## What to decide"
    echo
    echo "Cut a release at \`${fs}\`, or move \`${floating}\` back to \`${release}\`."
    echo "This issue gives no command. Moving a tag backward needs your decision."
  else
    echo "## How to move the tag"
    echo
    echo "Run these commands in your own terminal. An agent never moves a tag."
    echo
    echo '```bash'
    echo "git -C ${clone_path} fetch --force --tags origin"
    echo "git -C ${clone_path} rev-parse '${release}^{commit}'   # expect ${rel_sha}"
    echo "git -C ${clone_path} rev-parse '${floating}^{commit}'   # expect ${float_sha}"
    echo "git -C ${clone_path} ls-remote --tags origin '${floating}' '${release}' '${release}^{}'"
    echo "git -C ${clone_path} -c push.followTags=false push --force-with-lease=refs/tags/${floating}:${float_sha} origin ${rel_sha}:refs/tags/${floating}"
    echo "git -C ${clone_path} ls-remote --tags origin '${floating}'   # expect ${rel_sha}"
    echo '```'
    echo
    echo "- \`fetch --force --tags\` updates a moved tag. A plain fetch keeps a stale local tag."
    echo "- \`-c push.followTags=false\` stops git from also pushing every annotated tag on that commit."
    echo "- \`--force-with-lease\` with the current SHA rejects the push if the tag moved after this issue was written."
    echo "- The explicit refspec pushes one full commit SHA to one tag ref, never a branch with the same name."
    echo
    echo "If the push is rejected, stop. Never add \`--force\`. Find out who moved the tag first."
  fi
  echo
  echo "## What happens next"
  echo
  echo "This issue closes by itself on the next run after the tag moves."
}

lagging=0
body_file="$(mktemp)"
trap 'rm -f "${body_file}"' EXIT
while IFS=$'\t' read -r -u 3 family floating prefix major canaries proof; do
  [[ -z "${family}" || "${family}" == \#* ]] && continue
  marker="<!-- release-waiting:${family} -->"
  float_sha="${tag_commit[${floating}]-}"
  if [[ -z "${float_sha}" ]]; then
    echo "::error::${family}: floating tag ${floating} not found on ${remote}"
    failed=1
    continue
  fi

  # Releases <prefix>X.Y.Z of this major only: a floating tag on another major's release counts as off release.
  release=""; rel_sha=""
  major_release_shas=""
  newest="$(for name in "${!tag_commit[@]}"; do
    [[ "${name}" == "${prefix}"* ]] || continue
    v="${name#"${prefix}"}"
    [[ "${v}" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]] || continue
    printf '%s\t%s\t%s\t%s\n' "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${name}"
  done | sort -t $'\t' -k1,1n -k2,2n -k3,3n)"
  other_release=""
  while IFS=$'\t' read -r vmaj _ _ name; do
    [[ -z "${name}" ]] && continue
    if [[ "${vmaj}" != "${major}" ]]; then
      [[ "${tag_commit[${name}]}" == "${float_sha}" ]] && other_release="${name}"
      continue
    fi
    major_release_shas+="${tag_commit[${name}]}"$'\n'
    release="${name}"; rel_sha="${tag_commit[${name}]}"
  done <<<"${newest}"
  if [[ -z "${release}" ]]; then
    echo "::error::${family}: no ${prefix}${major}.X.Y release tag found"
    failed=1
    continue
  fi

  off_release=true
  grep -qxF "${float_sha}" <<<"${major_release_shas}" && off_release=false
  state=ok
  if [[ "${float_sha}" != "${rel_sha}" ]] && ! is_ancestor "${rel_sha}" "${float_sha}"; then
    state=lag
  elif [[ "${off_release}" == true ]]; then
    state=ahead
  fi
  echo "${family}: floating ${floating}=${float_sha:0:7} newest ${release}=${rel_sha:0:7} state=${state} off_release=${off_release}"

  existing="$(find_issue "${family}")"
  if [[ "${state}" == ok ]]; then
    if [[ -n "${existing}" ]]; then
      if [[ "${dry_run}" == true ]]; then
        echo "dry run: would close #${existing}"
      else
        gh issue close "${existing}" -R "${issue_repo}" \
          --comment "Closed by the release waiting check: \`${floating}\` now points at \`${release}\` (\`${rel_sha:0:7}\`)." >/dev/null
        echo "closed #${existing}"
      fi
    fi
    continue
  fi

  lagging=$((lagging + 1))
  if [[ -n "${other_release}" ]]; then
    off_text="That is \`${other_release}\`, a release of another major."
  else
    off_text="No \`${prefix}${major}.X.Y\` release points at that commit. Callers run code that was never released."
  fi
  rel_epoch="$(release_epoch "${release}")"
  waited=$(((now - rel_epoch) / 86400))
  if [[ "${state}" == ahead ]]; then
    title="${title_prefix} ${family} ${floating} is on ${other_release:-no release}"
  else
    title="${title_prefix} ${family} ${release} -> ${floating}"
  fi
  body="$(render_body)"
  grep -qF "${marker}" <<<"${body}" || { echo "check-release-waiting.sh: body lost its marker" >&2; exit 1; }

  if [[ "${dry_run}" == true ]]; then
    if [[ -n "${existing}" ]]; then echo "dry run: would update #${existing} if changed: ${title}"; else echo "dry run: would open: ${title}"; fi
    printf '%s\n\n' "${body}"
    continue
  fi

  printf '%s\n' "${body}" >"${body_file}"
  if [[ -n "${existing}" ]]; then
    old_body="$(issue_field "${existing}" body)"
    old_title="$(issue_field "${existing}" title)"
    old_kept="$(comparable <<<"${old_body}")"
    new_kept="$(comparable <<<"${body}")"
    if [[ "${old_title}" == "${title}" && "${old_kept}" == "${new_kept}" ]]; then
      echo "unchanged #${existing}"
    else
      # Ticks carry over only within one release; a newer release starts with every box open.
      if grep -qF "<!-- release-waiting-release:${release} -->" <<<"${old_body}"; then
        keep_ticks "${old_body}" <<<"${body}" >"${body_file}"
      fi
      gh issue edit "${existing}" -R "${issue_repo}" --title "${title}" --body-file "${body_file}" >/dev/null
      echo "updated #${existing}"
      # A body edit sends no mail. A new release in the same issue is news, so comment.
      if ! grep -qF "<!-- release-waiting-release:${release} -->" <<<"${old_body}"; then
        gh issue comment "${existing}" -R "${issue_repo}" --body "A newer release is waiting: \`${release}\`. The body now shows its commands." >/dev/null
      fi
    fi
  else
    ensure_label
    url="$(gh issue create -R "${issue_repo}" --title "${title}" --body-file "${body_file}" \
      --assignee "${assignee}" --label "${label}")"
    echo "created ${url}"
    priority=4
    [[ "${off_release}" == true ]] && priority=5
    notify "Release waiting: ${family} ${release}" "${floating} is at ${float_sha:0:7}, ${release} is at ${rel_sha:0:7}." "${url}" "${priority}"
  fi
done 3<"${config}"

echo "${lagging} family(ies) waiting"
exit "${failed}"
