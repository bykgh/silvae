#!/usr/bin/env bash
# silvae-new.sh — 为一个工作项建开发工作区（整组：命中 SILVAE_FULL_GROUPS 的组会把组根 + 全部子仓一起检入）
#   silvae new <任务> <单元...>     例: silvae new DEMO-142-订单导出CSV silvae/app silvae/lib
#   silvae new <任务> --all --yes
#   选项: --customer <客户标识>  --no-fetch  --dry-run
source "$(dirname "${BASH_SOURCE[0]}")/silvae.lib.sh"

TASK=""; REPOS=(); DO_FETCH=1; DRY=0; ALL=0; YES=0; CUSTOMER="-"
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help)  echo "用法: silvae new <任务> <单元...> | --all --yes | --units"; echo "选项: --customer <客户>  --no-fetch  --dry-run  --yes"; exit 0;;
    --units)    silvae_units | sed 's|^|  |'; exit 0;;
    --customer) [ $# -ge 2 ] || die "--customer 缺少参数"; CUSTOMER="$2"; shift 2;;
    --all)      ALL=1; shift;;
    --yes)      YES=1; shift;;
    --no-fetch) DO_FETCH=0; shift;;
    --dry-run)  DRY=1; shift;;
    -*)         die "未知选项 $1";;
    *)          if [ -z "$TASK" ]; then TASK="$1"; else REPOS+=("$1"); fi; shift;;
  esac
done

if [ "$ALL" = 1 ]; then
  REPOS=(); while IFS= read -r r; do [ -n "$r" ] && REPOS+=("$r"); done < <(silvae_dispatchable_units)
  [ "$YES" = 1 ] || die "--all 会建 ${#REPOS[@]} 个仓的检出，确认请加 --yes"
fi
[ -n "$TASK" ] || die "用法: silvae new <任务> <单元...> | --all --yes | --units"
silvae_validate_task "$TASK" new || die "拒绝使用该任务名"
[ "${#REPOS[@]}" -gt 0 ] || die "没指定单元"

EXPANDED=(); while IFS= read -r u; do [ -n "$u" ] && EXPANDED+=("$u"); done < <(silvae_expand_units "${REPOS[@]}")
# 动手之前先核对全部单元名：有不存在的就直接拒绝，不登记任务、不分配端口（否则会留下没有检出对应的空登记）。
MISSING=()
for repo in "${EXPANDED[@]}"; do silvae_unit_exists "$repo" || MISSING+=("$repo"); done
if [ "${#MISSING[@]}" -gt 0 ]; then
  red "拒绝建任务：以下 ${#MISSING[@]} 个单元在 worker 目录里不存在: ${MISSING[*]}"
  echo  "  用 silvae units 查看可用单元；单元路径是相对 worker 目录的，例如 <组>/<仓>。"
  exit 1
fi
if [ "${#EXPANDED[@]}" -eq 0 ]; then die "没有可处理的单元（指定的是被排除的组根，或整组配置为空）"; fi
if [ "$CUSTOMER" != - ]; then
  for repo in "${EXPANDED[@]}"; do silvae_policy "$repo" "$CUSTOMER" >/dev/null || die "单元 $repo 未登记客户 $CUSTOMER 的交付策略"; done
fi
if [ "$DRY" = 1 ]; then
  silvae_bind_task "$TASK" "$CUSTOMER" 1
  PORT="<dry-run 不分配>"
else
  silvae_acquire_lock "$TASK"
  silvae_bind_task "$TASK" "$CUSTOMER" 0
  silvae_temp_file ERR
  PORT="$(port_for_task "$TASK")"
fi
BRANCH="${FEAT_PREFIX}$TASK"
hr; echo "工作项 $TASK   分支 $BRANCH   客户 $CUSTOMER   端口 $PORT"; hr
if [ "${#EXPANDED[@]}" -gt "${#REPOS[@]}" ]; then
  dim "  整组检出：${#REPOS[@]} → ${#EXPANDED[@]} 个仓（命中 SILVAE_FULL_GROUPS：组根 + 全部子仓）"
fi

FAIL=0
for repo in "${EXPANDED[@]}"; do
  silvae_unit_exists "$repo" || { red "SKIP $repo: 单元不存在"; FAIL=1; continue; }
  d="$WORKER_DIR/$repo"; base="$(silvae_base_for "$repo" "$TASK")" || { FAIL=1; continue; }; dir="$(dev_dir "$repo" "$TASK")"
  if ! silvae_base_is_legal_for_task "$repo" "$TASK" "$base"; then
    red "SKIP $repo: 基线 $base 未通过默认 main/master 或客户策略校验"; FAIL=1; continue
  fi
  if [ -e "$dir" ]; then yellow "SKIP $repo: 目录已存在 $dir"; continue; fi

  # 整组上下文仓允许 worker 有已跟踪改动；真正要改的仓要求干净。检出的 worktree 本身并非权限只读。
  n="$(tracked_dirty "$d")"
  if [ "$n" -gt 0 ]; then
    case " ${REPOS[*]} " in
      *" $repo "*) red "SKIP $repo: 主仓有 $n 处已跟踪改动，先处理"; FAIL=1; continue;;
      *) yellow "  ! $repo 有 $n 处改动，只作整组上下文检出；mrg 自动跳过无净改动仓";;
    esac
  fi
  if silvae_is_protected_for_unit "$repo" "$BRANCH"; then red "SKIP $repo: 任务分支撞上受保护/客户交付分支 $BRANCH"; FAIL=1; continue; fi
  if has_worktree_branch "$repo" "$BRANCH"; then red "SKIP $repo: 分支 $BRANCH 已被其它检出占用"; FAIL=1; continue; fi

  if [ "$DO_FETCH" = 1 ]; then
    g "$d" fetch --quiet origin "$base" 2>/dev/null || { red "SKIP $repo: fetch origin/$base 失败，拒绝使用旧基线"; FAIL=1; continue; }
  fi
  start="origin/$base"
  g "$d" rev-parse --verify --quiet "refs/remotes/origin/$base" >/dev/null || { red "SKIP $repo: 缺少 $start"; FAIL=1; continue; }

  if [ "$DRY" = 1 ]; then echo "  DRY  $repo → $dir  ($start)"; continue; fi
  mkdir -p "$(dirname "$dir")" || { red "FAIL $repo: 无法创建父目录"; FAIL=1; continue; }
  if g "$d" rev-parse --verify --quiet "refs/heads/$BRANCH" >/dev/null; then
    g "$d" merge-base --is-ancestor "$start" "$BRANCH" || {
      red "SKIP $repo: 已有分支 ${BRANCH} 不包含最新 ${start}，拒绝复用旧/外来基线"; FAIL=1; continue;
    }
    silvae_assert_task_history "$repo" "$TASK" "$BRANCH" "$base" || { FAIL=1; continue; }
    dim "  INHERIT $repo: 复用已有分支，含 $(g "$d" rev-list --count "$start..$BRANCH" 2>/dev/null || echo "?") 个未推送提交"
    g "$d" worktree add -q "$dir" "$BRANCH" 2>"$ERR" || { red "FAIL $repo: $(cat "$ERR")"; FAIL=1; continue; }
    silvae_record_branch "$TASK" "$repo" dev "$BRANCH" 0 || { red "FAIL $repo: 分支登记失败"; FAIL=1; continue; }
  else
    g "$d" worktree add -q -b "$BRANCH" "$dir" "$start" 2>"$ERR" || { red "FAIL $repo: $(cat "$ERR")"; FAIL=1; continue; }
    silvae_record_branch "$TASK" "$repo" dev "$BRANCH" 1 || { red "FAIL $repo: 分支登记失败"; FAIL=1; continue; }
  fi
  green "  OK   $repo"
  carry_local_files "$repo" "$dir" || { red "FAIL $repo: 本地文件搬运失败"; FAIL=1; continue; }
  silvae_link_local_tools "$repo" "$dir" || { red "FAIL $repo: 本地工具软链创建失败"; FAIL=1; continue; }
done

hr
if [ "$FAIL" = 1 ]; then yellow "有仓未建成功，见上面红行"; exit 1; fi
cat <<EOF
任务根目录: $(task_root "$TASK")
开发树    : $(dev_tree "$TASK")
端口      : ${PORT}（前端 dev server 用）
下一步    : cd $(dev_dir "${EXPANDED[0]}" "$TASK")；每个要改的仓各起一个 Claude Code
EOF
exit 0
