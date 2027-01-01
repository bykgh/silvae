#!/usr/bin/env bash
# silvae-sync.sh — 把任务基线合进开发分支（默认 main/master，客户任务为登记基线；非快进只暂存）
#   silvae sync <任务> [单元...]
source "$(dirname "${BASH_SOURCE[0]}")/silvae.lib.sh"

case "${1:-}" in -h|--help) echo "用法: silvae sync <任务> [单元...]"; exit 0;; esac

TASK="${1:-}"; shift || true
[ -n "$TASK" ] || die "用法: silvae sync <任务> [单元...]"
silvae_validate_task "$TASK" || die "非法任务名"
silvae_acquire_lock "$TASK"
silvae_temp_file OUT
REPOS=("$@")
if [ "${#REPOS[@]}" -eq 0 ]; then
  REPOS=(); while IFS= read -r r; do [ -n "$r" ] && REPOS+=("$r"); done < <(silvae_units_for_task "$TASK")
fi
[ "${#REPOS[@]}" -gt 0 ] || die "工作项 $TASK 没有 dev 检出"

FAIL=0
hr; echo "把 origin/<主干> 合进 ${TASK}（非快进合并不自动提交）"; hr
for repo in "${REPOS[@]}"; do
  silvae_assert_context "$repo" "$TASK" dev || { FAIL=1; continue; }
  dir="$(dev_dir "$repo" "$TASK")"
  silvae_assert_clean "$dir" "$repo" "$TASK" || { FAIL=1; continue; }
  base="$(silvae_base_for "$repo" "$TASK")" || { FAIL=1; continue; }
  silvae_base_is_legal_for_task "$repo" "$TASK" "$base" || { red "SKIP $repo: 基线 $base 未通过默认 main/master 或客户策略校验"; FAIL=1; continue; }
  g "$WORKER_DIR/$repo" fetch --quiet origin "$base" 2>/dev/null || { red "SKIP $repo: fetch 失败，拒绝使用旧基线"; FAIL=1; continue; }
  g "$WORKER_DIR/$repo" rev-parse --verify --quiet "refs/remotes/origin/$base" >/dev/null || { red "SKIP $repo: 缺少 origin/$base"; FAIL=1; continue; }
  base_sha="$(g "$WORKER_DIR/$repo" rev-parse "origin/$base")"
  silvae_assert_task_history "$repo" "$TASK" "$(g "$dir" rev-parse HEAD)" "$base" || { FAIL=1; continue; }
  echo "--- $repo  ($base @ ${base_sha:0:12})"
  if (cd "$dir" && git merge --ff-only "$base_sha" >/dev/null 2>&1); then
    green "  已快进或已是最新"
  elif (cd "$dir" && git merge --no-ff --no-commit "$base_sha" >"$OUT" 2>&1); then
    green "  已合并且暂存，未提交；请审查 git diff --cached 后显式 commit"
  else
    red "  合并失败或有冲突："
    git -C "$dir" diff --name-only --diff-filter=U 2>/dev/null | sed 's|^|      |'
    tail -2 "$OUT" 2>/dev/null | sed 's|^|      |'
    FAIL=1
  fi
done
exit "$FAIL"
