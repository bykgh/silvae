#!/usr/bin/env bash
# silvae-repin.sh — 人工核对后，把指定活跃任务的策略指纹重钉为当前值
#   silvae re-pin <任务>
# 这是策略指纹防漂移机制的人工逃生门：重钉后旧基线不再受保护。
source "$(dirname "${BASH_SOURCE[0]}")/silvae.lib.sh"

TASK=""
while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) echo "用法: silvae re-pin <任务>"; exit 0;;
    -*) die "未知选项 $1";;
    *) if [ -z "$TASK" ]; then TASK="$1"; else die "多余位置参数 $1"; fi; shift;;
  esac
done
silvae_repin_task "$TASK"
