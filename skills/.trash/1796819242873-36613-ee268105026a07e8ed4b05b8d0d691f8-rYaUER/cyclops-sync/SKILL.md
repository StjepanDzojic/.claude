---
name: cyclops-sync
description: >
  Sync git/GitHub activity and Claude Code session history to Cyclops
  (cyclops.prototyp.digital, the in-house Clockify replacement) as time
  entries, auto-detecting the Cyclops project from the current git repo and
  pushing hours automatically. Use this skill whenever the user wants to log
  time to Cyclops from their work — even if they don't say "git" or "commits".
  Trigger on phrases like: "add to cyclops", "log my hours", "track my time",
  "add hours to cyclops", "sync commits to cyclops", "calculate hours for
  cyclops", "what should I log in cyclops", "cyclops entries from git", or any
  variation of wanting to record development work in the company time tracker.
  Also trigger proactively when the user has just been reviewing their commit
  history and Cyclops is mentioned anywhere in the conversation. This is the
  Cyclops counterpart of the clockify-sync skill — prefer it over
  clockify-sync when the user names Cyclops.
---

# Cyclops Sync

You log the user's work to Cyclops as time entries, cross-referencing GitHub activity and Claude Code sessions. The flow is:

1. Load (or set up) config
2. Detect the current repo and resolve its Cyclops project automatically
3. Analyse GitHub + Claude Code session activity for the requested period
4. Push entries automatically (no manual confirmation), guarding against duplicates
5. Print a summary of what was logged

The skill is **automatic by default**: it detects the project, estimates hours, and pushes — the only time it pauses is when it meets a repo it hasn't mapped to a project yet (it asks once, then remembers). If the user says "preview", "dry run", or "show me first", run in preview mode (Step 4a) instead of pushing.

---

## The Cyclops API

Base URL: `https://cyclops-api.prototyp.digital/api`

Auth header on every call: `X-Api-Key: $CYCLOPS_KEY` (see Step 1).

| Call | Method + path | Body / notes |
|---|---|---|
| Whoami (auth check) | `GET /auth/me` | 401 `{"message":"Authentication required"}` when the credential is dead |
| List projects | `GET /projects` | → `[{id, name, clientName}]` |
| List time entries | `GET /time-entries?from=&to=` | → `[{id, projectId, startedAt, endedAt, durationMinutes, task}]` |
| Create manual entry | `POST /time-entries` | `{projectId, startedAt, endedAt, task}` |
| Update entry | `PATCH /time-entries/:id` | same body shape |
| Delete entry | `DELETE /time-entries/:id` | 204 |
| Running timer | `GET /time-entries/timer` · `POST /time-entries/timer` `{projectId, task}` · `POST /time-entries/timer/stop` | not used by sync; useful for corrections |

Contract details that differ from Clockify — get these right:

- The description field is **`task`**, not `description`. Omit it entirely rather than sending `""`.
- `startedAt` / `endedAt` are **UTC ISO-8601** strings (`2026-08-04T07:12:33.000Z`). The frontend builds them from a local date + `HH:MM`, so convert local → UTC yourself.
- `durationMinutes` is **server-computed and read-only** — never send it.
- There is **no `billable` field**, no workspace id, and no user id in any payload: the credential identifies the user.
- Zero-length entries are rejected. If `endedAt <= startedAt` the frontend rolls the end to the next day; do not rely on that — always send a positive range.
- `GET /time-entries` takes **`from` / `to` as `YYYY-MM-DD`**, inclusive, resolved against *your own timezone's* day boundaries server-side. Pass the run's date range; don't fetch everything and filter locally.
- **100 requests/minute per key.** Every response carries `X-RateLimit-Remaining`; a 429 carries `Retry-After` (seconds) — sleep that long and retry once, then give up on that day and report it. A normal run is well under the limit.

---

## Step 1 — Auth & Config

### Auth: an API key from the environment

Cyclops issues **personal API keys**. The key lives in the `CYCLOPS_KEY` environment variable and goes on every request as a header:

```bash
-H "X-Api-Key: $CYCLOPS_KEY"
```

(`Authorization: Bearer $CYCLOPS_KEY` works too; prefer `X-Api-Key`.) A key acts as the user, with their permissions, and only ever sees and changes their own data.

**Never handle the key value yourself.** Don't ask the user to paste it, don't echo it, don't write it into a file or a config, don't pass it as a literal in a command. Only ever reference it as `$CYCLOPS_KEY` so it stays in the environment. If a command would print it (`env`, `echo`), don't run that command.

Check it's present and valid before anything else:

```bash
[ -n "$CYCLOPS_KEY" ] || echo "CYCLOPS_KEY not set"
curl -s -o /dev/null -w "%{http_code}" -H "X-Api-Key: $CYCLOPS_KEY" \
  https://cyclops-api.prototyp.digital/api/auth/me
```

- **Unset** → stop and tell the user how to fix it, then let them re-run:
  1. Open [cyclops.prototyp.digital/settings](https://cyclops.prototyp.digital/settings), name a key after its use (e.g. `cyclops-sync`), **Generate token**.
  2. Copy it immediately — it's shown once and never again; a lost key has to be revoked and replaced.
  3. `export CYCLOPS_KEY=cyc_…` in **`~/.zshenv`**, then open a new shell. Not `~/.zshrc` — zsh only sources that for *interactive* shells, so the key would be invisible to tool shells, hooks, and cron.
- **`200`** → continue.
- **`401`** → the key is wrong or was revoked: tell them to check Settings and regenerate. **If any later call returns 401 mid-run, stop immediately** — don't push the remaining days against a dead key.

Keys are cheap and independent — one per script is fine, and revoking one doesn't affect the others. Settings shows each key's last-used date. Creating and revoking keys needs a signed-in web session; a key can't manage keys.

### Config

`~/.config/cyclops-sync.json` holds only the repo→project mapping — **never the API key** (that stays in the environment), no timezone (read that live with `date +%z`):

```json
{
  "project_map": {
    "talent-match-survey-frontend": { "id": "abc123", "name": "Talent Match" },
    "mg-engineering": { "id": "def456", "name": "MG 2026" }
  }
}
```

Create it with an empty `project_map` on first run; it grows itself in Step 2. If the user says "remap this repo", delete that repo's entry and re-resolve.

---

## Step 2 — Detect the Repo & Resolve its Project

1. Confirm you're in a git repo (`git rev-parse --is-inside-work-tree`). If not, tell the user and stop.
2. Derive the **repo key** from the remote's last path segment minus `.git`:
   ```bash
   git remote get-url origin 2>/dev/null
   ```
   No remote → fall back to `basename "$(git rev-parse --show-toplevel)"`.
3. Look up the repo key in `project_map`:
   - **Hit** → use that project. Done, no questions.
   - **Miss** → resolve it:
     a. Fetch projects:
        ```bash
        curl -s -H "X-Api-Key: $CYCLOPS_KEY" https://cyclops-api.prototyp.digital/api/projects
        ```
     b. Fuzzy-match the repo key against `name` and `clientName` (case-insensitive; ignore `-`/`_`/spaces; substring either direction). Example: repo `talent-match-survey-frontend` ↔ project "Talent Match".
     c. **Confident single match** → use it, write `project_map[repo_key] = {id, name}`, save config, and name the pick in the summary.
     d. **No match or several plausible ones** → ask once: show the candidates numbered and let the user choose. Save the choice so it's never asked again. Cyclops has no null-project concept (`projectId` is required), so there is no "no project" escape hatch — keep asking until a real project is picked rather than pushing a payload the API will reject.

Every entry from this run goes to that one project — "the project I'm working on" = this repo.

---

## Step 3 — Analyse Activity from Multiple Sources

Default period: **today**. The user can ask for any range ("last week", "since May 1", "last month", "yesterday").

Pull from two sources and merge per date — git/gh alone misses days spent on review, planning, or research that never produced a commit.

### 3a — Commits, from local `git log`

Count commits with `git log`, **not** the GitHub events API. On a private repo GitHub strips `payload.commits[]` from every `PushEvent` (leaving only `push_id`/`ref`/`head`), so events-based commit counting silently reports **zero units** — and every repo in this org is private. `git log` also needs no pagination and works offline.

```bash
git log --all --no-merges \
  --author="$(git config user.email)" \
  --since="<YYYY-MM-DD> 00:00" --until="<next day> 00:00" \
  --pretty="%h%x09%ad%x09%s" --date=format:"%Y-%m-%d %H:%M"
```

- `--all` so work on unmerged feature branches counts; `--no-merges` drops merge commits.
- Each commit = **1 unit**. Dates come out already local — no timezone conversion needed.
- For a multi-day range, run it once over the whole range and bucket by the `%ad` date.
- Caveat worth stating in the summary if it bites: this only sees commits that exist in **this** clone. Work pushed from another machine and not yet fetched won't be counted — `git fetch --all` first if the numbers look low.

### 3b — Pull requests, from GitHub

PR events *do* survive on private repos (`payload.pull_request` is intact), so they're still worth pulling for titles:

```bash
gh api "/users/$(gh api /user --jq .login)/events?per_page=100" --paginate
```

Filter by `created_at` (UTC → local) **and** by `repo.name` matching this repo — otherwise sibling repos' work gets billed to this project. Count `PullRequestEvent` where `action == "opened"`, or `action == "closed"` and `payload.pull_request.merged == true`: **1 unit per PR**, and keep `pull_request.title` for the description. Ignore `PushEvent` (see 3a), `CreateEvent`, `DeleteEvent`, `IssueCommentEvent`, and other noise.

### 3c — Claude Code sessions

Call `mcp__ccd_session_mgmt__list_sessions` (`limit: 50`; raise it for longer periods). Keep sessions where:

- `cwd` starts with this repo's top-level path (`git rev-parse --show-toplevel`) — this also matches worktree sessions nested under `.claude/worktrees/...`, and
- `lastActivityAt` falls in the target range (local time).

Note each matching session's `title` (fall back to `branch`) — these feed descriptions in 3d and back a day the git history shows nothing for. Don't count sessions as separate units on days that already have commit or PR units: a session usually precedes the commit it produced, so counting both double-counts.

### Counting work units
- Each non-merge commit from 3a = 1 unit
- Each opened or merged PR from 3b = 1 unit
- A date with **zero** commit and PR units but ≥1 matching Claude Code session = 1 unit (research/review day)

### Estimating hours
```
hours = min(8, max(0.5, sqrt(work_units) * 1.5))
```
Round to the nearest 0.5h. Examples: 1→1.5h, 5→3.5h, 7→4h, 15→6h, 22→7h, 30+→8h (cap).

### 3d — Writing the `task` text
A short phrase (3–8 words) capturing the day's 2–3 biggest themes. Lean on PR titles and `feat:` commits first; ignore `style:`, `nit:`, and merge commits. Use that day's Claude Code session titles for themes the commit messages miss.

Good: `Gallery SSR migration + server actions`, `Hero redesign, dev environment setup`.
Bad: `Fixed bugs and added features` (vague), or dumping raw commit subjects (verbose).

---

## Step 4 — Push Automatically

Per day: run the duplicate guard, find a slot, push. Don't ask the user to confirm the table first (that's what "automatic" means) — but always print Step 5 so they can spot-check.

### Duplicate guard + slot finder (per day)

Fetch the run's whole range once, then bucket locally:
```bash
curl -s -H "X-Api-Key: $CYCLOPS_KEY" \
  "https://cyclops-api.prototyp.digital/api/time-entries?from=<first date>&to=<last date>"
```
`from`/`to` are `YYYY-MM-DD`, inclusive, and the server resolves them against your own timezone — so the days you asked for are the days you get. Convert each entry's `startedAt`/`endedAt` from UTC to local time, then group by local date. An entry with a null `endedAt` is a **running timer** — treat it as occupying from its start to 23:59.

**Duplicate check:** if any existing entry on that date belongs to the target project, **skip** the day and mark it `↷ skipped (already logged)`.

### Build the time window

Find the earliest free slot that fits `hours` without overlapping an existing entry:

1. Collect the day's occupied intervals as (start_minutes, end_minutes) from midnight, sorted by start.
2. Preferred start is **between 08:00 and 08:30** — that's when this user's day actually starts, so a randomized minute in that window is the default for every entry. If the candidate start overlaps an entry, move it to that entry's end + 1 minute.
3. Repeat until a gap of at least `hours` fits, or the day runs out (warn if nothing fits before 20:00).

Randomize the start within the window so entries don't look bot-generated. **Never randomize the end** — derive it as `start + duration` exactly, or the entry drifts off the hours you reported (an 8h entry lands as 481 minutes and the user has to ask for a trim). Convert local → UTC for the payload:

```bash
python3 -c "
import random, datetime
tz = datetime.datetime.now().astimezone().tzinfo
start = datetime.datetime(<Y>, <M>, <D>, 8, random.randint(0,30), random.randint(0,59), tzinfo=tz)
end = start + datetime.timedelta(minutes=<duration_minutes>)
f = lambda d: d.astimezone(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%S.000Z')
print(f(start)); print(f(end))
"
```

Use `minutes` rather than `hours` for the delta so an explicit duration like "7 hr 42 min" survives intact. When the slot finder pushes the start past 08:30 to dodge an existing entry, keep the same exact-duration rule — only the start moves.

Example: existing entries 08:00–09:30 and 11:00–12:00; a 2h entry → 09:31 would collide with 11:00, so it lands 13:01–15:01.

### Push

```bash
curl -s -w "\n%{http_code}" -X POST \
  -H "X-Api-Key: $CYCLOPS_KEY" \
  -H "Content-Type: application/json" \
  https://cyclops-api.prototyp.digital/api/time-entries \
  -d '{
    "projectId": "<project_id>",
    "startedAt": "<startedAt UTC ISO>",
    "endedAt": "<endedAt UTC ISO>",
    "task": "<task>"
  }'
```
- `200`/`201` → mark `✓`
- `401` → stop the whole run (see Step 1) — don't keep pushing against a dead key
- `429` → sleep `Retry-After` seconds, retry once, then mark the day `✗ rate limited` and move on
- other → mark `✗ <message from the response body>` and continue with the remaining days. NestJS validation errors come back as `{"message": [...], "statusCode": 400}`; join the array for display.

### Step 4a — Preview mode (only if the user asked to preview / dry-run)
Print the Step 5 table **without** pushing, then say: *"Say 'go' to push, or tell me any edits (e.g. 'May 7 → 6h', 'skip May 10')."* Apply edits, re-show, push on "go".

---

## Step 5 — Summary

```
Repo:    talent-match-survey-frontend
Project: Talent Match   (auto-detected)

Date        Units   Hours   Task
────────────────────────────────────────────────────────────────────
2026-08-03      7     4h     Landing nav active section + hash guards
2026-08-04     22     7h     Ambient sound defaults, journey resume
2026-08-05     45     8h     ↷ skipped (already logged)
────────────────────────────────────────────────────────────────────
Done! 2 entries logged · 1 skipped · 11h total → Talent Match
```

Always name the detected project so a wrong auto-match is obvious. If the user then says "Aug 4 should've been 4h" or "wrong project", fix it with `PATCH /time-entries/:id` (or `DELETE` + re-push).

---

## Notes

- Not inside a git repo → stop and say so.
- No workspace or user id is ever needed — the key identifies the user, so `project_map` is the only thing worth persisting.
- Project auto-detection is keyed on the repo, learned once, then silent. To override for one run, the user can say "log this to <project>".
- There's no post-commit hook counterpart yet (unlike clockify-sync). An API key in the environment makes one viable — no browser, no session to expire — but an unattended hook is only worth adding if the user asks; running this skill daily covers the same ground with a human glancing at the summary.
