#!/usr/bin/env bash
# silvae-resync.sh — 主基线 → 测试类分支整体回灌：建回灌工作区并合并（不提交、不推送）
#   silvae resync <test|develop|pre> [单元...] [--all --yes] [--dry-run]
#   任务名 resync-<目标>-<YYYYMMDD>；分支 sync/<基线>-to-<目标>-<YYYYMMDD>；工作区 <WORKTREE_DIR>/<任务>/mrg-<目标>/<组>/<仓>
source "$(dirname "${BASH_SOURCE[0]}")/silvae.lib.sh"

TARGET=""; REPOS=(); ALL=0; YES=0; DRY=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) echo "用法: silvae resync <test|develop|pre> [单元...] [--all --yes] [--dry-run]"; exit 0;;
    --all) ALL=1; shift;;
    --yes) YES=1; shift;;
    --dry-run) DRY=1; shift;;
    -*) die "未知选项 $1";;
    *) if [ -z "$TARGET" ]; then TARGET="$1"; else REPOS+=("$1"); fi; shift;;
  esac
done
[ -n "$TARGET" ] || die "用法: silvae resync <test|develop|pre> [单元...] [--all --yes] [--dry-run]"
silvae_validate_target "$TARGET" || die "非法目标分支"
case "$TARGET" in
  main|master|deploy) die "回灌方向固定为 生产基线 → 测试类环境分支；$TARGET 不能作为回灌目标";;
esac
if [ "$ALL" = 1 ]; then
  REPOS=(); while IFS= read -r r; do [ -n "$r" ] && REPOS+=("$r"); done < <(silvae_dispatchable_units)
  [ "$YES" = 1 ] || die "--all 会对 ${#REPOS[@]} 个仓建回灌工作区，确认请加 --yes"
fi
[ "${#REPOS[@]}" -gt 0 ] || die "没指定单元"

EXPANDED=(); while IFS= read -r u; do [ -n "$u" ] && EXPANDED+=("$u"); done < <(silvae_expand_units "${REPOS[@]}")
MISSING=()
for repo in "${EXPANDED[@]}"; do silvae_unit_exists "$repo" || MISSING+=("$repo"); done
if [ "${#MISSING[@]}" -gt 0 ]; then
  red "拒绝建回灌：以下 ${#MISSING[@]} 个单元在 worker 目录里不存在: ${MISSING[*]}"
  echo  "  用 silvae units 查看可用单元。"
  exit 1
fi

DATE="$(date +%Y%m%d)"
TASK="resync-${TARGET}-${DATE}"
silvae_validate_task "$TASK" new || die "回灌任务名非法: $TASK"
if [ "$DRY" != 1 ]; then
  silvae_acquire_lock "$TASK"
  silvae_temp_file OUT
fi

FAIL=0; READY=0
hr; echo "回灌 $TASK   目标=${TARGET}（生产基线 → 测试类分支；分支 sync/<基线>-to-${TARGET}-${DATE}）"; hr
for repo in "${EXPANDED[@]}"; do
  w="$WORKER_DIR/$repo"
  base="$(base_of "$repo")"
  silvae_base_is_legal "$base" || { red "SKIP $repo: 基线 $base 不是 main/master"; FAIL=1; continue; }
  if [ "$DRY" != 1 ]; then
    g "$w" fetch --quiet origin "$base" 2>/dev/null || { red "SKIP $repo: fetch 基线 origin/$base 失败"; FAIL=1; continue; }
    g "$w" fetch --quiet origin "$TARGET" 2>/dev/null || { red "SKIP $repo: fetch origin/$TARGET 失败"; FAIL=1; continue; }
  fi
  g "$w" rev-parse --verify --quiet "refs/remotes/origin/$base" >/dev/null || { red "SKIP $repo: 缺少 origin/$base"; FAIL=1; continue; }
  g "$w" rev-parse --verify --quiet "refs/remotes/origin/$TARGET" >/dev/null || { red "SKIP $repo: 缺少 origin/$TARGET"; FAIL=1; continue; }
  base_sha="$(g "$w" rev-parse "refs/remotes/origin/$base")"
  target_sha="$(g "$w" rev-parse "refs/remotes/origin/$TARGET")"
  if g "$w" merge-base --is-ancestor "$base_sha" "$target_sha"; then
    dim "  SKIP $repo: origin/$base 已在 origin/$TARGET 历史里，无需回灌"; continue
  fi
  branch="sync/${base}-to-${TARGET}-${DATE}"
  if ! silvae_ref_is_safe "$branch"; then red "SKIP $repo: 回灌分支名非法 $branch"; FAIL=1; continue; fi
  if silvae_is_protected_for_unit "$repo" "$branch"; then red "SKIP $repo: 回灌分支撞受保护/客户交付分支 $branch"; FAIL=1; continue; fi
  dir="$(mrg_dir "$repo" "$TASK" "$TARGET")"
  echo "--- $repo  origin/$base@$base_sha → origin/$TARGET@$target_sha  分支 $branch"
  if [ "$DRY" = 1 ]; then
    echo "  DRY  $repo → $dir  (branch=$branch)"
    continue
  fi
  if [ -d "$dir" ]; then
    silvae_assert_context "$repo" "$TASK" "mrg-$TARGET" || { FAIL=1; continue; }
    cur="$SILVAE_ASSERTED_BRANCH"
    silvae_assert_clean "$dir" "$repo" "$TASK" || { red "SKIP $repo: 回灌工作树有未提交内容，先提交或 merge --abort"; FAIL=1; continue; }
    g "$w" merge-base --is-ancestor "$base_sha" "$cur" || {
      red "SKIP $repo: 旧回灌分支 $cur 不包含最新 origin/${base}，请先人工同步或重建"; FAIL=1; continue;
    }
    dim "  回灌工作树复用（分支 ${cur}）"
  else
    mkdir -p "$(dirname "$dir")" || { red "FAIL $repo: 无法创建父目录"; FAIL=1; continue; }
    if g "$w" rev-parse --verify --quiet "refs/heads/$branch" >/dev/null; then
      g "$w" merge-base --is-ancestor "$base_sha" "$branch" || {
        red "SKIP $repo: 已有分支 $branch 不包含最新 origin/${base}，拒绝复用"; FAIL=1; continue;
      }
      g "$w" worktree add -q "$dir" "$branch" 2>"$OUT" || { red "FAIL $repo: $(cat "$OUT")"; FAIL=1; continue; }
      silvae_record_branch "$TASK" "$repo" "mrg-$TARGET" "$branch" 0 || { red "FAIL $repo: 分支登记失败"; FAIL=1; continue; }
    else
      g "$w" worktree add -q -b "$branch" "$dir" "$base_sha" 2>"$OUT" || { red "FAIL $repo: $(cat "$OUT")"; FAIL=1; continue; }
      silvae_record_branch "$TASK" "$repo" "mrg-$TARGET" "$branch" 1 || { red "FAIL $repo: 分支登记失败"; FAIL=1; continue; }
    fi
  fi

  if (cd "$dir" && git merge --no-ff --no-commit "$target_sha" >"$OUT" 2>&1); then
    if g "$dir" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1; then
      green "  已暂存待提交（把 origin/$TARGET 合进回灌分支）"
      echo "      cd $dir && git commit -m \"merge origin/$TARGET into $branch\""
      READY=1
    else
      ahead="$(g "$dir" rev-list --count "origin/$TARGET..HEAD" 2>/dev/null || echo 0)"
      if [ "${ahead:-0}" -gt 0 ]; then
        green "  回灌分支就绪：相对 origin/$TARGET 有 $ahead 个提交（origin/$TARGET 已在分支历史里，无需再合）"
        READY=1
      else
        dim "  已是最新"
      fi
    fi
  else
    if [ -n "$(git -C "$dir" diff --name-only --diff-filter=U 2>/dev/null)" ]; then
      red "  有冲突："; git -C "$dir" diff --name-only --diff-filter=U | sed 's|^|      |'
      echo "      cd $dir 解冲突 → git add <显式文件> → 审查后显式 git commit"
      READY=1
    else
      red "  合并失败: $(tail -2 "$OUT" 2>/dev/null)"
    fi
    FAIL=1
  fi
done

if [ "$READY" = 1 ] && [ "$DRY" != 1 ]; then
  hr
  cat <<EOF
回灌工作区: $(task_root "$TASK")   （任务名 ${TASK}）
回灌分支就绪后（提交/推送都不由 silvae 自动执行）：
  git -C <回灌目录> add <显式文件> && git -C <回灌目录> commit（提交信息自拟）
  git -C <回灌目录> push -u origin <回灌分支>     # 任何 push 先问用户
  MR     ： <回灌分支> → origin/${TARGET}（回灌方向固定：主基线 → ${TARGET}）
完成后：silvae done $TASK --yes
EOF
fi
exit "$FAIL"
