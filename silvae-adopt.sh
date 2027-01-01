#!/usr/bin/env bash
# silvae-adopt.sh — 把进行中的特性分支从旧检出迁到 worktree；源目录只读
#   silvae adopt [--customer <客户>] [--dry-run] <任务> <源仓库目录>
# 环境分支、同名不同 SHA、任一搬运失败均立即停止，不猜测、不继续。
source "$(dirname "${BASH_SOURCE[0]}")/silvae.lib.sh"

TASK=""; SRC=""; DRY=0; CUSTOMER="-"
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) echo "用法: silvae adopt [--dry-run] [--customer <客户>] <任务> <源目录>"; exit 0;;
    --dry-run) DRY=1; shift;;
    --customer) [ $# -ge 2 ] || die "--customer 缺少参数"; CUSTOMER="$2"; shift 2;;
    -*) die "未知选项 $1";;
    *) if [ -z "$TASK" ]; then TASK="$1"; elif [ -z "$SRC" ]; then SRC="$1"; else die "多余位置参数 $1"; fi; shift;;
  esac
done
[ -n "$TASK" ] && [ -n "$SRC" ] || die "用法: silvae adopt [--dry-run] <任务> <源仓库目录>"
silvae_validate_task "$TASK" new || die "拒绝使用该任务名"
silvae_acquire_lock "$TASK"
silvae_bind_task "$TASK" "$CUSTOMER" "$DRY"
SRC="$(cd "$SRC" 2>/dev/null && pwd)" || die "源目录不存在或不可读"
g "$SRC" rev-parse --git-dir >/dev/null 2>&1 || die "不是 git 仓: $SRC"

BR="$(g "$SRC" symbolic-ref --short HEAD 2>/dev/null || true)"
HEAD_SHA="$(g "$SRC" rev-parse HEAD)"
if [ -n "$BR" ] && silvae_is_protected_branch "$BR"; then
  die "源目录当前是受保护分支 ${BR}，拒绝迁入 dev；请先从合法 main/master 基线整理出特性分支"
fi

# 1) 用 remote 或受控路径映射反查单元
URL="$(g "$SRC" remote get-url origin 2>/dev/null || true)"
UNIT=""
if [ -n "$URL" ]; then
  while IFS= read -r u; do
    [ -n "$u" ] || continue
    [ "$(g "$WORKER_DIR/$u" remote get-url origin 2>/dev/null || true)" = "$URL" ] && { UNIT="$u"; break; }
  done <<< "$(silvae_dispatchable_units)"
fi
if [ -z "$UNIT" ] && [ -n "${SILVAE_ADOPT_PATH_MAP:-}" ]; then
  # 回退 1：用户配置的路径映射（<旧前缀>=<新前缀>，空替换 = 去前缀；见 examples/config.sh）
  rel="${SRC#"$HOME"/}"
  for rule in $SILVAE_ADOPT_PATH_MAP; do
    from="${rule%%=*}"; to="${rule#*=}"
    case "$rel" in "$from"/*) rel="$to${rel#"$from"/}";; esac
  done
  if [ -n "$rel" ] && silvae_unit_exists "$rel"; then UNIT="$rel"; fi
fi
if [ -z "$UNIT" ]; then
  # 回退 2：源目录 basename 与单元 basename 唯一同名时反查
  base="$(basename "$SRC")"; hits=""
  while IFS= read -r u; do
    if [ "$(basename "$u")" = "$base" ]; then
      [ -z "$hits" ] && hits="$u" || hits="$hits $u"
    fi
  done <<< "$(silvae_dispatchable_units)"
  n="$(printf '%s\n' $hits | awk 'NF{n++} END{print n+0}')"
  if [ "$n" -eq 1 ]; then UNIT="$hits"; fi
fi
[ -n "$UNIT" ] || die "找不到对应单元；先 silvae units 看看（源: ${SRC}）"
if [ -n "$BR" ] && silvae_is_delivery_branch "$UNIT" "$BR"; then
  die "源目录当前是登记的客户交付/测试分支 ${BR}，拒绝迁入 dev"
fi
if [ "$CUSTOMER" = - ]; then
  ADOPT_BASE="$(base_of "$UNIT")"
  silvae_base_is_legal "$ADOPT_BASE" || die "默认 adopt 基线非法: $ADOPT_BASE"
else
  ADOPT_BASE="$(silvae_policy_base_for "$UNIT" "$CUSTOMER")" || die "单元 $UNIT 未登记客户 $CUSTOMER 策略"
  [ -n "$BR" ] || die "客户 adopt 只支持已命名特性分支；detached 源请先建特性分支"
fi
if [ "$DRY" != 1 ]; then
  g "$WORKER_DIR/$UNIT" fetch --quiet origin "$ADOPT_BASE" || die "adopt 基线 fetch 失败: $ADOPT_BASE"
fi
g "$WORKER_DIR/$UNIT" rev-parse --verify --quiet "refs/remotes/origin/$ADOPT_BASE" >/dev/null || die "缺少 origin/$ADOPT_BASE"

W="$WORKER_DIR/$UNIT"; DIR="$(dev_dir "$UNIT" "$TASK")"
hr; echo "迁移进行中的活"; hr
echo "源目录 : $SRC"
echo "分支   : ${BR:-<detached $HEAD_SHA>}"
echo "单元   : $UNIT   (remote: ${URL:-<无>})   客户: $CUSTOMER"
echo "目标   : $DIR"
[ "$DRY" = 1 ] && dim "  (dry-run：下面只打印，不执行)"
echo "源脏   : $(tracked_dirty "$SRC") 处已跟踪 / $(untracked_n "$SRC") 个未跟踪"
[ -d "$DIR" ] && die "目标已存在：${DIR}（已迁移过，或换个任务名）"

# 2) 分支拿进 worker。同名不同 SHA 必须停下，绝不能换基线后仍应用补丁。
if [ -n "$BR" ]; then
  LOCAL_SHA="$(g "$W" rev-parse --verify --quiet "refs/heads/$BR" 2>/dev/null || true)"
  if [ -z "$LOCAL_SHA" ]; then
    [ "$DRY" = 1 ] || g "$W" fetch --quiet "$SRC" "refs/heads/$BR:refs/heads/$BR" || die "fetch 源分支失败: $BR"
  elif [ "$LOCAL_SHA" != "$(g "$SRC" rev-parse "refs/heads/$BR")" ]; then
    die "worker 已有同名分支但 SHA 不同；为避免漏提交/串基线，已停止。请先人工核对 $BR"
  fi
else
  # detached 源也只读导入 HEAD 对象，供后续祖先/历史检查；不在 worker 写分支。
  [ "$DRY" = 1 ] || g "$W" fetch --quiet "$SRC" HEAD || die "fetch detached 源 HEAD 失败"
fi

if [ "$DRY" != 1 ]; then
  # 必须在源提交导入后检查，否则 worker 看不到源仓的仅本地提交。
  g "$W" merge-base --is-ancestor "origin/$ADOPT_BASE" "$HEAD_SHA" || die "源 HEAD 不包含最新基线 origin/${ADOPT_BASE}，先在源目录同步"
  silvae_assert_task_history "$UNIT" "$TASK" "$HEAD_SHA" "$ADOPT_BASE" || die "源分支包含基线外环境/客户历史，拒绝迁入"
else
  yellow "  dry-run 未导入源提交；实际执行时会强制校验最新基线与历史纯净性"
fi

# 3) 检出并登记：adopt 的既有分支不归 silvae 所有，done 不得删除。
NEW_BRANCH=""
if [ -z "$BR" ]; then NEW_BRANCH="${FEAT_PREFIX}$TASK"; fi
if [ "$DRY" = 1 ]; then
  echo "  DRY  git worktree add $DIR ${BR:-$NEW_BRANCH@$HEAD_SHA}"
else
  mkdir -p "$(dirname "$DIR")" || die "无法创建目标父目录"
  if [ -n "$BR" ]; then
    g "$W" worktree add -q "$DIR" "$BR" || die "worktree add 失败: $BR"
    silvae_record_branch "$TASK" "$UNIT" dev "$BR" 0 || die "分支登记失败"
  else
    g "$W" worktree add -q -b "$NEW_BRANCH" "$DIR" "$HEAD_SHA" || die "detached 源检出迁移失败"
    silvae_record_branch "$TASK" "$UNIT" dev "$NEW_BRANCH" 1 || die "分支登记失败"
  fi
  [ "$(g "$DIR" rev-parse HEAD)" = "$HEAD_SHA" ] || die "目标 HEAD 与源 HEAD 不一致，拒绝继续搬补丁"
  green "  已检出: $DIR"
fi

# 4) 每个命令使用独立临时补丁；任一 apply/copy 失败立即停止。
silvae_temp_file P1
silvae_temp_file P2
g "$SRC" diff --cached --binary > "$P1" 2>/dev/null || die "读取源暂存改动失败"
g "$SRC" diff --binary > "$P2" 2>/dev/null || die "读取源未暂存改动失败"
if [ "$DRY" != 1 ]; then
  [ ! -s "$P1" ] || { git -C "$DIR" apply --index "$P1" || die "暂存区补丁应用失败，目标已保留供人工检查"; }
  [ ! -s "$P1" ] || dim "  已搬: 暂存区改动"
  [ ! -s "$P2" ] || { git -C "$DIR" apply "$P2" || die "未暂存补丁应用失败，目标已保留供人工检查"; }
  [ ! -s "$P2" ] || dim "  已搬: 未暂存改动"
  n=0
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    mkdir -p "$DIR/$(dirname "$f")" || die "无法创建未跟踪文件父目录: $f"
    cp -p "$SRC/$f" "$DIR/$f" || die "复制未跟踪文件失败: $f"
    n=$((n+1))
  done <<< "$(g "$SRC" ls-files --others --exclude-standard)"
  [ "$n" -eq 0 ] || dim "  已搬: $n 个未跟踪文件"
fi

# 5) 源目录始终只读；文件列表不一致时非零退出，不能给“迁移成功”的假信号。
if [ "$DRY" != 1 ]; then
  hr; echo "核对（源 → 目标的已跟踪改动文件列表）"
  a="$(g "$SRC" status --porcelain -uno | awk '{print $2}' | sort)"
  b="$(g "$DIR" status --porcelain -uno | awk '{print $2}' | sort)"
  if [ "$a" = "$b" ]; then
    green "  一致：$(printf '%s\n' "$a" | grep -c .) 个已跟踪文件"
  else
    red "  文件列表有差异，迁移未完成："
    diff <(printf '%s\n' "$a") <(printf '%s\n' "$b") | sed 's/^/    /'
    exit 1
  fi
  cat <<EOF
下一步：
  1) cd $DIR 里确认 HEAD、改动齐全、能编译
  2) 源目录 $SRC 里的改动由用户核对后自行清理
  3) 不同 clone 之间没有 Git worktree 独占保护；源目录必须停止继续改同一分支
EOF
fi
