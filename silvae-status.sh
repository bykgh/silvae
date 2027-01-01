#!/usr/bin/env bash
# silvae-status.sh — 所有任务的总览（只读）
source "$(dirname "${BASH_SOURCE[0]}")/silvae.lib.sh"
TARGETS="${SILVAE_TARGETS:-test develop pre master main deploy}"

printf '%-34s %-22s %-36s %-8s %-6s %-6s %s\n' 任务 树/单元 分支 DIRTY UNTRK STATE
hr
found=0
for task_dir in "$WORKTREE_DIR"/*/; do
  [ -d "$task_dir" ] || continue
  task="${task_dir%/}"; task="${task##*/}"
  case "$task" in .*) continue;; esac
  has_tree=0; [ -d "$task_dir/dev" ] && has_tree=1
  for t in $TARGETS; do [ -d "$task_dir/mrg-$t" ] && has_tree=1; done
  [ "$has_tree" = 1 ] || continue
  for repo in $(silvae_units_for_task "$task"); do
    dir="$(dev_dir "$repo" "$task")"
    [ -d "$dir" ] || continue
    br="$(g "$dir" symbolic-ref --short HEAD 2>/dev/null || echo detached)"
    d="$(tracked_dirty "$dir")"; un="$(untracked_n "$dir")"
    base="$(silvae_base_for "$repo" "$task")"
    state="ahead=$(g "$dir" rev-list --count "origin/$base..HEAD" 2>/dev/null || echo -)"
    customer="$(silvae_task_customer "$task")"; [ "$customer" = - ] || state="customer=$customer $state"
    for t in $TARGETS; do
      m="$(silvae_expected_branch "$repo" "$task" "mrg-$t" 2>/dev/null || echo "$MRG_PREFIX/$task-$t")"
      if g "$WORKER_DIR/$repo" rev-parse --verify --quiet "refs/heads/$m" >/dev/null; then
        lag="$(g "$WORKER_DIR/$repo" rev-list --count "$m..$br" 2>/dev/null || echo 0)"
        [ "$lag" != 0 ] && state="$state  ${t}-沙盘落后$lag"
      fi
    done
    printf '%-34s %-22s %-36s %-8s %-6s %-6s %s\n' "$task" "dev/$repo" "$br" "$d" "$un" "$state"
    found=$((found+1))
  done
  for t in $TARGETS; do
    for repo in $(silvae_units_for_task_any "$task"); do
      dit="$(mrg_dir "$repo" "$task" "$t")"
      [ -d "$dit" ] || continue
      br="$(g "$dit" symbolic-ref --short HEAD 2>/dev/null || echo detached)"
      d="$(tracked_dirty "$dit")"
      if [ -d "$(dev_dir "$repo" "$task")" ]; then
        drive_branch="$(silvae_dev_branch "$repo" "$task")"
        state="落后开发分支=$(g "$dit" rev-list --count "HEAD..$drive_branch" 2>/dev/null || echo -)"
      else
        state="（无 dev 检出：回灌/合并分支）"
      fi
      printf '%-34s %-22s %-36s %-8s %-6s %-6s %s\n' "$task" "mrg-$t/$repo" "$br" "$d" "$(untracked_n "$dit")" "$state"
      found=$((found+1))
    done
  done
done
[ "$found" = 0 ] && dim "  （没有任何进行中的任务）"
hr
echo "单元总览（$(silvae_units | wc -l | tr -d ' ') 个仓；组根不派发）：组根 [$(silvae_group_roots | tr '\n' ' ')]  整组检出 [${SILVAE_FULL_GROUPS}]"
echo
if [ -f "$WORKTREE_DIR/.ports" ]; then
  echo "端口分配："; awk -F'\t' -v b="$PORT_BASE" -v s="$PORT_STEP" '{printf "  %-40s PORT=%d\n",$1,b+$2*s}' "$WORKTREE_DIR/.ports"
else dim "还没有分配过端口"; fi
echo
echo "可清理项："
flag=0
while IFS= read -r repo; do
  [ -n "$repo" ] || continue
  if g "$WORKER_DIR/$repo" worktree list --porcelain 2>/dev/null | awk 'index($0,"prunable")==1{f=1} END{exit !f}'; then
    printf '  %-34s git -C %s worktree prune\n' "$repo" "$WORKER_DIR/$repo"; flag=1
  fi
done <<< "$(silvae_units)"
[ "$flag" = 0 ] && dim "  无"
echo
echo "体系外 worktree（不在 WORKTREE_DIR 内，silvae 管不到）："
stray=0
while IFS= read -r repo; do
  [ -n "$repo" ] || continue
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    printf '  %-34s %s\n' "$repo" "$p"
    stray=1
  done <<< "$(silvae_stray_worktrees "$repo")"
done <<< "$(silvae_units)"
if [ "$stray" = 0 ]; then
  dim "  无"
else
  dim "  （只告警不自动处理：确认无用后 git -C <worker单元> worktree remove <路径> 或 worktree prune）"
fi
exit 0
