#!/usr/bin/env bash
# Collect everything the finder agents need into one directory.
#
# Usage:
#   collect_pr_context.sh                 # current branch vs. its base (or uncommitted work)
#   collect_pr_context.sh 412             # GitHub PR #412 (needs gh)
#   collect_pr_context.sh https://github.com/org/repo/pull/412
#   collect_pr_context.sh feature/foo     # branch vs. detected base
#
# Prints the context directory path on the last line.

set -uo pipefail

TARGET="${1:-}"

REPO_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" || {
  echo "not inside a git repository" >&2
  exit 1
}
cd "$REPO_ROOT" || exit 1

have_gh() { command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1; }

# --- figure out the base branch --------------------------------------------
detect_base() {
  local b
  b="$(git symbolic-ref --quiet refs/remotes/origin/HEAD 2>/dev/null | sed 's@^refs/remotes/origin/@@')"
  if [ -z "$b" ]; then
    for cand in main master develop trunk; do
      if git show-ref --verify --quiet "refs/remotes/origin/$cand"; then b="$cand"; break; fi
      if git show-ref --verify --quiet "refs/heads/$cand"; then b="$cand"; break; fi
    done
  fi
  echo "${b:-main}"
}

PR_NUM=""
case "$TARGET" in
  *"/pull/"*) PR_NUM="${TARGET##*/pull/}"; PR_NUM="${PR_NUM%%[!0-9]*}" ;;
  *"/merge_requests/"*) PR_NUM="${TARGET##*/merge_requests/}"; PR_NUM="${PR_NUM%%[!0-9]*}" ;;
  ''|*[!0-9]*) : ;;
  *) PR_NUM="$TARGET" ;;
esac

BASE=""
HEAD_REF=""
MODE=""

if [ -n "$PR_NUM" ] && have_gh; then
  MODE="pr"
  BASE="$(gh pr view "$PR_NUM" --json baseRefName -q .baseRefName 2>/dev/null)"
  HEAD_REF="$(gh pr view "$PR_NUM" --json headRefName -q .headRefName 2>/dev/null)"
  [ -z "$BASE" ] && { echo "could not read PR #$PR_NUM via gh" >&2; MODE=""; PR_NUM=""; }
fi

if [ -z "$MODE" ]; then
  if [ -n "$TARGET" ] && [ -z "$PR_NUM" ] && git rev-parse --verify --quiet "$TARGET" >/dev/null; then
    HEAD_REF="$TARGET"
  else
    HEAD_REF="$(git rev-parse --abbrev-ref HEAD)"
  fi
  BASE="$(detect_base)"
  # If gh knows about a PR for this branch, borrow its metadata later.
  if have_gh; then
    PR_NUM="$(gh pr view "$HEAD_REF" --json number -q .number 2>/dev/null || true)"
  fi
  MODE="branch"
fi

BASE_REF="$BASE"
git show-ref --verify --quiet "refs/remotes/origin/$BASE" && BASE_REF="origin/$BASE"

SLUG="$(echo "${PR_NUM:-$HEAD_REF}" | tr -c 'A-Za-z0-9._-' '-' | sed 's/-\+/-/g; s/^-//; s/-$//')"
OUTDIR="/tmp/pr-check-${SLUG:-diff}"
rm -rf "$OUTDIR"
mkdir -p "$OUTDIR/base"

# --- diff ------------------------------------------------------------------
DIFF_SPEC=""
if [ "$MODE" = "pr" ] && have_gh; then
  gh pr diff "$PR_NUM" > "$OUTDIR/diff.patch" 2>/dev/null
fi

if [ ! -s "$OUTDIR/diff.patch" ]; then
  MERGE_BASE="$(git merge-base "$BASE_REF" "$HEAD_REF" 2>/dev/null || echo "$BASE_REF")"
  if [ -n "$(git diff --name-only "$MERGE_BASE" "$HEAD_REF" 2>/dev/null)" ]; then
    DIFF_SPEC="$MERGE_BASE $HEAD_REF"
  else
    # nothing committed ahead of base: review the working tree instead
    DIFF_SPEC="HEAD"
    MERGE_BASE="HEAD"
  fi
  # shellcheck disable=SC2086
  git diff -U12 $DIFF_SPEC > "$OUTDIR/diff.patch"
  # shellcheck disable=SC2086
  git diff --name-status $DIFF_SPEC > "$OUTDIR/files.txt"
  # shellcheck disable=SC2086
  git diff --stat $DIFF_SPEC > "$OUTDIR/stat.txt"
else
  MERGE_BASE="$(git merge-base "$BASE_REF" "$HEAD_REF" 2>/dev/null || echo "$BASE_REF")"
  grep -E '^(diff --git|\+\+\+|---)' "$OUTDIR/diff.patch" | grep '^diff --git' \
    | sed 's@^diff --git a/@@; s@ b/.*$@@' > "$OUTDIR/files.txt"
  cp "$OUTDIR/files.txt" "$OUTDIR/stat.txt"
fi

# --- pre-change copies of touched files ------------------------------------
awk '{ print $NF }' "$OUTDIR/files.txt" | sed 's/^"//; s/"$//' | sort -u | while read -r f; do
  [ -z "$f" ] && continue
  dest="$OUTDIR/base/$f"
  mkdir -p "$(dirname "$dest")"
  git show "$MERGE_BASE:$f" > "$dest" 2>/dev/null || rm -f "$dest"
done

# --- metadata --------------------------------------------------------------
{
  echo "# Review context"
  echo
  echo "- repo root: $REPO_ROOT"
  echo "- mode: $MODE"
  echo "- base: $BASE  (compared against $MERGE_BASE)"
  echo "- head: $HEAD_REF"
  echo
  if [ -n "${PR_NUM:-}" ] && have_gh; then
    echo "## Pull request #$PR_NUM"
    echo
    gh pr view "$PR_NUM" \
      --json number,title,author,state,isDraft,additions,deletions,changedFiles,url,body \
      --template '- title: {{.title}}
- author: {{.author.login}}
- state: {{.state}} (draft: {{.isDraft}})
- churn: +{{.additions}} / -{{.deletions}} across {{.changedFiles}} files
- url: {{.url}}

### Description

{{.body}}
' 2>/dev/null || echo "(gh metadata unavailable)"
    echo
    echo "### Commits"
    git log --oneline "$MERGE_BASE..$HEAD_REF" 2>/dev/null | head -50
  else
    echo "## Commits"
    echo
    git log --oneline "$MERGE_BASE..$HEAD_REF" 2>/dev/null | head -50 || true
    echo
    echo "(no PR metadata — reviewing a local diff)"
  fi
  echo
  echo "## Changed files"
  echo '```'
  cat "$OUTDIR/stat.txt"
  echo '```'
} > "$OUTDIR/meta.md"

echo
echo "diff lines: $(wc -l < "$OUTDIR/diff.patch")"
echo "changed files: $(wc -l < "$OUTDIR/files.txt")"
echo "context dir: $OUTDIR"
