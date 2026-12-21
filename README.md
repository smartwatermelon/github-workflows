# github-workflows

Reusable GitHub Actions workflows.

## Bare-tag versioning (`v1`, `v2`, `v3`)

> `claude-blocking-review.yml` was retired and deleted on 2026-10-06 (follows
> [dev-env#194](https://github.com/smartwatermelon/dev-env/issues/194)). The
> required check is now `standards-check / run-standards-check`. Old tags keep
> the file at their commits; the bare `v3` tag is now used by
> `claude-assistant.yml`.

### Versioning

| Tag | Meaning |
| ----- | --------- |
| `@v3` | **Recommended for all callers.** Floating major — tracks the latest v3.x.y release, so security fixes reach you when the tag is repointed here, without a PR in your repo. |
| `@v3.1.2` | Current exact release — the GHSA-8q5r-mmjf-575q fix (`claude-code-action` v1.0.193), `persist-credentials: false`, the `github.actor` template-injection fix, and `actions/checkout` v7.0.1. Use an exact pin only if you have a specific reason to freeze; see the warning below. |
| `@v3.1.0` | Earlier v3 release — first with the in-job Dependabot skip. v3 dropped the `max_turns` input; remove it from caller workflows when bumping from v2. |
| `@v2` | Previous stable major (still supported for callers that haven't migrated; passes `--max-turns` to the agent and accepts `max_turns:` input) |
| `@v1` | **Deprecated — no longer updated.** See below. |
| `@main` | Latest (may include breaking changes) |

#### Prefer floating `@v3` over an exact pin

Exact tags like `@v3.1.0` are immutable. A caller pinned to one **silently
opts out of every fix published afterwards**, including security fixes, until
someone opens a PR in that repo.

This is not hypothetical. GHSA-8q5r-mmjf-575q (RCE and secret exfiltration via
`claude-code-action` < 1.0.74) was remediated here by bumping the action and
repointing the floating tags. **19 repos never received it**, because they
pinned `@v3.1.0` — a tag cut before the fix existed. They kept resolving to the
vulnerable action while looking perfectly conformant in their own workflow
files. Earlier guidance in this table recommended exactly that pin, which is
how it happened.

Floating `@v3` inverts this: one tag repoint here reaches every caller.

The trade-off is real — a bad release also reaches everyone at once. What
bounds it: this repo is branch-protected with a required standards check, the
reusable workflows SHA-pin every third-party action they use, `dependabot.yml`
surfaces those bumps as reviewable PRs, and floating-tag moves are manual and
human-authorized. There is no automation that repoints a floating tag.

Pin an exact version only when you have a specific reason to freeze, and treat
it as a decision to opt out of automatic security updates — so audit it
yourself.

**Auditing note:** a caller's ref cannot be checked by pattern-matching. Both
failure modes seen in this fleet looked correct in the consumer file — a raw
commit SHA annotated `# v3`, and an exact `@v3.1.0` serving months-old content.
Resolve the ref to the action version it actually delivers:

```console
$ gh api "repos/smartwatermelon/github-workflows/contents/.github/workflows/claude-assistant.yml?ref=<REF>" \
    --jq '.content' | base64 -d | grep -oE 'claude-code-action@[a-f0-9]{8}'
```

### `zizmor.yml` — required alongside the caller stubs

If you run `zizmor` (e.g. as a pre-commit hook), copy [`zizmor.yml`](./zizmor.yml)
from this repo to your repo root when you adopt the caller stubs.

Without it, zizmor's blanket hash-pin policy reports roughly **9 high findings
against a byte-identical standard stub** — the tag refs and the required
`permissions:` blocks — and the only workaround is `SKIP=zizmor` on every
commit that touches a workflow.

**That workaround is the hazard the config exists to remove.** Routinely
skipping the security linter is what let `anthropics/claude-code-action` sit at
v1.0.70 for 123 releases while carrying GHSA-8q5r-mmjf-575q. A linter people
bypass by habit protects nothing.

The config encodes two documented policy decisions and nothing else:

| Rule | Treatment | Why |
| --- | --- | --- |
| `unpinned-uses` | `ref-pin` for `smartwatermelon/github-workflows/*`, strict `hash-pin` for everything else | Reflects the two-class policy above. Third-party findings stay visible. |
| `excessive-permissions` | ignored for the three standard caller filenames | Those blocks are required by the reusable workflows; removing them causes `startup_failure`, not a narrower blast radius. |

The `excessive-permissions` ignore list matches on **caller filename**, not on
which reusable workflow the caller invokes. Use the standard names:

| Caller filename | Calls |
| --- | --- |
| `dependabot-auto-merge.yml` | `dependabot-auto-merge.yml` |
| `standards-check.yml` | `standards-check.yml` |

Name a caller anything else and zizmor reports `excessive-permissions` against
it with no indication why. Either rename it to the standard filename or add
your local name to the `ignore:` list in your copy of `zizmor.yml`.

It is deliberately **not** a blanket mute. On a representative consumer it takes
findings from 9 high to 2 — and the 2 that survive are genuine third-party
actions pinned to floating majors in that repo's own workflows, which is a real
gap worth fixing rather than policy. A repo's own workflows are still audited
normally.

#### The `v1` line is deprecated

**Tags in this repo are repo-wide, not per-file.** A git tag labels a commit,
so every tag contains *every* reusable workflow present at that commit — `@v3.1.2` and `@v1.2.6`
are byte-identical if they point at the same commit. The version "lines" are
independent release tracks, not versions of separate products.

`v1` was originally the track for `claude-assistant.yml`, with `v2`/`v3`
tracked the since-retired `claude-blocking-review.yml`. That split no longer reflects reality:
**every caller in the fleet references the assistant via the `v3` line**, and
as of 2026-08-17 no repo references `v1` at all.

Maintaining two labels for one codebase costs a release step and invites the
mistake of cutting one and not the other. So:

- **`v1` is frozen** at `v1.2.6` and will not be updated further.
- **Point every caller at the `v3` line**, including `claude-assistant.yml`
  callers. The floating `@v3` tag is the recommended ref for assistant
  callers — see "Prefer floating `@v3` over an
  exact pin" above; that guidance is not scoped to one workflow.
- If you are still on `@v1` or `@v1.2.x`, move to `@v3`. There is no
  interface change — the files are identical at equivalent commits.

Note `dependabot-auto-merge` uses a **prefixed** namespace
(`dependabot-auto-merge-v1`, etc.) precisely to avoid this problem. That is
the pattern to follow if a fourth workflow is ever added here; a new workflow
cannot safely start its own bare `v1` while one already exists.

---

## `dependabot-auto-merge`

Reusable workflow: merges every Dependabot PR, patch, minor, major or
grouped, once **every** check on the PR head has finished green. No human
approves Dependabot updates (smartwatermelon/dev-env#229, decided
2026-10-25). The risk of a compromised upstream release is accepted; the
gate covers the other risk, a bump that breaks the build.

### The gate (v3)

- The job waits until **every** check on the PR head SHA has finished,
  required or not, except this workflow's own. Any failed or cancelled
  check blocks the merge. SKIPPED and NEUTRAL do not block. "Required"
  is not enough: most fleet repos require only `standards-check`, and a
  red `build` that is not required would otherwise merge.
- It then merges directly with `--match-head-commit`, not `--auto`, so a
  later Dependabot rebase cannot inherit an armed auto-merge.
- Sometimes another merge changes the base branch first ("Base branch
  was modified"). The merge then tries again: 3 attempts in all, 30
  seconds apart. Each attempt keeps `--match-head-commit`. Any other
  merge error stops at once (#248).
- Before each attempt the merge step reads the PR again. The PR must be
  open, not a draft, opened by `dependabot[bot]`, on the same head and
  the same base. Every required check in the base branch's rulesets
  must show pass (or skipped) on that head.
- A ruleset can require a code-owner review, which the App cannot give.
  The PR is then blocked. Then `gh pr merge` refuses unless it gets the
  admin flag. The flag sends nothing extra to GitHub. It only skips the
  client's own refusal. GitHub merges only if the App is a bypass actor
  on that ruleset. The bypass mode "For pull requests only" is enough.
- A bypass skips every rule in that ruleset. So the step uses the admin
  flag only when each rule on the base branch is in this list:
  - `creation`
  - `deletion`
  - `non_fast_forward`
  - `pull_request`
  - `required_linear_history`
  - `required_status_checks`
- The step checks the required checks itself. The review rule is the one
  the bypass is for. A squash merge always meets the other four rules.
  Any other rule labels the PR `merge-failed` instead. Examples are a
  merge queue, required deployments, or code scanning.
- The step also checks each parameter of those rules. A parameter it
  does not know labels the PR `merge-failed`. The known parameters are
  handled as follows:
  - Code-owner review, last-push approval and stale-review dismissal:
    the App approved this head, and the step checks the head again. If
    the approval failed, there is no bypass merge.
  - Required approvals: one is accepted. More than one refuses.
  - Allowed merge methods: the list must include squash.
  - Required reviewer teams: any team refuses.
  - Resolved review threads: the step counts open threads. Any open
    thread refuses.
  - Dismissal restriction: it controls who can dismiss reviews, so it
    has no effect on the merge.
  - Extra approval for unattributed changes: it applies only to Copilot
    pull requests, so it has no effect on Dependabot.
  - A required check pinned to an app: a check run of that name from
    that app must have passed on the head.
  - Branch must be up to date: the head must not be behind the base.
    A PR that GitHub marks behind gets no admin flag. Then `gh`
    refuses it.
  - Skip on branch creation: it has no effect on a merge.
- The same rule check runs when GitHub has not computed the merge state
  yet. In that case `gh` sends the merge without asking. GitHub can then
  apply a bypass, as cli/cli#14930 reports.
- Classic branch protection is not a ruleset. A ruleset bypass does not
  skip it.
- When the merge fails, the warning shows the PR's `mergeStateStatus`,
  its `reviewDecision` and the error from `gh`.
- Since v3.1 the merge runs as the `dependabot-merge-swm` GitHub App. A
  merge made with `GITHUB_TOKEN` starts no `push` workflows, so nothing
  checked `main` after a gate merge (smartwatermelon/dev-env#229). The
  merge token is minted fresh after the gate passes. It covers only the
  current repository.
- Since v3.3.3 the App also approves the PR. A ruleset that requires a
  review rejects an approval from `GITHUB_TOKEN`. With no App token the
  approval still uses `GITHUB_TOKEN`, but the merge does not run. The PR
  is then labeled `dependabot-blocked:merge-failed`. The merge never
  falls back to `GITHUB_TOKEN`. Credentials:
  `docs/runbooks/dependabot-merge-app.md` in `smartwatermelon/dev-env`.
- Since v3.2 the wait reads checks with a second, read-only App token
  (`checks`, `statuses`, `pull-requests` and `contents`: read, this
  repository only). `GITHUB_TOKEN` has no `checks` permission, so on a
  private repo it read a blank check list and every PR was labeled
  `cannot-evaluate`. **The App is now required for every caller, public
  or private.** Without it the PR is labeled
  `dependabot-blocked:merge-failed` before the wait starts.
- It waits up to 55 minutes, settle included, so the wait ends inside the
  read token's 1-hour life. When the head moves, it stops and the run for
  the new head decides. The run must see its own check run in the list.
  If it does not, the App token cannot read checks. The PR is then
  blocked, not passed as "all green".
- The major/minor/group classification is logged, never used to decide.

### Event mode (v3.4, opt in)

The wait above holds a runner for up to 55 minutes. On private
nightowlstudiollc repos those are paid hosted minutes. On the two-slot
MIMOLETTE pool, two such waits would hold both slots while the PRs' own CI
waits for a slot: a deadlock. In event mode no runner waits for checks
(smartwatermelon/dev-env#352).

A caller that does not pass `mode: event` keeps the wait above, on
`ubuntu-latest`, as before.

How it works:

1. **Policy run** (`pull_request_target`). The same policy checks as
   above. A blocked PR is labeled as before. Then the merge App writes the
   result on the PR head SHA as the commit status `dependabot-gate/policy`.
   A pass is `success` and a block is `failure`. Then the `evaluate` job
   looks at the checks once.
2. **Event run** (`workflow_run`, `types: [completed]`, for the caller's
   CI workflows). Only the `evaluate` job runs. It reads the PR from the
   API, not from the event. It goes on only when:
   - `dependabot[bot]` opened the PR;
   - the PR is open, into this repository;
   - its head is still the event's SHA;
   - the newest `dependabot-gate/policy` status on that SHA by the merge
     App is `success`.

   If any of these fails, it exits quietly.
3. **One look at the checks.** A check still running: exit quietly, a later
   event decides. A failed check: the same labels as above. Every check
   finished: the same 120-second settle and two identical reads as above.
   Then the same merge step runs as the App, with `--match-head-commit`.
4. **One at a time.** `concurrency` is per head SHA, and a running
   evaluation is never cancelled. GitHub keeps one waiting job per group
   and cancels an older waiting one, so extra events show as cancelled
   `evaluate` jobs. The newest one still runs. A second event for a merged
   PR finds it closed and exits. The key is the SHA, not the PR number, so
   a late event for an old head cannot replace the new head's evaluation.

Differences from the wait:

- With no deadline, there is no `timeout` label. A PR whose last check
  never finishes stays unlabeled. The Dependabot digest still lists it.
- `no-checks` and `no-sanity-check` are labeled as soon as every check has
  finished and two reads agree.
- With no other check at all, the run waits: it never labels `no-checks`.
- The policy status shows in the PR's checks. The gate ignores it when it
  counts checks. A blocked policy shows it red.
- Poll-mode callers see one more check, a skipped `evaluate` job.

**Fail closed.** An event run never merges a PR with a `dependabot-blocked`
label, even with a `success` policy status. A policy pass removes old
blocked labels first. To re-evaluate a blocked head, re-run the policy run.
Removing the label also works: the next event looks again.

In poll mode a removed label changes nothing. A blocked head is decided
again only by a re-run or a new head. Re-running the gate works the same
way in both modes.

A failed status write can leave an older `success` on a blocked head.
That policy run then labels the PR and fails red. The label alone stops
the merge.

**The trust anchor is the App-written status.** The event run trusts only
a `success` status on the exact head SHA. Its author must be the merge App:
`<app-slug>[bot]`, type `Bot`. The slug comes from the token step. The
statuses API records who wrote each status. Anyone with `statuses: write`
can add a status with the same context. Only a token minted from the App's
key has the App as author. A Dependabot PR's own CI gets no Actions
secrets, so its code cannot mint that token. Never store the two App
secrets as Dependabot secrets: that would give the PR's CI the key. A new commit on the PR has a
new SHA and no status, so it waits for its own policy run.

**Prerequisite.** The `dependabot-merge-swm` App needs **Commit statuses:
Read and write** (it has Read-only today). Both organizations must accept
the update. Without it, the policy run cannot write the status and labels
the PR `dependabot-blocked:merge-failed`.

**Runner.** `runner` sets `runs-on` for both event-mode jobs. It is
ignored in poll mode. Decision D8: a repository where any account other
than the owner can push never targets a MIMOLETTE pool. smartwatermelon
repos and client sites keep the default `ubuntu-latest`. Private
nightowlstudiollc callers pass `${{ vars.NOS_RUNNER || 'ubuntu-latest' }}`.

The caller adds the `workflow_run` trigger, the `mode` and the `runner`.
List every workflow that runs on pull requests by its `name:`. If an
unlisted workflow finishes last, no event comes after it. Both triggers
must be in the one caller file: the gate ignores checks from its own
workflow name.

```yaml
name: Dependabot Auto-Merge

on: # zizmor: ignore[dangerous-triggers] required to run from base branch; no PR code executed here
  pull_request_target:
    types: [opened, synchronize, reopened]
  workflow_run:
    # Every workflow that runs on pull requests, by its name: line.
    workflows: [CI, Standards Check]
    types: [completed]

permissions:
  contents: write
  pull-requests: write

jobs:
  dependabot-auto-merge:
    uses: smartwatermelon/github-workflows/.github/workflows/dependabot-auto-merge.yml@dependabot-auto-merge/v3.4.0
    with:
      sanity_checks: 'tests'
      mode: event
      # Private nightowlstudiollc repos only (D8); everyone else leaves this out.
      runner: ${{ vars.NOS_RUNNER || 'ubuntu-latest' }}
    secrets: # these two by name; never `secrets: inherit`
      MERGE_APP_CLIENT_ID: ${{ secrets.MERGE_APP_CLIENT_ID }}
      MERGE_APP_PRIVATE_KEY: ${{ secrets.MERGE_APP_PRIVATE_KEY }}
```

zizmor reports `workflow_run` as `dangerous-triggers`. That trigger lives
in the caller, never in this file. The example's existing ignore comment
covers the `on:` key. Whether that suppression is acceptable for
`workflow_run` is the owner's decision for each caller.

Every CI run in the repository, `main` included, now starts a caller run.
Its jobs are skipped unless the CI run's branch starts with `dependabot`.
A skipped job takes no runner. These runs belong to the default branch's
head commit, so skipped and cancelled gate jobs appear there.

Not yet covered: a commit status that arrives after the last workflow
(Netlify deploy previews). The `status` event can carry it. That is a
follow-up.

**Rollout.**

1. Cut `dependabot-auto-merge/v3.4.0`.
2. Grant the App Commit statuses: Read and write, accepted on both
   organizations.
3. Canary `nightowlstudiollc/reliquarist`, pinned to the exact tag, with
   `mode: event` and the `NOS_RUNNER` runner.
4. Then the self caller in this repo (`mode: event`, default runner). The
   zizmor finding for its `workflow_run` trigger needs the owner's
   decision first.
5. Then `nightowlstudiollc/kebab-tax`.
6. Move the floating `v3` only after both canaries pass. Event mode stays
   opt in, so moving `v3` changes no poll-mode caller.

**What the canary must prove live** (tests cannot):

- A gate merge starts a `push` run on `main`.
- Several CI workflows completing for one PR give one merge and no wrong
  label.
- A superseded head never merges: push to a Dependabot PR while its CI
  runs.
- The App-written status is accepted and its author matches
  `<app-slug>[bot]`.
- The run sees the PR's checks from a MIMOLETTE runner.
- On a Netlify repo, a late deploy-preview status still blocks the merge
  until it passes. Without the `status` path, such a PR may wait for the
  next event.

### Downgrades never merge (v3.2)

On 2026-11-02 Dependabot opened downgrade PRs fleet-wide. It read the
tag `dependabot-auto-merge-v2.1.0` as newer than
`dependabot-auto-merge-v3.1.0`. The v3.1 gate sent them to the merge
path. Since v3.2, two independent checks run before the wait. Either one labels the
PR `dependabot-blocked:downgrade`:

1. **Metadata.** Every entry of fetch-metadata's
   `updated-dependencies-json` is checked, so a group is covered in full.
   A leading `v` is ignored. It blocks when:
   - the new version is lower;
   - the text before the first digit differs
     (`dependabot-auto-merge-v3.1.0` to `2.1.0`, or `v3` to
     `dependabot-auto-merge-v3`);
   - the versions are equal;
   - a release goes to a prerelease of the same base (`1.2.0` to
     `1.2.0-rc1`);
   - either version is missing or is not a version, such as a commit SHA.

   This fails closed, with one exception. When a parent upgrade makes a
   package unused, Dependabot removes it. The removed package has no
   versions, and the PR body has the line "Removes `x`". That package
   passes; its parent is still checked as above. A single missing version
   still blocks.
2. **Diff.** The changed lines come from the pull request files API. No
   PR code is checked out or run. Any changed `uses:` line that names
   `smartwatermelon/github-workflows` blocks, because first-party pins
   move by hand only (smartwatermelon/dev-env#229). Since v3.3 the label
   names the direction. It's judged from the refs, never from a comment:
   - `first-party-pin`: every pin goes up.
   - `downgrade`: a pin goes down or changes tag family.
   - `cannot-evaluate`: a line has no partner, or no comparable version,
     such as a SHA.

   For a third-party `uses: owner/repo@ref # vX.Y.Z` line pair, a lower
   version comment blocks. With no comment, a lower ref blocks. A YAML
   file with no readable patch labels `cannot-evaluate`, and so does an
   unreadable file list.

Each decision is logged as a `::notice::` naming the dependency and both
versions.

### Sanity checks (required)

A green lint check proves nothing about whether the code still works.
Each caller names its sanity checks in `sanity_checks`: the checks that
build or run the code, such as `tests` or `build`. The gate merges only
when every named check ran and passed. A matrix job such as
`test (3.12)` matches the entry `test`. With no entry, nothing merges and
the PR is labeled `dependabot-blocked:no-sanity-check`.

A repo with no code to build (`.github`, `repo-template`) names
`standards-check / run-standards-check`, as a documented exception
(smartwatermelon/dev-env#229).

### Blocked PRs are labeled

When the gate does not merge a PR, it adds `dependabot-blocked` and one
reason label. It also removes any reason label left by an earlier run. Nothing
fails red (#87). The Dependabot digest in `smartwatermelon/dev-env` reads
these labels.

| Label | Meaning |
| --- | --- |
| `dependabot-blocked:red-check` | A check failed on this PR and is not failing on the base branch. |
| `dependabot-blocked:main-red` | Every failing check also fails on the base branch head. Fix `main`; the PR is probably fine. |
| `dependabot-blocked:timeout` | Checks were still running after 55 minutes. Poll mode only. |
| `dependabot-blocked:no-sanity-check` | The caller names no `sanity_checks`, or a named check never ran or never passed. |
| `dependabot-blocked:no-checks` | No other check ran, or every other check was skipped. Add a required check such as `standards-check`. |
| `dependabot-blocked:cannot-evaluate` | Something can't be read: empty `dependency-names` or `updated-dependencies-json`, or the PR head, check list or diff. Also a first-party pin change with no clear direction, or a run that can't see its own check run. |
| `dependabot-blocked:merge-failed` | No App token for the check reads, the policy status (event mode) or the merge. Or the gate passed and the merge did not happen. The re-read before the merge can refuse the PR. It checks the author, state, draft flag, head and base. It also checks the required checks and the rule types. Or `gh pr merge` failed. Or the base branch kept changing on every attempt. The warning names the cause, the merge state and the review decision. |
| `dependabot-blocked:downgrade` | A dependency goes down, changes tag family, or has no comparable version. Or the diff moves a `smartwatermelon/github-workflows` pin down or to another tag family. Since v3.2. |
| `dependabot-blocked:first-party-pin` | The diff moves a `smartwatermelon/github-workflows` pin up. First-party pins move by hand. Since v3.3. |

A PR that later merges has its `dependabot-blocked` labels removed first.
Creating and adding labels needs only `pull-requests: write`, which the
caller already grants.

### Cooldown

Keep a short Dependabot `cooldown` (1 to 3 days) on version updates. It
is the main guard against a compromised release. Such a release is
usually pulled within hours to days. **Security updates ignore `cooldown`**, so a
security fix still merges on day 0 once all checks are green.
`semver-major-days` works only for ecosystems that support SemVer (npm,
pip, uv, and others); `github-actions` honors only `default-days`.

### Removed inputs

`trusted_namespaces` and `allow_major` are ignored since v3. The run
prints a notice when a caller passes them. They are still declared so v2
callers do not fail with "unexpected input". They are removed in v4.

### Setup

`.github/workflows/dependabot-auto-merge.yml` in your repo:

```yaml
name: Dependabot Auto-Merge

on: # zizmor: ignore[dangerous-triggers] required to run from base branch; no PR code executed here
  # This suppression is only valid as long as this caller stays a thin
  # delegate: no actions/checkout, no execution of PR-controlled code.
  # See "Security invariant: no actions/checkout" below for the full
  # justification. If you add checkout or run PR content in this file,
  # remove this suppression — it would then be hiding a real risk.
  pull_request_target:
    types: [opened, synchronize, reopened]

permissions:
  contents: write
  pull-requests: write

jobs:
  # This caller stub is intentionally a thin delegate, not a full
  # implementation. The all-checks gate, the blocked labels, and the
  # actor-spoofing guard all live in the canonical workflow (smartwatermelon/github-workflows,
  # this file) rather than here — a local diff that only shows this
  # stub shrinking will not show that logic; it moved, not disappeared.
  # See smartwatermelon/dev-env#20 for why: copy-pasting this workflow
  # into every consuming repo meant fixing a bug meant editing N repos,
  # not one. The tag pin below (not a SHA) is deliberate: reusable
  # workflows here use a repo-wide semver tag convention (see
  # "Versioning" below), not per-action SHA pinning.
  dependabot-auto-merge:
    uses: smartwatermelon/github-workflows/.github/workflows/dependabot-auto-merge.yml@dependabot-auto-merge/v3
    with:
      sanity_checks: 'tests' # checks that build or run the code; see "Sanity checks"
    secrets: # these two by name; never `secrets: inherit`
      MERGE_APP_CLIENT_ID: ${{ secrets.MERGE_APP_CLIENT_ID }}
      MERGE_APP_PRIVATE_KEY: ${{ secrets.MERGE_APP_PRIVATE_KEY }}
```

The two secrets are organization secrets with selected visibility. Add a
new caller repository to both secrets and to the App's installation.

Also add `can_approve_pull_request_reviews: true` to the repo's Actions
workflow permissions (Settings → Actions → General → Workflow
permissions). The fleet-wide fix is in this repo's `README.md`/issue #87
history. Without it, `gh pr review --approve` fails, and the workflow
prints a visible `::warning::`. If branch protection requires an
approval, the merge then fails and the PR is labeled
`dependabot-blocked:merge-failed`.

**Do NOT add `secrets: inherit` to the caller.** This workflow takes
exactly two secrets, `MERGE_APP_CLIENT_ID` and `MERGE_APP_PRIVATE_KEY`,
passed by name. One shared workflow for 26+ callers makes
`secrets: inherit` a tempting one-line "fix" for an auth-shaped failure.
That line would hand every repo secret to a job that runs on
externally-authored PR content under `pull_request_target`. That
includes `CLAUDE_CODE_OAUTH_TOKEN`, deploy keys and anything else the
repo holds. The no-checkout property (see below) does not prevent this.
It only means a leak would not arrive with an obvious code-execution
vector. If `gh pr review` or `gh pr merge` fails for a reason unrelated
to `can_approve_pull_request_reviews`, debug the actual cause. Do not
reach for `secrets: inherit`.

### Security invariant: no `actions/checkout`

This workflow uses `pull_request_target`, which runs with base-branch
secrets available. That trigger is implicated in several real
supply-chain incidents (Ultralytics, nx, tj-actions) when combined with a
checkout of PR-controlled code. This workflow is safe today because it
never executes PR code. Its only actions are API calls. Two are
actions: `dependabot/fetch-metadata` and `actions/create-github-app-token`.
The rest are `gh` commands: `pr review`, `pr merge`, `pr edit` and
`label create`. Since v3.2 it also reads the PR file list and check runs
with `gh api`. **`actions/checkout` must never be added
to this file.** The guardrail below enforces this (closes #64):

- `self-review.yml`'s `guard-no-checkout` job greps this repo's own
  copy of `dependabot-auto-merge.yml`, and its caller
  `self-dependabot-auto-merge.yml`, and fails the PR if
  `actions/checkout` appears.

This repo auto-merges its own Dependabot PRs through
`self-dependabot-auto-merge.yml`. It pins a released tag rather than a
local path, so an unreleased change to the reusable workflow never
decides merges here. It is also one of the two canaries; see "Canaries".

### Versioning

Tagged `dependabot-auto-merge/vX.Y.Z` since v3.3.0: the workflow name, a
slash, then a plain semver tag. Git tags are repo-scoped, not per-file. A
bare `v1` on this repo already exists, so this workflow can't "start its
own v1". The name prefix keeps the namespaces apart.

**Never cut a `dependabot-auto-merge-vX.Y.Z` tag again** (the old form,
with a dash). Dependabot can't read a version from it. With no version on
the pin, its cooldown walk ignores the pin. It then proposes the newest tag
outside the cooldown, even an older one. That is how the
`dependabot-auto-merge-v3.1.0` -> `2.1.0` PRs appeared on 2026-11-02.
Dependabot reads `dependabot-auto-merge/v3.3.0` as version 3.3.0 and never
proposes a lower one. A scratch repo measured both, with the old form as
the control (smartwatermelon/dev-env#229). The old tags stay, because
callers still pin them. Nothing new is cut in that form.

**This rule covers every workflow in this repo.** Cut each new exact tag
as `<workflow>/vX.Y.Z`. Never cut a new dash-form exact tag
(`<workflow>-vX.Y.Z`) for any workflow. The floating tags of
`standards-check`, `semgrep-scan`, `netlify-site-checks` and `auto-tag`
are still dash-form, such as `standards-check-v1`. They are current, and
callers keep using them for now. Their sections below give the details.
[Issue #256](https://github.com/smartwatermelon/github-workflows/issues/256)
tracks the move to slash-form floating tags.

Next release: `dependabot-auto-merge/v3.4.0` (not cut yet) adds event
mode, opt in. See "Event mode". Callers that pass nothing new keep the
55-minute wait.

The next release also merges a PR that a code-owner review blocks. The
App merges through its ruleset bypass with `--admin`. It first checks
the PR and its required checks again. See "The gate (v3)". Where the App
is not a bypass actor, a blocked PR is still labeled `merge-failed`:
GitHub refuses the merge instead of `gh`.

Newer releases: Tag `dependabot-auto-merge/v3.3.4` retries a merge that
lost a base-branch race. Two Dependabot PRs can pass the gate together.
The second merge then failed with "Base branch was modified". The PR
stayed labeled `merge-failed`. The merge step now makes up to 3 attempts,
30 seconds apart. It retries only that error. Every attempt keeps
`--match-head-commit`. This release also carries the
`actions/create-github-app-token` 3.4.0 bump. Tag
`dependabot-auto-merge/v3.3.3` approves the PR as the
`dependabot-merge-swm` App. A ruleset that requires one approval accepts
that approval. Before, the approval came from `GITHUB_TOKEN`. Such a
ruleset rejects it.

Releases: `dependabot-auto-merge/v3.3.2` needs a readable diff only for
files that can hold a `uses:` pin: workflows and `action.yml`. The API
gives no diff for a large change, and v3.3.1 blocked a 1,610-line
`pnpm-lock.yaml` change as `cannot-evaluate`.
`dependabot-auto-merge/v3.3.1` adds `actions: read` to the
read token. `gh pr checks` reads each check's workflow run. On a private
repo that needs the Actions permission. Without it, v3.3.0 labeled every
private-repo PR `cannot-evaluate`. The App needs Actions: Read-only.
`dependabot-auto-merge/v3.3.0` is the first tag in the new form.
It labels a first-party pin change by its direction: `first-party-pin`,
`downgrade` or `cannot-evaluate`. `dependabot-auto-merge-v3.2.0` added the
downgrade block and reads checks as the App. See "Downgrades never merge"
and "The gate". `dependabot-auto-merge-v3.1.0` moved the merge to the App.

### Rollout discipline

New tags of this workflow, and behavior-changing bumps, go first to 2-3
low-traffic pilot repos. Each pilot pins the specific new tag, not a
floating major. Let at least one real Dependabot PR flow through each
pilot. Confirm the expected merge or label before moving callers to the
new tag. This workflow approves and merges PRs unattended, with no
fallback reviewer behind it. A bug here ships to every repo pinned to
the affected tag at once. So it gets the same pilot-then-fleet
discipline as the org-level rollout work.

The two standing canaries pin an exact release tag. Every other caller
pins the floating `@dependabot-auto-merge/v3`.

- `smartwatermelon/github-workflows` (public), through
  `self-dependabot-auto-merge.yml`.
- `nightowlstudiollc/reliquarist` (private). A public canary cannot catch
  a private-only failure, and v3.3.0 broke only private repos.

Release order:

1. Cut the exact tag, such as `dependabot-auto-merge/v3.3.2`.
2. Pin both canaries to it.
3. On each canary, wait for one Dependabot PR that the gate merges, and
   for the `push` run on `main` for that merge commit.
4. Only then move the floating `v3` tag to the same commit.

v3.3.1 skipped this order: `v3` moved before any canary ran it.

### Release waiting alerts

`release-waiting.yml` compares each floating tag with the newest exact
release of its major, for every family in `release-waiting/families.tsv`.
It runs when a `<workflow>/vX.Y.Z` tag is pushed, once a day, and by hand.
When a release waits, it opens one issue for that family, assigned to
twistedmelonman and labeled `release-waiting`. The title starts with
`ACTION: release waiting:`. The issue lists the canary pins, the proof
steps, and the exact commands to move the tag. It also sends one ntfy push
when the issue opens, if the `NTFY_TOPIC` secret is set. A floating tag on
a commit that no release tag points at gets a warning in the issue. The
next run after the tag moves closes the issue. The workflow never moves a
tag. `bash release-waiting/check-release-waiting.sh --dry-run` shows what
it would do.

---

## `standards-check.yml`

Reusable, deterministic, secret-free standards check. Per
[dev-env#60](https://github.com/smartwatermelon/dev-env/issues/60) and
[github-workflows#154](https://github.com/smartwatermelon/github-workflows/issues/154),
decided 2026-09-08, this check replaced the retired `claude-blocking-review.yml` as the
fleet's required check, with no judgment reviewer kept in CI. Rollout (W2)
and retirement of the old required check (W3) follow as separate phases; see
[`smartwatermelon/dev-env` `docs/superpowers/plans/2026-09-08-w1-standards-check.md`](https://github.com/smartwatermelon/dev-env/blob/main/docs/superpowers/plans/2026-09-08-w1-standards-check.md)
for the full plan.

It installs pinned linters and runs `standards/run-standards.sh` from this
repo, checked out at the SHA of the workflow file itself (`job.workflow_sha`),
so the script, the configs, and the running workflow always agree.

### Setup

`.github/workflows/standards-check.yml` in your repo:

```yaml
name: Standards Check
on:
  pull_request:
    types: [opened, synchronize, ready_for_review, reopened]
permissions:
  contents: read
jobs:
  standards-check:
    uses: smartwatermelon/github-workflows/.github/workflows/standards-check.yml@standards-check-v1
```

The canonical copy is `standards/caller-stub.yml`;
`bulk-install-standards-check.sh` installs it fleet-wide.

Name the caller job `standards-check`; the required check is then
`standards-check / run-standards-check` (caller job `standards-check`, inner
job `run-standards-check`). With reusable workflows, GitHub reports the
**inner job** as the status check, so the check name follows the caller job
name regardless of which repo you're in.

### Inputs

| Input | Type | Default | Description |
| ----- | ---- | ------- | ----------- |
| `shellcheck` | boolean | `true` | Run `shellcheck -S info` over shell files |
| `yamllint` | boolean | `true` | Run yamllint over YAML files |
| `actionlint` | boolean | `true` | Run actionlint over `.github/workflows` |
| `zizmor` | boolean | `true` | Run zizmor over `.github/workflows` |
| `markdownlint` | boolean | `true` | Run markdownlint-cli2 over Markdown files |
| `node_floor_check` | boolean | `true` | Fail on Node.js pins below `node_floor` |
| `node_floor` | string | `"22"` | Lowest supported Node.js major |
| `dependabot_cooldown_check` | boolean | `true` | Fail when a `.github/dependabot.yml` entry has no cooldown, or a cooldown day count under 3 |
| `dependabot_drift_check` | boolean | `true` | Warn when a Dependabot entry is not daily, has a cooldown other than 3 days, or (github-actions) lacks the `smartwatermelon/github-workflows*` ignore |
| `release_age_check` | boolean | `true` | Fail when a set npm, pnpm or bun release age is under 3 days |
| `runner` | string | `"ubuntu-latest"` | Runner label for the job |

nightowlstudiollc private repos pass
`runner: ${{ vars.NOS_RUNNER || 'ubuntu-latest' }}` to run the check on the
MIMOLETTE runner, which is arm64. The workflow picks each linter download and
checksum from `RUNNER_ARCH` (X64 or ARM64), not from this input, so a
failover to `ubuntu-latest` keeps working. Leave the input out everywhere
else.

The cooldown check exists because both other cooldown rules are off. zizmor's
`dependabot-cooldown` and Semgrep's `dependabot-missing-cooldown` want 7 days.
The fleet uses 3 (smartwatermelon/dev-env, 2026-11-02). Without this check, an
entry with no cooldown at all would pass.

The drift check only warns and never fails the job. It compares each
`updates` entry with the settings in smartwatermelon/repo-template. Those are
hardcoded in `standards/check-dependabot-drift.sh`. Update them there when the
template changes. Each warning names the entry, field, value found and value
expected. It warns on a cooldown above 3 days too; the cooldown check above
still fails only below 3.

The release-age check reads `min-release-age` in `.npmrc`. It also reads
`minimumReleaseAge` in `pnpm-workspace.yaml` and `bunfig.toml`. Semgrep's
7-day rules for these are off. A repo that sets no release age passes. A
release age also delays security fixes (smartwatermelon/dev-env, 2026-11-04).

### Config precedence

Per linter, a config at the caller repo's root wins. Otherwise the canonical
file from **this** repo is used — `standards/markdownlint.json`,
`standards/yamllint.yml`, or root `zizmor.yml` — fetched at
`job.workflow_sha` (the SHA of the called workflow file), so the configs
always match the workflow version that's running. A dedicated step resolves
that SHA and fails loudly if it is empty, rather than letting
`actions/checkout` silently fall back to the default branch and lint the
wrong commit. This makes root [`zizmor.yml`](./zizmor.yml) the fleet-wide CI
fallback policy for any consuming repo that has no `zizmor.yml` of its own —
its `dependabot-cooldown` ignore, for example, applies fleet-wide by design.

`.github/actionlint.yaml` in this repo carries a scoped ignore for
`job.workflow_sha` on `standards-check.yml`, because actionlint 1.7.12's
context schema hasn't caught up to that (documented, GitHub-populated)
property yet. Remove the ignore once actionlint recognizes it.

### Tool versions

Pinned and checksum-verified in the workflow's `env:` block:

| Tool | Version | Verification |
| ---- | ------- | ------------- |
| shellcheck | 0.11.0 | SHA-256 |
| actionlint | 1.7.12 | SHA-256 |
| zizmor | 1.30.0 | SHA-256 |
| yamllint | 1.38.0 | pinned via `pipx install` |
| markdownlint-cli2 | 0.23.2 | pinned via `npm install -g` |

Bumps are manual PRs to this repo — Dependabot does not track these
versions (they're plain strings in a workflow `env:` block, not a manifest
Dependabot understands).

### Local command

```bash
bash standards/run-standards.sh --repo <dir>
```

Runs the same checks CI runs, against a local checkout.

### Tests

```bash
bash tests/run-tests.sh
```

Requires `shellcheck`, `yamllint`, `actionlint`, `zizmor`, and
`markdownlint-cli2` (all via Homebrew), plus `jq`.

### Validation

On 2026-09-08, a throwaway PR
([#163](https://github.com/smartwatermelon/github-workflows/pull/163)) with
a real `SC2086` was pushed against the caller workflow to confirm the gate
actually fails on a known-bad case. It did:
`standards-check / run-standards-check` failed in
[run 34267112924](https://github.com/smartwatermelon/github-workflows/actions/runs/34267112924),
with shellcheck reporting the injected problem. PR #163 was then closed
without merging.

### Versioning

| Tag | Meaning |
| ----- | --------- |
| `standards-check-v1` | **Recommended for callers.** Floating major — moved manually and human-authorized, exactly like `@v3` above. |
| `standards-check/vX.Y.Z` | Exact release, in slash form since `standards-check/v1.2.0`. Pin only with a specific reason to freeze. See the "Prefer floating `@v3`" discussion above. The same trade-off applies here. |

The older exact tags `standards-check-v1.0.0` and `standards-check-v1.1.0`
stay in place. Never cut a new exact tag in the dash form. The floating
pin is still the dash form and is current. A move to a slash-form floating
tag is tracked in
[issue #256](https://github.com/smartwatermelon/github-workflows/issues/256).
That move is required before anyone removes the Dependabot ignore for this
repo.

This workflow uses its own prefixed tag namespace for the same reason
`dependabot-auto-merge` does: git tags in this repo are repo-scoped, not
per-file, so a fourth workflow starting a bare `v1` would collide with the
existing `claude-assistant` `v1` line.

---

## `netlify-site-checks.yml`

Reusable acceptance check for a Netlify site, run against the deploy Netlify
actually published
([dev-env#193](https://github.com/smartwatermelon/dev-env/issues/193)). It
replaces the hand-copied `verify-deploy-preview.yml` files in the site repos,
and adds a check of the production deploy after every merge, which nothing
ran before.

The triggering event picks the mode:

| Event | Mode | Waits for | Then checks |
| ----- | ---- | --------- | ----------- |
| `pull_request` | preview | The commit status Netlify posts on the PR head, context `netlify/<netlify-site>/deploy-preview` | its `target_url` |
| `push` | production | The Netlify API deploy with `context == "production"` and `commit_ref` equal to the pushed SHA, until `state` is `ready` | the site's `ssl_url` (primary custom domain), else `url` |

Once the deploy is ready, the workflow runs the [baseline check](#baseline-check)
against it, then the caller's check script if there is one.

Any other event fails. Both waits give up after 10 minutes. A production
deploy in `error` state fails at once and prints Netlify's `error_message`;
a timeout prints every state it saw (`not-yet-present`, `building`,
`request-failed`, ...). Production mode exists because Netlify posts no
commit status for production deploys.

The wait logic is `netlify/wait-for-preview.sh` and
`netlify/wait-for-production.sh`, checked out from this repo at
`job.workflow_sha`, as `standards-check.yml` does with its scripts. The
baseline check and the check-script selection (`netlify/baseline-check.sh`,
`netlify/select-check-script.sh`) come from the same checkout.

### Baseline check

Every caller gets `netlify/baseline-check.sh <base-url>`, run before the
caller's own script. It fails unless `GET /` returns HTTP 200 (redirects
followed; 30-second timeout, 2 retries) with a body of at least 1024 bytes
that contains a `<title>` element. It catches an empty, truncated, or
non-HTML deploy. It knows nothing about the site, so a site that can say
more about itself should still ship a check script.

A site with no check script of its own (a static site that never changes,
such as smartwatermelon/crazy-larry) gets the baseline check alone. It needs
no `check-script` input: see the default-path rule in [Setup](#setup).

### How the waits work

**Preview** is a port of the poll in nightowlstudiollc/amelia-boone's
`verify-deploy-preview.yml`. It reads the commit status rather than building
the preview URL by hand: that tells "still building" from "deploy failed",
and the checks run against the deploy Netlify published for this commit. A
`success` with no `target_url` fails rather than checking nothing.

It calls the **singular** `/commits/{sha}/status`, which keeps only the
latest status per context. The `head -1` after each `jq` is defensive and
does nothing on that endpoint. It is there because the plural
`/commits/{sha}/statuses` is one character away and returns full history:
every amelia-boone PR checked had two rows for the context. Fed that, the
script would read `success\npending`, match no branch, and poll to the
deadline on a deploy that succeeded (amelia-boone#50). Keep `head -1` if the
endpoint changes. `tests/test-wait-for-preview.sh` covers the two-row case
and refuses the plural endpoint.

**Production** reads the Netlify API with `NETLIFY_AUTH_TOKEN`. The token is
written to curl as a config on stdin (`curl -K -`) by `printf`, a bash
builtin, so it is never in any process's argv and never in a file on disk.
`-H "Authorization: Bearer $TOKEN"` would put it in argv. A failed request
counts as `request-failed` and the wait continues, so a bad token or a wrong
site name shows up in the timeout message.

API facts it relies on, checked on 2026-10-06 against the OpenAPI spec at
<https://open-api.netlify.com/swagger.json> (`site` and `deploy`
definitions) and against live responses for `ameliabooneracing`:

- `{site_id}` accepts `<name>.netlify.app` in place of the site UUID.
- A deploy has `context` (`production`, `deploy-preview`, ...), `state`,
  `commit_ref` (the full SHA), and `error_message`.
- `GET /sites/{site_id}/deploys` lists newest first (descending
  `created_at`). The script takes the first match, so a retried deploy wins
  over an earlier `error` for the same SHA.
- `site.ssl_url` is the primary custom domain over https
  (`https://ameliabooneracing.com`). `site.url` is the fallback.

### Setup

`.github/workflows/netlify-site-checks.yml` in the site repo. The canonical
copy is `netlify/caller-stub.yml`:

```yaml
name: Netlify Site Checks
on:
  pull_request:
  push:
    branches: [main]
permissions:
  contents: read
  statuses: read
jobs:
  netlify-site-checks:
    uses: smartwatermelon/github-workflows/.github/workflows/netlify-site-checks.yml@netlify-site-checks-v1
    with:
      netlify-site: ameliabooneracing
    secrets:
      NETLIFY_AUTH_TOKEN: ${{ secrets.NETLIFY_AUTH_TOKEN }}
```

- With the caller job named `netlify-site-checks`, the status check is
  `netlify-site-checks / site-check` (caller job / inner job).
- `statuses: read` is for preview mode, which reads commit statuses.
- Pass the secret by name, not with `secrets: inherit`, so the workflow gets
  only this one secret. It is handed to the wait step only on `push`.
- The check script is the site repo's own. It runs from the repo root as
  `<script> <base-url>`, after the baseline check, must be executable, and
  must exit nonzero on failure. The workflow verifies it before it starts to
  wait:
  - `check-script` left at its default (`scripts/check-deploy-preview.sh`)
    and the file absent: skipped with a `::notice::`; only the baseline
    check runs. Passing that default path explicitly behaves the same, since
    the workflow cannot tell the two apart.
  - `check-script` set to any other path and the file absent: fails at once
    (exit 2), to catch a typo.
  - The file present but not executable: fails at once (exit 2).

### Inputs

| Input | Type | Default | Description |
| ----- | ---- | ------- | ----------- |
| `netlify-site` | string | (required) | Netlify site name: the `<name>` in `<name>.netlify.app` |
| `check-script` | string | `scripts/check-deploy-preview.sh` | Path in the caller repo, invoked as `<script> <base-url>` after the baseline check. Skipped if absent at the default path; fails if absent at any other path. |
| `timeout-minutes` | number | `20` | Job timeout. The wait alone runs to 10 minutes. |

| Secret | Required | Description |
| ------ | -------- | ----------- |
| `NETLIFY_AUTH_TOKEN` | production only | Netlify personal access token. A `push` run without it fails with a message that says so. |

### Tests

`tests/test-wait-for-preview.sh` and `tests/test-wait-for-production.sh` run
the wait scripts against stub `gh` and `curl` in `tests/stub-netlify/`.
`NETLIFY_POLL_INTERVAL` and `NETLIFY_POLL_DEADLINE` (seconds) shorten the
poll for tests. `tests/test-baseline-check.sh` runs the baseline check
against a stub `curl` in `tests/stub-baseline/`, and covers the check-script
selection, including that its default matches the workflow input's.

### Versioning

| Tag | Meaning |
| ----- | --------- |
| `netlify-site-checks-v1` | Floating major for callers, moved manually and human-authorized, like `standards-check-v1`. It is still the dash form and is current. |
| `netlify-site-checks/vX.Y.Z` | Exact release, in slash form since `netlify-site-checks/v1.1.0`. |

Never cut a new exact tag in the dash form. The move to a slash-form floating
tag is tracked in
[issue #256](https://github.com/smartwatermelon/github-workflows/issues/256).

Prefixed for the same reason as `standards-check-v*`: tags in this repo are
repo-scoped, not per-file.

---

## `auto-tag.yml`

Reusable workflow that tags each push to the default branch with the next
patch version, so an install can say which version it installed
([dev-env#72](https://github.com/smartwatermelon/dev-env/issues/72)).
Callers: dotfiles, claude-config, and scripts.

### How the version is picked

1. If the pushed commit (`github.sha`) already has a `vX.Y.Z` tag, the run
   does nothing and passes. A re-run is a no-op.
2. Otherwise it takes the highest strict `vMAJOR.MINOR.PATCH` tag in the repo
   (`sort -V`, so `v1.0.10` is above `v1.0.9`) and adds 1 to PATCH.
3. The result is that or `v<floor>`, whichever is higher. With no `vX.Y.Z`
   tag at all, the result is `v<floor>`.

Only strict numeric tags count: `standards-check-v1`, `v3`, `v1.2.3-rc1`,
`1.0.0`, and `v01.0.0` are ignored. Examples with the default floor `1.0.0`:
an old `v0.0.2` gives `v1.0.0`; `v1.0.0` and `v1.0.4` give `v1.0.5`.

The tag is lightweight and is pushed as `git push origin refs/tags/vX.Y.Z`,
never `--force`. If the name already exists on the remote, the push fails and
the job goes red; no tag ever moves. The job has a concurrency group per
caller repo (`auto-tag-<owner/repo>`, never cancelled), so two quick merges
run one after the other and take different numbers. GitHub keeps only one
pending run per group: if three merges land while a run is in progress, the
middle one is dropped and its commit stays untagged. The next tag is on a
later commit that contains it.

Any event other than a push to the default branch fails the job.

The version is written to the job summary and returned as the `version`
output (empty when the commit was already tagged).

### Credentials

Both checkouts use `persist-credentials: false`, so no token is written to
`.git/config`. The push step gets `${{ github.token }}` as `GH_TOKEN` and
hands it to git through `auto-tag/git-credential-env.sh`, a credential helper
that reads it from the environment. The token is never in a file on disk or
in any process's argv. The helper and the scripts come from this repo,
checked out at `job.workflow_sha` as in `netlify-site-checks.yml`. No caller
code runs in the job.

A tag pushed with `GITHUB_TOKEN` does not start other workflows, so an
`on: push: tags` workflow in the caller does not run for these tags.

### Setup

`.github/workflows/auto-tag.yml` in the caller repo. The canonical copy is
`auto-tag/caller-stub.yml`:

```yaml
name: Auto Tag
on:
  push:
    branches: [main]
permissions: {}
jobs:
  auto-tag:
    permissions:
      contents: write # push the version tag
    uses: smartwatermelon/github-workflows/.github/workflows/auto-tag.yml@auto-tag-v1
```

`contents: write` is granted on the job, not the workflow, so zizmor's
`excessive-permissions` does not fire on the caller.

### Inputs

| Input | Type | Default | Description |
| ----- | ---- | ------- | ----------- |
| `floor` | string | `"1.0.0"` | Lowest version to tag, `MAJOR.MINOR.PATCH` with no leading `v`. Anything else fails the job. |

### Tests

`tests/test-auto-tag.sh` runs `auto-tag/next-version.sh` against throwaway
git repos, covering every rule above, and runs `auto-tag/push-tag.sh`
against a local bare remote to show that a colliding tag fails without
moving. It never touches this repo's tags.

### Versioning

| Tag | Meaning |
| ----- | --------- |
| `auto-tag-v1` | Floating major for callers, moved manually and human-authorized, like `standards-check-v1`. It is still the dash form and is current. |
| `auto-tag/vX.Y.Z` | Exact release, in slash form since `auto-tag/v1.0.0`. |

The older exact tag `auto-tag-v1.0.0` stays in place. Never cut a new exact
tag in the dash form. The move to a slash-form floating tag is tracked in
[issue #256](https://github.com/smartwatermelon/github-workflows/issues/256).

Prefixed for the same reason as `standards-check-v*`.

---

## `semgrep-scan.yml`

Reusable static-analysis check with Semgrep Community Edition
([dev-env#166](https://github.com/smartwatermelon/dev-env/issues/166)). It
stands in for CodeQL on the private `nightowlstudiollc` repos, which do not
have GitHub Code Security. The pilot caller is nightowlstudiollc/reliquarist.

Every caller makes it a required check, so Dependabot auto-merge waits for
it. On a pull request it fails only on findings that are new in that PR.

The triggering event and the secret pick the mode:

| Event | `SEMGREP_APP_TOKEN` | Runs |
| ----- | ------------------- | ---- |
| `pull_request` | absent or empty | `semgrep scan --error --config <each ruleset> --baseline-commit <PR base SHA>` |
| `push`, `workflow_dispatch` | absent or empty | `semgrep scan --error --config <each ruleset>` (whole tree) |
| any of the three | set | `semgrep ci` |

Any other event fails with exit 2, `pull_request_target` included.

`--baseline-commit` makes Semgrep report only findings that are not also
present at the PR base (`github.event.pull_request.base.sha`). The caller is
checked out with `fetch-depth: 0` so that commit is in the history. A run
whose base commit is missing fails with exit 2 instead of scanning the wrong
range. A full scan on `push` or `workflow_dispatch` fails on every finding,
old or new. Fix a repo's existing findings before you add the caller, so
its first `push` run on `main` is green.

**Token mode.** With `SEMGREP_APP_TOKEN` set, the workflow runs `semgrep ci`,
which reports to the Semgrep platform. The platform's policies then choose
the rules and the `rulesets` input is ignored. No repo uses a token today;
the secret is there so a repo can move to the platform later without a new
workflow. A PR from Dependabot or a fork gets no secrets, so it runs in scan
mode.

**No code-scanning upload.** The job has only `contents: read`: no
`security-events: write` and no SARIF upload. Code scanning on a private repo
needs the Code Security SKU this workflow exists to avoid. Findings appear in
the job log.

The mode logic is `semgrep/run-semgrep.sh`, checked out from this repo at
`job.workflow_sha`, as in `netlify-site-checks.yml`. Semgrep is installed
with pip into a venv from `semgrep/requirements.txt`, which pins one version;
Dependabot (`pip`, `/semgrep`) bumps it. `SEMGREP_SEND_METRICS=off` and
`--metrics=off` keep Semgrep from sending usage metrics. Registry rulesets
(`p/...`) need no token.

**Four rules are excluded.** Scan mode passes `--exclude-rule` for p/default's
`dependabot-missing-cooldown` and its npm, pnpm and bun `minimum-release-age`
rules. Each fails any wait under 7 days. The fleet uses 3 days for both by
decision (smartwatermelon/dev-env, 2026-11-02). The dotfiles pre-push hook
excludes the same rules, so a push sees what CI sees. `semgrep ci` has no `--exclude-rule`; token mode uses the
platform's policies instead.

### Setup

`.github/workflows/semgrep-scan.yml` in the caller repo. Keep that file name
and the job name `semgrep-scan`: the daily digest will find callers by them.
The canonical copy is `semgrep/caller-stub.yml`:

```yaml
name: Semgrep Scan
on:
  pull_request:
  workflow_dispatch:
  push:
    branches: [main]
permissions:
  contents: read
jobs:
  semgrep-scan:
    uses: smartwatermelon/github-workflows/.github/workflows/semgrep-scan.yml@semgrep-scan-v1
    secrets:
      SEMGREP_APP_TOKEN: ${{ secrets.SEMGREP_APP_TOKEN }}
```

- The status check is `semgrep-scan / semgrep` (caller job / inner job).
  After the first `push` run on `main` is green, add it to the default
  branch's required status checks.
- Pass the secret by name, not with `secrets: inherit`. With no such secret
  in the repo it is empty, and the run uses scan mode.
- To skip paths, add a `.semgrepignore` to the caller repo.

### Inputs

| Input | Type | Default | Description |
| ----- | ---- | ------- | ----------- |
| `rulesets` | string | `p/default p/javascript p/typescript p/python p/ruby` | Semgrep configs, separated by spaces or newlines, each passed as `--config`. Registry names or paths in the caller repo. Ignored in token mode. |
| `timeout-minutes` | number | `20` | Job timeout. |

| Secret | Required | Description |
| ------ | -------- | ----------- |
| `SEMGREP_APP_TOKEN` | no | Semgrep platform token. When set, the run is `semgrep ci` and the platform's policies replace `rulesets`. |

### Tests

`tests/test-semgrep-scan.sh` runs `semgrep/run-semgrep.sh` against a stub
`semgrep` in `tests/stub-semgrep/` and a throwaway git repo. It covers each
mode's arguments, that the token reaches Semgrep only through the
environment, the exit-2 refusals, and that Semgrep's exit code passes
through. It also checks that the `rulesets` default is the same in the
workflow, the caller stub, and this README, and that the stub keeps the
stable job name and `uses:` ref.

### Versioning

| Tag | Meaning |
| ----- | --------- |
| `semgrep-scan-v1` | Floating major for callers, moved manually and human-authorized, like `standards-check-v1`. It is still the dash form and is current. |
| `semgrep-scan/vX.Y.Z` | Exact release, in slash form from the first release, `semgrep-scan/v1.0.0`. |

Never cut a new exact tag in the dash form. The move to a slash-form floating
tag is tracked in
[issue #256](https://github.com/smartwatermelon/github-workflows/issues/256).

Prefixed for the same reason as `standards-check-v*`.

---

## `claude-assistant` (deprecated)

`claude-assistant.yml` is deprecated. No fleet repo uses it except `kebab-tax`
and `kebab-tax-netlify`; it will be deleted once those callers are gone.
`CLAUDE_CODE_OAUTH_TOKEN` no longer exists, so callers fail at the token
precondition. Do not set it up in a new repo.

---

## New-repo bootstrap script

`new-repo.sh` is the creation-time script for a genuinely *new* repo.
It works the same for `smartwatermelon` and `nightowlstudiollc`.
One command replaces "create the repo, then remember each setting."

```bash
./new-repo.sh <owner>/<name> [--public|--private]
```

The owner must be `smartwatermelon` or `nightowlstudiollc`.
Default visibility is public for `smartwatermelon` and private for `nightowlstudiollc`.

The script does these steps and stops with the step name if one fails:

1. `gh repo create <owner>/<name> --template smartwatermelon/repo-template`.
   The [template repository](https://github.com/smartwatermelon/repo-template)
   holds the standard caller stubs and a `.github/dependabot.yml`.
2. Sets `can_approve_pull_request_reviews: true` through the Actions API.
   A template cannot seed it. See issue
   [#87](https://github.com/smartwatermelon/github-workflows/issues/87).
3. Sets `delete_branch_on_merge: true`.
4. Turns on Dependabot alerts and Dependabot security updates.

The script does not create a ruleset, because only the owner's personal account may.
It prints three next steps for the owner.
Apply the standard `main` ruleset.
Add a CI workflow with a code check job.
Add the repo to the merge-lock policy if needed.

Plan: `docs/plans/2026-04-30-bulk-install-smartwatermelon-fleet.md`.
