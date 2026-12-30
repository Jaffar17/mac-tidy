# shellcheck shell=bash
# Git worktrees whose PR is merged or closed. Keeps anything with work in it.

in_use_by() { # in_use_by <path>: prints "command (pid)" of a live process working inside it, pantsd aside
  awk -F'\t' -v r="$1" '$6 !~ /^pantsd/ && ($5==r || index($5, r"/")==1) {split($6,c," "); n=c[1]; sub(/.*\//,"",n); print n" ("$1")"; exit}' "$TMP/procs"
}

unlanded_commits() { # commits on no remote whose change is not on the default branch either (rebase merges rewrite SHAs)
  local base; base=$(git -C "$1" symbolic-ref -q --short refs/remotes/origin/HEAD || echo origin/main)
  git -C "$1" rev-list HEAD --not --remotes 2>/dev/null >"$TMP/unpushed"
  [ -s "$TMP/unpushed" ] || return 0
  git -C "$1" cherry "$base" HEAD 2>/dev/null | awk '/^\+/{print $2}' | grep -Fxf "$TMP/unpushed"
}

precious_ignored() { # precious_ignored <worktree> <main checkout>: ignored paths that are not build output and differ from main
  local p skip d
  git -C "$1" --no-optional-locks status --porcelain --ignored 2>/dev/null | sed -n 's/^!! //p' | while IFS= read -r p; do
    p=${p%/}; skip=0
    for d in $DISPOSABLE_IGNORED; do
      case "/$p/" in *"/$d/"*) skip=1; break ;; esac
    done
    [ "$skip" = 1 ] && continue
    if [ -d "$1/$p" ]; then diff -rq "$1/$p" "$2/$p" >/dev/null 2>&1 && continue
    else cmp -s "$1/$p" "$2/$p" && continue; fi
    echo "$p"
  done
}

pr_list() { # pr_list <repo dir>: caches the author's PRs for the repo; non-zero when gh can't answer
  local slug url out="$TMP/prs-$(basename "$1").json"
  url=$(git -C "$1" remote get-url origin 2>/dev/null) || return 1
  slug=$(sed -E 's#(git@github.com:|https://github.com/)##; s#\.git$##' <<<"$url")
  with_timeout 60 gh pr list -R "$slug" --author @me --state all --limit 500 \
    --json headRefName,state,headRefOid,updatedAt >"$out" 2>>"$LOG" || return 1
  echo "$out"
}

tidy_worktrees() {
  local root repo prs wt branch head line state oid updated user gitdir mtime st extra
    if ! grep -q "^$$"$'\t' "$TMP/cwd"; then keep "worktrees: could not read process folders (lsof), none removed"; return; fi
  for root in "${WORKTREE_ROOTS[@]+"${WORKTREE_ROOTS[@]}"}"; do
    for repo in "$root"/*/; do
      repo=${repo%/}
      [ -d "$repo/.git" ] || continue
      [ "$(git -C "$repo" worktree list | wc -l)" -gt 1 ] || continue
      prs=$(pr_list "$repo") || { keep "$(basename "$repo"): gh could not list PRs, no worktree removed"; continue; }
      git -C "$repo" worktree list --porcelain | awk '/^worktree /{w=substr($0,10)} /^branch /{b=substr($0,19)} /^detached/{b=""} /^$/{print w"\t"b; w=""; b="-"} END{if(w!="") print w"\t"b}' | tail -n +2 >"$TMP/wts"
      while IFS=$'\t' read -r wt branch; do
        [ -d "$wt" ] || continue
        user=$(in_use_by "$wt")
        if [ -n "$user" ]; then keep "$(basename "$wt"): open in $user"; continue; fi
        st=$(git -C "$wt" --no-optional-locks status --porcelain 2>/dev/null) || { keep "$(basename "$wt"): git status failed"; continue; }
        if [ -n "$st" ]; then keep "$(basename "$wt"): uncommitted changes"; continue; fi
        head=$(git -C "$wt" rev-parse HEAD 2>/dev/null) || continue
        if [ -z "$branch" ]; then # detached, e.g. review-* checkouts
          gitdir=$(git -C "$wt" rev-parse --absolute-git-dir)
          mtime=$(stat -f %m "$gitdir/HEAD" 2>/dev/null)
          [ -n "$mtime" ] || continue
          [ $(( NOW - mtime )) -ge $((REVIEW_WORKTREE_MAX_DAYS * 86400)) ] || continue
          if [ -n "$(git -C "$wt" rev-list -n1 HEAD --not --remotes 2>/dev/null)" ]; then
            keep "$(basename "$wt"): detached HEAD has commits on no remote"; continue
          fi
          extra=$(precious_ignored "$wt" "$repo" | head -3 | tr '\n' ' ')
          if [ -n "$extra" ]; then keep "$(basename "$wt"): ignored files not in main checkout: $extra"; continue; fi
          act worktree 0 "remove worktree $(basename "$wt") (detached, idle ${REVIEW_WORKTREE_MAX_DAYS}d+)" git -C "$repo" worktree remove "$wt"
          continue
        fi
        case $branch in main | master | dev | release*) continue ;; esac
        line=$(jq -r --arg b "$branch" '[.[] | select(.headRefName==$b)] | sort_by(.updatedAt) |
          if length==0 then "NONE" elif any(.state=="OPEN") then "OPEN"
          else (last | .state+"\t"+.headRefOid+"\t"+(.updatedAt|fromdateiso8601|tostring)) end' "$prs")
        IFS=$'\t' read -r state oid updated <<<"$line"
        case $state in NONE | OPEN) continue ;; esac
        [ $(( NOW - updated )) -ge $((PR_GRACE_H * 3600)) ] || continue
        # Keep commits made after the PR closed that exist nowhere else.
        if [ "$head" != "$oid" ] && ! git -C "$wt" merge-base --is-ancestor "$head" "$oid" 2>/dev/null &&
          [ -n "$(unlanded_commits "$wt")" ]; then
          keep "$(basename "$wt"): PR $state but has local commits not on GitHub"; continue
        fi
        extra=$(precious_ignored "$wt" "$repo" | head -3 | tr '\n' ' ')
        if [ -n "$extra" ]; then keep "$(basename "$wt"): ignored files not in main checkout: $extra"; continue; fi
        act worktree 0 "remove worktree $(basename "$wt") (PR $(tr "[:upper:]" "[:lower:]" <<<"$state"))" git -C "$repo" worktree remove "$wt" || continue
        if [ "$state" = MERGED ] && ! git -C "$repo" worktree list --porcelain | grep -qx "branch refs/heads/$branch"; then
          act branch 0 "delete merged branch $branch" git -C "$repo" branch -D "$branch"
        fi
      done <"$TMP/wts"
      [ "$DRY" = 1 ] || git -C "$repo" worktree prune
    done
  done
}

