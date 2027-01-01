#!/usr/bin/env bash
# silvae-preflight.sh — 提 MR 前冲突预检：不改工作树/本地分支；会 fetch 引用并写 merge-tree 对象
#   silvae preflight <任务> <test|develop|pre|master|main|deploy>
source "$(dirname "${BASH_SOURCE[0]}")/silvae.lib.sh"

case "${1:-}" in -h|--help) echo "用法: silvae preflight <任务> <test|develop|pre|master|main|deploy>"; exit 0;; esac

TASK="${1:-}"; TARGET="${2:-}"
[ -n "$TASK" ] && [ -n "$TARGET" ] || die "用法: silvae preflight <任务> <test|develop|pre|master|main|deploy>"
silvae_validate_task "$TASK" || die "非法任务名"
silvae_validate_target "$TARGET" || die "非法目标分支"
silvae_acquire_lock "$TASK"

UNITS=(); while IFS= read -r u; do [ -n "$u" ] && UNITS+=("$u"); done < <(silvae_units_for_task "$TASK")
[ "${#UNITS[@]}" -gt 0 ] || die "工作项 $TASK 没有 dev 检出"

hr; echo "冲突预检：$TASK   逻辑目标=${TARGET}（逐仓解析物理分支并固定 SHA）"; hr
bad=0; checked=0
for repo in "${UNITS[@]}"; do
  silvae_assert_context "$repo" "$TASK" dev || { bad=$((bad+1)); continue; }
  dir="$(dev_dir "$repo" "$TASK")"
  silvae_assert_clean "$dir" "$repo" "$TASK" || { red "  $repo: dev 不干净，HEAD 不能代表完整改动"; bad=$((bad+1)); continue; }
  target_ref="$(silvae_resolve_target "$repo" "$TASK" "$TARGET")" || { bad=$((bad+1)); continue; }
  base="$(silvae_base_for "$repo" "$TASK")" || { bad=$((bad+1)); continue; }
  g "$WORKER_DIR/$repo" fetch --quiet origin "$base" 2>/dev/null || { red "  $repo: fetch 基线 origin/$base 失败"; bad=$((bad+1)); continue; }
  source_sha="$(g "$dir" rev-parse HEAD)"
  silvae_assert_task_history "$repo" "$TASK" "$source_sha" "$base" || { bad=$((bad+1)); continue; }

  silvae_dev_is_changed "$repo" "$TASK"; changed_rc=$?
  case "$changed_rc" in
    1) dim "  SKIP $repo: 相对开发基线无净改动"; continue;;
    2) red "  $repo: 无法判断是否相对开发基线有改动"; bad=$((bad+1)); continue;;
  esac

  g "$WORKER_DIR/$repo" fetch --quiet origin "$target_ref" 2>/dev/null || {
    red "  $repo: fetch origin/$target_ref 失败，拒绝用旧引用预检"; bad=$((bad+1)); continue;
  }
  if ! g "$WORKER_DIR/$repo" rev-parse --verify --quiet "refs/remotes/origin/$target_ref" >/dev/null; then
    red "  $repo: 没有 origin/${target_ref}"; bad=$((bad+1)); continue
  fi
  target_sha="$(g "$WORKER_DIR/$repo" rev-parse "refs/remotes/origin/$target_ref")"
  checked=$((checked+1))
  echo "  $repo source=$source_sha target=origin/$target_ref@$target_sha logical=$TARGET"
  out="$(cd "$dir" && git merge-tree --write-tree "$source_sha" "$target_sha" 2>&1)"; rc=$?
  if [ "$rc" = 0 ]; then green "  $repo: 无冲突"
  else
    red "  $repo: 有冲突或 merge-tree 执行失败 (rc=$rc)"
    printf '%s\n' "$out" | grep -i 'CONFLICT' | head -6 | sed 's|^|      |'
    [ "$rc" = 1 ] || printf '%s\n' "$out" | tail -4 | sed 's|^|      |'
    bad=$((bad+1))
  fi
done
hr
if [ "$bad" != 0 ]; then
  red "预检失败：$bad 个仓有冲突或校验错误"
  echo "  1) 目标=test/develop：先完成主基线→测试基线整体回灌"
  echo "  2) 回灌后仍冲突：才用 silvae mrg ... --allow-test-exception"
  echo "  3) 目标=master/main/deploy：生产或客户交付沙盘另需五要素确认与 --confirm-production"
  exit 1
fi
[ "$checked" -gt 0 ] || { yellow "没有相对开发基线有净改动的仓需要预检"; exit 0; }
green "全部 $checked 个有改动仓无冲突；提 MR 前仍须复核 source/target SHA 与净 diff"
exit 0
