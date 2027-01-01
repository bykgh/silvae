#!/usr/bin/env bash
# silvae-done.sh — 分类清理任务检出；本地状态/身份异常/remove 失败保留剩余现场
#   silvae done <任务> [--yes]
#   --yes 只豁免“未推送/未合并”告警，不豁免普通本地文件、真实工具目录或已修改配置
source "$(dirname "${BASH_SOURCE[0]}")/silvae.lib.sh"

# 构建产物允许随 worktree 删除；工具/配置仅在“软链”或“与 worker 相同的副本”时解出。
# 真实工具目录、修改过的配置和普通未跟踪文件继续阻断，绝不静默丢失。
silvae_done_scan_local() {
  local unit="$1" dir="$2" apply="$3" task="${4:-}" status line mark rel bad=0
  status="$(g "$dir" status --porcelain --ignored)" || return 1
  while IFS= read -r line; do
    mark="${line:0:2}"; case "$mark" in '??'|'!!') ;; *) continue;; esac
    rel="${line:3}"; rel="${rel%/}"
    if silvae_is_managed_nested_path "$dir" "$rel" "$task"; then
      [ "$apply" = 0 ] && dim "  整组检出豁免（本任务嵌套子单元检出）: $rel"
      if [ "$apply" = 1 ]; then
        red "  阻断: 嵌套子单元检出仍存在（应先移除子单元，再移除组根）: $rel"; bad=1
      fi
    elif silvae_is_build_path "$rel"; then
      if [ "$apply" = 1 ] && [ -L "$dir/$rel" ]; then silvae_unlink_link "$dir/$rel" || return 1; fi
      [ "$apply" = 1 ] || dim "  可重建构建产物允许清理: $rel"
    elif silvae_is_tool_path "$rel"; then
      if [ -L "$dir/$rel" ]; then
        [ "$apply" = 0 ] || silvae_unlink_link "$dir/$rel" || return 1
        dim "  解出工具软链（目标不动）: $rel"
      else
        red "  阻断: 工具路径是真实文件/目录，可能含本地状态，请先备份或人工清理: $rel"
        bad=1
      fi
    elif [ -L "$dir/$rel" ] && silvae_is_configured_local_path "$unit" "$rel"; then
      [ "$apply" = 0 ] || silvae_unlink_link "$dir/$rel" || return 1
      dim "  解出配置软链（目标不动）: $rel"
    elif silvae_is_unchanged_config_copy "$unit" "$dir" "$rel"; then
      [ "$apply" = 0 ] || silvae_unlink_link "$dir/$rel" || return 1
      dim "  移除与 worker 相同的配置副本: $rel"
    else
      red "  阻断: 未登记本地文件/已修改配置: $rel"
      bad=1
    fi
  done <<< "$status"
  return "$bad"
}

silvae_done_clear_port() {
  local task="$1" reg="$WORKTREE_DIR/.ports"
  [ -f "$reg" ] || return 0
  # .ports 读改写跨任务共享：与分配共用哨兵锁；tmp 用 mktemp 唯一命名 + 原子 mv（旧固定名有竞态）
  silvae_ports_lock || { yellow "  ! 端口清理跳过（分配锁长期被占用），登记将留有失活记录"; return 0; }
  local tmp; tmp="$(mktemp "${reg}.tmp.XXXXXX")" || { silvae_ports_unlock; return 0; }
  if awk -F '\t' -v t="$task" '$1!=t' "$reg" > "$tmp"; then
    mv "$tmp" "$reg"
  else
    rm -f "$tmp"
  fi
  silvae_ports_unlock
}

TASK="${1:-}"; shift || true
case "${TASK:-}" in -h|--help) echo "用法: silvae done <任务> [--yes]"; exit 0;; esac
YES=0; for a in "$@"; do [ "$a" = "--yes" ] && YES=1; done
[ -n "$TASK" ] || die "用法: silvae done <任务> [--yes]"
silvae_validate_task "$TASK" || die "非法任务名"
silvae_acquire_lock "$TASK"
silvae_temp_file ERR
ROOT="$(task_root "$TASK")"
if [ ! -d "$ROOT" ]; then
  silvae_task_policy_guard "$TASK" || die "策略已变化，拒绝注销旧任务，请先人工核对"
  silvae_task_customer_from_registry "$TASK" >/dev/null || die "没有这个任务的工作区或活动登记: $ROOT"
  ROOT_CANON="$(silvae_canonical_dir "$WORKTREE_DIR")/$TASK"
  for unit in $(silvae_units); do
    if silvae_has_worktree_under "$unit" "$ROOT_CANON"; then
      die "任务目录不存在，但 $unit 仍有该任务的 Git worktree 登记；先人工核查/prune，不能直接注销"
    fi
  done
  silvae_done_clear_port "$TASK" || die "无目录任务端口清理失败"
  silvae_forget_task "$TASK" || die "无目录任务客户登记清理失败"
  green "无目录任务已注销（没有文件被删除）"
  exit 0
fi
TARGETS="${SILVAE_TARGETS:-test develop pre master main deploy}"

UNITS=(); while IFS= read -r u; do
  [ -n "$u" ] || continue
  found=0
  [ -d "$(dev_dir "$u" "$TASK")" ] && found=1
  for t in $TARGETS; do [ -d "$(mrg_dir "$u" "$TASK" "$t")" ] && found=1; done
  [ "$found" = 1 ] && UNITS+=("$u")
done <<< "$(silvae_units)"
if [ "${#UNITS[@]}" -eq 0 ]; then
  extra="$(find "$ROOT" -mindepth 1 ! -type d -print -quit 2>/dev/null)" || die "无法检查空壳任务目录"
  [ -z "$extra" ] || die "任务没有任何检出，且存在文件/软链残留，拒绝自动删除: $extra"
  # 目录不在 ≠ 登记干净：防"目录被整体移走后空壳注销成孤儿登记"（流式现实）
  ROOT_CANON="$(silvae_canonical_dir "$WORKTREE_DIR")/$TASK"
  for unit in $(silvae_units); do
    if silvae_has_worktree_under "$unit" "$ROOT_CANON"; then
      die "任务目录下已无检出，但 $unit 仍有指向任务目录内的 Git worktree 登记（疑似目录被整体移走）；先人工核查/prune，不能直接注销"
    fi
  done
  find "$ROOT" -depth -type d -empty -delete 2>/dev/null || die "空壳目录清理失败: $ROOT"
  [ ! -d "$ROOT" ] || die "空壳目录仍存在: $ROOT"
  silvae_done_clear_port "$TASK" || die "空壳任务端口记录清理失败"
  silvae_forget_task "$TASK" || die "空壳任务客户登记清理失败"
  green "空壳任务已清理（没有 worktree，没有文件被删除）"
  exit 0
fi

# 登记完整性（整单元隐身 = 疑似目录被整体移走，拒绝注销——不留孤儿登记）。
# 只拦"整单元隐身"（dev 与全部 mrg 目录均缺失）；部分沙盘缺失属于上次 done 的合法部分移除，移除循环会跳过缺失目录。
BLOCK=0
for u in $(awk -F '\t' -v t="$TASK" '$1==t {last[$2]=$0} END {for (u in last) {n=split(last[u], f, "\t"); if (n>=6 && f[6]==1) print u}}' "$WORKTREE_DIR/.branches" 2>/dev/null | sort -u); do
  [ -n "$u" ] || continue
  any=0
  [ -d "$(dev_dir "$u" "$TASK")" ] && any=1
  for t in $TARGETS; do [ -d "$(mrg_dir "$u" "$TASK" "$t")" ] && any=1; done
  [ "$any" = 1 ] || { red "  阻断: 登记中的单元 $u 已整单元消失（dev 与全部沙盘目录均缺失）——疑似目录被整体移走，先人工核查/prune，不能直接注销"; BLOCK=1; }
done
[ "$BLOCK" = 0 ] || { red "有登记异常，拒绝清理"; exit 1; }
WARN=0
hr; echo "清理任务 ${TASK}（${#UNITS[@]} 个仓）"; hr
for repo in "${UNITS[@]}"; do
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    yellow "  注意: $repo 在 WORKTREE_DIR 之外还有 worktree（silvae 管不到，本次未处理）: $p"
  done <<< "$(silvae_stray_worktrees "$repo" 2>/dev/null)"
  for tree in dev $(for t in $TARGETS; do printf 'mrg-%s\n' "$t"; done); do
    case "$tree" in dev) dir="$(dev_dir "$repo" "$TASK")";; *) dir="$(mrg_dir "$repo" "$TASK" "${tree#mrg-}")";; esac
    [ -d "$dir" ] || continue
    if ! silvae_assert_context "$repo" "$TASK" "$tree"; then
      red "  阻断: 分支/仓身份异常，拒绝自动清理 $dir"; BLOCK=1; continue
    fi
    br="$SILVAE_ASSERTED_BRANCH"
    d="$(tracked_dirty "$dir")"; u="$(untracked_n "$dir")"; i="$(ignored_n "$dir")"
    echo "--- $repo  ${dir#$ROOT/}  ($br, tracked=$d untracked=$u ignored=$i)"
    if ! silvae_assert_clean "$dir" "$repo" "$TASK" || ! silvae_done_scan_local "$repo" "$dir" 0 "$TASK"; then
      red "  阻断: 本地内容未清理；--yes 不豁免普通本地文件、真实工具目录或已修改配置"
      BLOCK=1; continue
    fi
    if g "$dir" rev-parse --verify --quiet '@{u}' >/dev/null; then
      ahead="$(g "$dir" rev-list --count '@{u}..HEAD' 2>/dev/null || echo 0)"
      [ "$ahead" = 0 ] || { yellow "  告警: $ahead 个提交未推送"; WARN=1; }
    else
      yellow "  告警: 分支没有上游/从未推送"; WARN=1
    fi
    if [ "$tree" = dev ]; then
      base="$(silvae_base_for "$repo" "$TASK")"
      if silvae_base_is_legal_for_task "$repo" "$TASK" "$base" && g "$dir" rev-parse --verify --quiet "origin/$base" >/dev/null; then
        c="$(g "$dir" rev-list --count "origin/$base..HEAD" 2>/dev/null || echo 0)"
        [ "$c" = 0 ] || { yellow "  告警: 距 origin/$base 还有 $c 个提交（可能未合并）"; WARN=1; }
      else
        yellow "  告警: 无法核验生产基线"; WARN=1
      fi
    fi
  done
done

hr
[ "$BLOCK" = 0 ] || { red "有本地内容或身份异常，拒绝清理"; exit 1; }
if [ "$WARN" = 1 ] && [ "$YES" != 1 ]; then yellow "有未推送/未合并告警，确认请加 --yes"; exit 1; fi

FAILED=0
# 整组检出的子单元目录嵌在组根仓工作树内：移除必须子仓先、组根后（倒序遍历）
for ((ri=${#UNITS[@]}-1; ri>=0; ri--)); do
  repo="${UNITS[$ri]}"
  # 先清沙盘，后清 dev。
  for tree in $(for t in $TARGETS; do printf 'mrg-%s\n' "$t"; done) dev; do
    case "$tree" in dev) dir="$(dev_dir "$repo" "$TASK")";; *) dir="$(mrg_dir "$repo" "$TASK" "${tree#mrg-}")";; esac
    [ -d "$dir" ] || continue
    silvae_assert_context "$repo" "$TASK" "$tree" || { FAILED=1; continue; }
    br="$SILVAE_ASSERTED_BRANCH"
    if ! silvae_assert_clean "$dir" "$repo" "$TASK" || ! silvae_done_scan_local "$repo" "$dir" 1 "$TASK"; then
      red "  并发/状态变化或本地状态需人工处理：停止移除 $dir"; FAILED=1; continue
    fi
    owned=0; silvae_branch_owned "$TASK" "$repo" "$tree" && owned=1
    if g "$WORKER_DIR/$repo" worktree remove "$dir" 2>"$ERR"; then
      green "  已移除 ${dir#$ROOT/}"
      if [ "$owned" = 1 ] && ! silvae_is_protected_for_unit "$repo" "$br"; then
        g "$WORKER_DIR/$repo" branch -d "$br" >/dev/null 2>&1 \
          && green "  已删除 silvae 创建的分支 $br" \
          || yellow "  分支 $br 保留（未合并或 Git 拒绝删除）"
      else
        dim "  保留非 silvae 创建/既有分支 $br"
      fi
      silvae_forget_branch "$TASK" "$repo" "$tree" "$br" || yellow "  分支登记清理失败: $repo $tree"
    else
      red "  移除失败，保留任务现场: $(cat "$ERR")"
      FAILED=1
    fi
  done
done

[ "$FAILED" = 0 ] || { red "部分 worktree 移除失败；不 prune、不清端口、不递归删目录"; exit 1; }
for repo in "${UNITS[@]}"; do g "$WORKER_DIR/$repo" worktree prune || exit 1; done

# 只删除空目录；任何残留文件都会使根目录保留并非零退出。
find "$ROOT" -depth -type d -empty -delete 2>/dev/null || { red "空目录清理失败，保留 $ROOT"; exit 1; }
if [ -d "$ROOT" ]; then
  red "任务目录仍有残留文件，未删除: $ROOT"; exit 1
fi

silvae_done_clear_port "$TASK" || exit 1
silvae_forget_task "$TASK" || exit 1
dim "  已从端口及任务客户登记中移除（如有）"
green "清理完成"
