#!/usr/bin/env bash
# silvae-unlock.sh — 解除任务残锁；活锁拒绝，死锁可清，未知旧锁需 --yes
source "$(dirname "${BASH_SOURCE[0]}")/silvae.lib.sh"

TASK=""; YES=0
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) echo "用法: silvae unlock <任务> [--yes]"; exit 0;;
    --yes) YES=1; shift;;
    -*) die "未知选项 $1";;
    *) [ -z "$TASK" ] || die "只能指定一个任务"; TASK="$1"; shift;;
  esac
done
[ -n "$TASK" ] || die "用法: silvae unlock <任务> [--yes]"
silvae_validate_task "$TASK" || die "非法任务名"
LOCK="$WORKTREE_DIR/.locks/$TASK"
[ -d "$LOCK" ] || { green "任务 $TASK 没有锁"; exit 0; }

PID=""; [ ! -f "$LOCK/pid" ] || read -r PID < "$LOCK/pid"
case "$PID" in ''|*[!0-9]*) PID="";; esac
if [ -n "$PID" ]; then
  alive=0
  if kill -0 "$PID" 2>/dev/null; then alive=1
  elif [ "$SILVAE_WINDOWS" != 1 ] && ps -p "$PID" -o pid= >/dev/null 2>&1; then alive=1; fi
  if [ "$alive" = 1 ]; then
    red "拒绝解锁：owner PID $PID 仍在运行"
    [ ! -f "$LOCK/started" ] || { printf '开始时间: '; sed -n '1p' "$LOCK/started"; }
    [ ! -f "$LOCK/command" ] || { printf '命令: '; sed -n '1p' "$LOCK/command"; }
    exit 1
  fi
  yellow "owner PID $PID 已不存在，按死锁清理"
else
  [ "$YES" = 1 ] || die "锁缺少可核验 PID（可能是旧锁/锁创建中断）；确认没有 silvae 进程后加 --yes"
  yellow "按用户确认清理无 PID 锁"
fi

rm -f "$LOCK/pid" "$LOCK/started" "$LOCK/command" || die "锁 owner 元数据清理失败"
rmdir "$LOCK" || die "锁目录还有未知文件，未递归删除: $LOCK"
green "已解除任务锁: $TASK"
