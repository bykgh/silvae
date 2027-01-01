#!/usr/bin/env bash
# silvae-mrg.sh — 建合并沙盘 / MR 合并分支：从固定目标提交检出 + 合入固定开发提交（不提交、不推送）
#   silvae mrg <任务> <test|develop|pre|master|main|deploy> [单元...] [--allow-test-exception|--confirm-production]
#   silvae mrg <任务> <目标> --branch <分支名> [--pick <SHA>]... [单元...]（接受短 SHA，自动展开）
#     --branch：合并分支用指定名字（如 <任务>_to_<目标>；test/develop/pre 目标不再要求 --allow-test-exception）
#     --pick  ：把这几个 dev 分支上的提交 cherry-pick -n 到合并分支（不合并整个 dev HEAD；只暂存）
source "$(dirname "${BASH_SOURCE[0]}")/silvae.lib.sh"

TASK=""; TARGET=""; REPOS=(); ACK_TEST=0; ACK_PROD=0; BRANCH=""; PICKS=()
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) echo "用法: silvae mrg <任务> <目标> [--branch <名>] [--pick <SHA>]... [单元...] [--allow-test-exception|--confirm-production]"; exit 0;;
    --allow-test-exception) ACK_TEST=1; shift;;
    --confirm-production) ACK_PROD=1; shift;;
    --branch) [ $# -ge 2 ] || die "--branch 缺少参数"; BRANCH="$2"; shift 2;;
    --pick) [ $# -ge 2 ] || die "--pick 缺少参数"; PICKS+=("$2"); shift 2;;
    -*) die "未知选项 $1";;
    *) if [ -z "$TASK" ]; then TASK="$1"; elif [ -z "$TARGET" ]; then TARGET="$1"; else REPOS+=("$1"); fi; shift;;
  esac
done
[ -n "$TASK" ] && [ -n "$TARGET" ] || die "用法: silvae mrg <任务> <目标> [--branch <名>] [--pick <SHA>]... [单元...] [--allow-test-exception|--confirm-production]（--pick 接受短 SHA，自动展开）"
silvae_validate_task "$TASK" || die "非法任务名"
silvae_validate_target "$TARGET" || die "非法目标分支"
if [ -n "$BRANCH" ] && ! silvae_ref_is_safe "$BRANCH"; then die "非法分支名: $BRANCH"; fi
case "$TARGET" in
  main|master|deploy) [ "$ACK_PROD" = 1 ] || die "生产/客户交付沙盘或合并分支必须先完成五要素确认，确认后重跑并显式加 --confirm-production";;
  *) if [ -z "$BRANCH" ]; then [ "$ACK_TEST" = 1 ] || die "test/develop/pre 例外沙盘仅限主基线回灌后仍冲突；确认例外条件后加 --allow-test-exception（建 MR 合并分支用 --branch <名>）"; fi;;
esac
if [ "$TARGET" = deploy ] && [ "$(silvae_task_customer "$TASK")" = - ]; then die "deploy 仅用于已绑定客户的任务"; fi
silvae_acquire_lock "$TASK"
silvae_temp_file ERR
silvae_temp_file OUT

AUTO=0
if [ "${#REPOS[@]}" -eq 0 ]; then
  AUTO=1
  REPOS=(); while IFS= read -r r; do [ -n "$r" ] && REPOS+=("$r"); done < <(silvae_units_for_task "$TASK")
fi
[ "${#REPOS[@]}" -gt 0 ] || die "工作项 $TASK 没有 dev 检出"
MRG="${BRANCH:-$MRG_PREFIX/$TASK-$TARGET}"

FAIL=0; READY=0
hr; echo "合并沙盘 $TASK   逻辑目标=$TARGET   分支=${MRG}（物理目标逐仓解析）"; hr
for repo in "${REPOS[@]}"; do
  silvae_assert_context "$repo" "$TASK" dev || { FAIL=1; continue; }
  dev="$(dev_dir "$repo" "$TASK")"; w="$WORKER_DIR/$repo"; FEAT="$SILVAE_ASSERTED_BRANCH"
  silvae_assert_clean "$dev" "$repo" "$TASK" || { red "SKIP $repo: dev 必须先提交/清理，未提交内容不会进入沙盘"; FAIL=1; continue; }
  TARGET_REF="$(silvae_resolve_target "$repo" "$TASK" "$TARGET")" || { FAIL=1; continue; }
  if silvae_is_protected_for_unit "$repo" "$MRG"; then
    red "SKIP $repo: 沙盘分支撞上受保护/客户交付分支 $MRG"; FAIL=1; continue
  fi
  FEAT_SHA="$(g "$dev" rev-parse HEAD)"
  BASE="$(silvae_base_for "$repo" "$TASK")" || { FAIL=1; continue; }
  g "$w" fetch --quiet origin "$BASE" 2>/dev/null || { red "SKIP $repo: fetch 基线 origin/$BASE 失败"; FAIL=1; continue; }
  silvae_assert_task_history "$repo" "$TASK" "$FEAT_SHA" "$BASE" || { FAIL=1; continue; }

  if [ "$AUTO" = 1 ]; then
    silvae_dev_is_changed "$repo" "$TASK"; changed_rc=$?
    case "$changed_rc" in
      1) dim "  SKIP $repo: 相对开发基线无净改动"; continue;;
      2) red "SKIP $repo: 无法判断是否相对开发基线有改动"; FAIL=1; continue;;
    esac
  fi

  dir="$(mrg_dir "$repo" "$TASK" "$TARGET")"
  g "$w" fetch --quiet origin "$TARGET_REF" 2>/dev/null || { red "SKIP $repo: fetch origin/$TARGET_REF 失败"; FAIL=1; continue; }
  g "$w" rev-parse --verify --quiet "refs/remotes/origin/$TARGET_REF" >/dev/null || { red "SKIP $repo: 没有 origin/$TARGET_REF"; FAIL=1; continue; }
  TARGET_SHA="$(g "$w" rev-parse "refs/remotes/origin/$TARGET_REF")"
  echo "--- $repo  source=$FEAT@$FEAT_SHA target=origin/$TARGET_REF@$TARGET_SHA logical=$TARGET"

  CUR="$MRG"
  if [ -d "$dir" ]; then
    silvae_assert_context "$repo" "$TASK" "mrg-$TARGET" || { FAIL=1; continue; }
    CUR="$SILVAE_ASSERTED_BRANCH"
    if [ -n "$BRANCH" ] && [ "$CUR" != "$BRANCH" ]; then
      red "SKIP $repo: 已有沙盘分支是 ${CUR}，与 --branch $BRANCH 不符（先处理旧沙盘或换名）"; FAIL=1; continue
    fi
    silvae_assert_clean "$dir" "$repo" "$TASK" || { red "SKIP $repo: 旧沙盘有未提交内容，先提交或 merge --abort"; FAIL=1; continue; }
    g "$w" merge-base --is-ancestor "$TARGET_SHA" "$CUR" || {
      red "SKIP $repo: 旧沙盘不包含最新目标 ${TARGET_SHA}，请先人工同步或重建"; FAIL=1; continue;
    }
    dim "  沙盘身份与目标新鲜度校验通过，再合一次"
  else
    mkdir -p "$(dirname "$dir")" || { red "FAIL $repo: 无法创建父目录"; FAIL=1; continue; }
    if g "$w" rev-parse --verify --quiet "refs/heads/$MRG" >/dev/null; then
      g "$w" merge-base --is-ancestor "$TARGET_SHA" "$MRG" || {
        red "SKIP $repo: 已有 $MRG 不包含最新目标，拒绝复用"; FAIL=1; continue;
      }
      g "$w" worktree add -q "$dir" "$MRG" 2>"$ERR" || { red "FAIL $repo: $(cat "$ERR")"; FAIL=1; continue; }
      silvae_record_branch "$TASK" "$repo" "mrg-$TARGET" "$MRG" 0 || { red "FAIL $repo: 分支登记失败"; FAIL=1; continue; }
    else
      g "$w" worktree add -q -b "$MRG" "$dir" "$TARGET_SHA" 2>"$ERR" || { red "FAIL $repo: $(cat "$ERR")"; FAIL=1; continue; }
      silvae_record_branch "$TASK" "$repo" "mrg-$TARGET" "$MRG" 1 || { red "FAIL $repo: 分支登记失败"; FAIL=1; continue; }
    fi
  fi
  dim "  合入分支: $CUR"

  if [ "${#PICKS[@]}" -gt 0 ]; then
    pick_bad=0
    PICKS_FULL=()
    for _raw in "${PICKS[@]}"; do
      _full="$(silvae_resolve_pick_sha "$w" "$_raw")" || { red "  $repo: ${SILVAE_RESOLVE_SHA_ERR}"; pick_bad=1; break; }
      PICKS_FULL+=("$_full")
    done
    if [ "$pick_bad" = 1 ]; then FAIL=1; continue; fi
    for _sha in "${PICKS_FULL[@]}"; do
      if ! g "$dev" merge-base --is-ancestor "$_sha" "$FEAT_SHA"; then
        red "  --pick $_sha 不在开发分支历史里"; pick_bad=1; break
      fi
      if g "$w" merge-base --is-ancestor "$_sha" "$TARGET_SHA"; then
        red "  --pick $_sha 已在目标分支历史里，无需搬运"; pick_bad=1; break
      fi
      if (cd "$dir" && git cherry-pick -n "$_sha" >"$OUT" 2>&1); then
        dim "  cherry-pick -n $_sha"
      else
        if [ -n "$(git -C "$dir" diff --name-only --diff-filter=U 2>/dev/null)" ]; then
          red "  cherry-pick 有冲突："; git -C "$dir" diff --name-only --diff-filter=U | sed 's|^|      |'
          echo "      cd $dir 解冲突 → git add <显式文件> → 审查后显式 git commit"
          READY=1
        else
          red "  cherry-pick 失败: $(tail -2 "$OUT" 2>/dev/null)"
        fi
        pick_bad=1; break
      fi
    done
    if [ "$pick_bad" = 1 ]; then
      FAIL=1
      dim "  工作树保留在 ${dir}（前面成功的 pick 已暂存），请人工检查"
      continue
    fi
    if g "$dir" diff --cached --quiet 2>/dev/null && g "$dir" diff --quiet 2>/dev/null; then
      dim "  已是最新"
    else
      green "  已 cherry-pick 并暂存（未提交）"
      echo "      cd $dir && git commit（提交信息自拟）"
      READY=1
    fi
    continue
  fi

  if (cd "$dir" && git merge --no-ff --no-commit "$FEAT_SHA" >"$OUT" 2>&1); then
    if git -C "$dir" diff --cached --quiet 2>/dev/null && git -C "$dir" diff --quiet 2>/dev/null; then
      dim "  已是最新"
    else
      green "  无冲突，已暂存待提交"
      echo "      cd $dir && git commit -m \"merge $FEAT into $TARGET_REF\""
      READY=1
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

if [ "$READY" = 1 ]; then
  hr
  cat <<EOF
沙盘就绪后（提交/推送都不由 silvae 自动执行）：
  git -C <沙盘目录> push -u origin <合入分支>     # 任何 push 先问用户（分支名见上面每仓“合入分支”）
  MR     ： <合入分支> → 上方逐仓 target 指定的物理分支（逻辑目标 ${TARGET}）
EOF
  case "$TARGET" in
    main|master|deploy) echo "生产/客户交付 MR 合入前仍须重新核对五要素及最新 source/target SHA；--confirm-production 不是远端合并授权。";;
    *) echo "注意：这是测试环境例外沙盘，汇报必须注明；不能据此省略主基线回灌。";;
  esac
fi
exit "$FAIL"
