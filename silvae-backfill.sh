#!/usr/bin/env bash
# silvae-backfill.sh — 看/搬沙盘解冲突时额外写的代码；搬运只应用并暂存，不自动提交
#   silvae backfill <任务> <test|develop|pre|master|main|deploy> [--unit <组/仓>]
#   silvae backfill <任务> <目标> --unit <组/仓> --pick <SHA>（接受短 SHA，自动展开）
source "$(dirname "${BASH_SOURCE[0]}")/silvae.lib.sh"

case "${1:-}" in -h|--help) echo "用法: silvae backfill <任务> <目标> [--unit <组/仓>] [--pick <SHA>]（接受短 SHA，自动展开）"; exit 0;; esac
TASK="${1:-}"; TARGET="${2:-}"; shift 2 2>/dev/null || true
[ -n "$TASK" ] && [ -n "$TARGET" ] || die "用法: silvae backfill <任务> <目标> [--unit <组/仓>] [--pick <SHA>]（接受短 SHA，自动展开）"
silvae_validate_task "$TASK" || die "非法任务名"
silvae_validate_target "$TARGET" || die "非法目标分支"
UNIT=""; PICK=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) echo "用法: silvae backfill <任务> <目标> [--unit <组/仓>] [--pick <SHA>]（接受短 SHA，自动展开）"; exit 0;;
    --unit) [ $# -ge 2 ] || die "--unit 缺少参数"; UNIT="$2"; shift 2;;
    --pick) [ $# -ge 2 ] || die "--pick 缺少参数"; [ -z "$PICK" ] || die "--pick 只能指定一次"; PICK="$2"; shift 2;;
    *) die "未知参数 $1";;
  esac
done
if [ -n "$PICK" ]; then
  [ -n "$UNIT" ] || die "--pick 必须同时指定 --unit，禁止把同一 SHA 批量应用到多个仓"
fi
[ -z "$UNIT" ] || silvae_unit_exists "$UNIT" || die "单元不存在或路径非法: $UNIT"
silvae_acquire_lock "$TASK"
silvae_temp_file OUT

UNITS=(); while IFS= read -r u; do
  [ -n "$u" ] || continue
  [ -z "$UNIT" ] || [ "$u" = "$UNIT" ] || continue
  [ -d "$(mrg_dir "$u" "$TASK" "$TARGET")" ] && UNITS+=("$u")
done <<< "$(silvae_units)"
[ "${#UNITS[@]}" -gt 0 ] || die "任务 $TASK 没有匹配的 mrg-$TARGET 沙盘"

FAIL=0
for repo in "${UNITS[@]}"; do
  silvae_assert_context "$repo" "$TASK" dev || { FAIL=1; continue; }
  dev="$(dev_dir "$repo" "$TASK")"; FEAT="$SILVAE_ASSERTED_BRANCH"; FEAT_SHA="$(g "$dev" rev-parse HEAD)"
  silvae_assert_context "$repo" "$TASK" "mrg-$TARGET" || { FAIL=1; continue; }
  w="$WORKER_DIR/$repo"; MRG="$SILVAE_ASSERTED_BRANCH"
  TARGET_REF="$(silvae_resolve_target "$repo" "$TASK" "$TARGET")" || { FAIL=1; continue; }
  g "$w" fetch --quiet origin "$TARGET_REF" 2>/dev/null || { red "SKIP $repo: fetch origin/$TARGET_REF 失败"; FAIL=1; continue; }
  TARGET_SHA="$(g "$w" rev-parse --verify "refs/remotes/origin/$TARGET_REF" 2>/dev/null)" || { red "SKIP $repo: 缺少 origin/$TARGET_REF"; FAIL=1; continue; }
  g "$w" merge-base --is-ancestor "$TARGET_SHA" "$MRG" || { red "SKIP $repo: 沙盘不包含最新目标，先处理过期沙盘"; FAIL=1; continue; }

  ids="$(g "$w" log --format=%H --no-merges "$MRG" --not "$FEAT_SHA" "$TARGET_SHA" 2>/dev/null)"
  cand="$(g "$w" log --oneline --no-merges "$MRG" --not "$FEAT_SHA" "$TARGET_SHA" 2>/dev/null)"
  hr; echo "$repo  $MRG 里 $FEAT 没有的额外提交："
  if [ -z "$cand" ]; then dim "  （无）"; [ -z "$PICK" ] || FAIL=1; continue; fi
  echo "$cand" | sed 's|^|  |'
  [ -n "$PICK" ] || continue

  silvae_assert_clean "$dev" "$repo" "$TASK" || { FAIL=1; continue; }
  BASE="$(silvae_base_for "$repo" "$TASK")" || { FAIL=1; continue; }
  g "$w" fetch --quiet origin "$BASE" 2>/dev/null || { red "SKIP $repo: fetch 基线 origin/$BASE 失败"; FAIL=1; continue; }
  silvae_assert_task_history "$repo" "$TASK" "$FEAT_SHA" "$BASE" || { FAIL=1; continue; }
  PICK="$(silvae_resolve_pick_sha "$w" "$PICK")" || { red "  $repo: ${SILVAE_RESOLVE_SHA_ERR}"; FAIL=1; continue; }
  printf '%s\n' "$ids" | grep -qx "$PICK" || { red "  拒绝回填：$PICK 不在本仓候选集"; FAIL=1; continue; }
  if (cd "$dev" && git cherry-pick -n "$PICK" >"$OUT" 2>&1); then
    green "  已应用并暂存 ${PICK}，未提交；请审查 git diff --cached 后显式 commit"
  else
    red "  回填失败: $(tail -2 "$OUT" 2>/dev/null)"
    red "  工作树可能处于冲突/部分应用状态，请人工检查，不要继续批量操作"
    FAIL=1
  fi
done
exit "$FAIL"
