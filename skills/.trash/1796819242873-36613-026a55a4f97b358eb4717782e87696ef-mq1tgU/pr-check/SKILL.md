---
name: pr-check
description: Deep multi-angle code review of a pull request or working diff by fanning out six parallel finder agents (correctness, removed behavior, cross-file consistency, existing-code reuse, simplification/efficiency, altitude/conventions) and merging their findings into one ranked report. Use this whenever the user says "check this pr", "review this PR", "review my diff/branch/changes", pastes a GitHub/GitLab PR or MR link and asks what's wrong with it, asks for a second pair of eyes before merging or before requesting review, or asks whether a change is safe to merge — even if they don't say the word "review". Prefer this over an ad-hoc single-pass read of the diff, since the whole point is the parallel coverage.
---

# PR Check

A shallow read of a diff finds typos. The bugs that actually reach production live in the places a single linear pass doesn't look: the line that was *deleted*, the second caller that wasn't updated, the util that already existed. Six independent agents, each with one narrow obsession and no idea what the others are doing, cover far more ground than one agent trying to hold six concerns at once — and because they don't see each other's output, agreement between them is real signal.

## 1. Resolve what to review

The user's phrasing tells you the target: a PR number or URL, a branch name, or nothing at all (meaning the current branch, or uncommitted work if the branch has no commits ahead of base).

Run the collector, which handles GitHub PRs via `gh` and falls back to plain git:

```bash
bash <skill-path>/scripts/collect_pr_context.sh <target-or-empty> 
```

It prints the context directory it created (`/tmp/pr-check-<slug>/`) containing:

| File | Contents |
|---|---|
| `meta.md` | Title, description, author, base/head, review state |
| `diff.patch` | Full unified diff with 12 lines of context |
| `files.txt` | Changed paths with status and churn |
| `base/` | Pre-change copy of each modified file |

If the collector fails (no `gh`, detached state, weird remote), don't fight it — get the diff however you can (`git diff <base>...HEAD`, `gh pr diff`, or the paste the user gave you), write it to a scratch directory yourself, and carry on. The dispatch step below only needs a diff on disk and a repo to read.

Skim `meta.md` and `files.txt` yourself before dispatching. You need enough of a mental model to write a useful shared brief — what the PR claims to do, roughly where it touches, what stack this is. Don't read the whole diff; that's what the agents are for.

If the diff is enormous (say 3000+ changed lines across unrelated areas), tell the user and offer to scope it, e.g. per-directory. Six agents on a 200-file diff produces mush.

## 2. Dispatch six finders in parallel

Spawn all six in a **single message** with six tool calls, so they run concurrently. Each gets this prompt shape:

```
You are the <ANGLE> reviewer for a code review. Work only your angle.

Read these two files first, in order:
  1. <skill-path>/agents/_shared.md   (evidence standard + output format)
  2. <skill-path>/agents/<angle>.md   (your angle)

PR context directory: /tmp/pr-check-<slug>/
Repository root: <repo-root>

What this PR claims to do: <2-3 sentence summary from meta.md>
Stack / conventions you'll encounter: <e.g. "React Native + TS, Zustand stores, Kotlin native modules">

Read the diff, then read the actual files in the repo around every change you
comment on. Report findings in the required format. Return nothing else.
```

The six angles, each with its own file in `agents/`:

1. **`correctness`** — does the new code do what it claims, on every input?
2. **`removed-behavior`** — what did the deleted lines used to do, and who relied on it?
3. **`cross-file`** — what elsewhere in the repo should have changed with this and didn't?
4. **`reuse`** — was something re-implemented that already exists here?
5. **`simplification`** — could this be smaller, or does it do redundant work?
6. **`altitude`** — is this fixed at the right layer, and does it match how this repo does things?

Give every agent the same context. Resist the urge to pre-narrow ("you only need to look at the API files") — the overlap is the point, and pre-filtering reintroduces exactly the single-perspective blind spot the fan-out exists to avoid.

Agents read the repo but never write to it. If a finding needs a repro to confirm, that's the user's call after the report, not something an agent does on its own.

**No subagents available?** Run the six angles yourself, sequentially, reading each `agents/<angle>.md` in turn and finishing one angle completely before starting the next. Slower and a bit more prone to blur, but the discipline of one lens at a time is most of the value. Say so in the report so the user knows the passes weren't independent.

## 3. Merge, don't concatenate

Six reports arrive with overlap and some noise. Your job is triage, and you're the last line of defense against wasting the reviewer's afternoon.

1. **Verify anything load-bearing.** Before promoting a finding to blocker, open the file and confirm the code says what the agent claims. Agents hallucinate — most often a function signature, an import that "doesn't exist," or a caller they never actually opened. A confidently wrong blocker costs you more trust than five missed nits.
2. **Deduplicate by root cause, not by wording.** If correctness says "this throws on empty array" and cross-file says "the other caller passes an empty array," that's one finding with two pieces of evidence. Merge them and note the corroboration — independent agreement is the strongest signal you have.
3. **Drop the noise.** Cut anything a linter or formatter handles, anything phrased as generic advice ("consider adding tests," "consider error handling") with no specific line attached, and anything the agent couldn't ground in real code.
4. **Rank by what would actually hurt.** Data loss, security, silent wrong answers, and broken callers first. Style last or not at all.

## 4. Report

Lead with the verdict, in prose, in chat. Written files are for when the user asks or the report is long enough to be unwieldy.

```markdown
**<Ship it / Ship after fixes / Needs work>** — <one sentence on why>

## Blockers
### <short title> · `path/to/file.ts:142`
<What's wrong, in one or two sentences.> <Why it matters — the user-visible or
data-level consequence, not "this is bad practice.">
Suggested fix: <concrete, specific to this code>

## Should fix
<same shape, briefer>

## Nits
- `file.ts:88` — <one line each>

## Questions for the author
- <things that look intentional but surprising — ask, don't assert>

## Coverage
<Which angles came back clean. Name them: "clean on removed-behavior and
reuse" tells the reviewer where they don't need to look, which is genuinely
useful information.>
```

Adapt freely — drop empty sections, and if there are only two nits and nothing else, just say that in a sentence or two rather than erecting the full scaffold. A clean PR should get a short answer.

Keep every finding anchored to `file:line` so the user can jump straight there. Include the count of findings you filtered out and why, in one line, so the user can ask to see them if they disagree with your triage.

## Posting to GitHub

Only if the user explicitly asks. Draft the comments, show them, and get a clear yes before anything goes near `gh pr review` or `gh pr comment` — a review posted on someone else's PR can't be quietly taken back, and it's the user's name on it, not yours. Default to reporting in chat.
