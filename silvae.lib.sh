#!/usr/bin/env bash
# silvae.lib.sh — silvae-* 共用函数（任务为中心的工作区模型）
set -uo pipefail

SILVAE_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

red()    { printf '\033[31m%s\033[0m\n' "$*"; }
green()  { printf '\033[32m%s\033[0m\n' "$*"; }
yellow() { printf '\033[33m%s\033[0m\n' "$*"; }
dim()    { printf '\033[2m%s\033[0m\n' "$*"; }
hr()     { printf '%s\n' "────────────────────────────────────────────────────────"; }
die()    { red "错误: $*" >&2; exit 1; }

# shellcheck disable=SC1090
{ source "$SILVAE_HOME/silvae.config.sh"; } || {
  if [ "${SILVAE_INIT_MODE:-0}" = 1 ]; then
    yellow "  配置加载失败——init 模式下仅报告，不影响引导继续"; SILVAE_CONFIG_LOAD_FAILED=1
  else
    echo "silvae 配置加载失败；检查 SILVAE_USER_CONFIG / SILVAE_POLICY_FILE 路径" >&2; exit 1
  fi
}

# ── 平台：Windows(Git Bash / MSYS / Cygwin) 适配 ────────────────────
# SILVAE_WINDOWS 可由环境显式设置（测试用）；否则按 uname 判定。
if [ -z "${SILVAE_WINDOWS:-}" ]; then
  case "$(uname -s 2>/dev/null || echo unknown)" in
    MINGW*|MSYS*|CYGWIN*) SILVAE_WINDOWS=1;;
    *) SILVAE_WINDOWS=0;;
  esac
fi
# Git Bash 里把配置里的 Windows 盘符路径（C:\... / C:/...）归一化成 /c/...
if [ "$SILVAE_WINDOWS" = 1 ] && command -v cygpath >/dev/null 2>&1; then
  WORKER_DIR="$(cygpath -u "$WORKER_DIR" 2>/dev/null || printf '%s' "$WORKER_DIR")"
  WORKTREE_DIR="$(cygpath -u "$WORKTREE_DIR" 2>/dev/null || printf '%s' "$WORKTREE_DIR")"
fi

# 路径归一化：git 在 Windows 上给 C:/...，bash 里用 /c/...；非 Windows 平台原样返回。
silvae_path_norm() {
  local p="$1"
  if [ "$SILVAE_WINDOWS" = 1 ] && command -v cygpath >/dev/null 2>&1; then
    cygpath -u "$p" 2>/dev/null || printf '%s' "$p"
  else
    printf '%s' "$p"
  fi
}

# POSIX 路径 → Windows 路径（mklink 用）；没有 cygpath 时原样返回。
silvae_win_path() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1" 2>/dev/null && return 0; fi
  printf '%s' "$1"
}

# -c core.quotePath=false：路径按原样输出，避免中文文件名被转义成 "\351\200..." 导致白名单匹配/解析失败
g() { local d="$1"; shift; git --no-optional-locks -c core.quotePath=false -C "$d" "$@"; }

# ── 软链治理（init 用）：安装件必须是指向仓库的引用而不是拷贝，仓库更新才能自动传播 ──
# 解析软链链路，输出物理绝对路径（末端可以不存在）；无法解析时返回非零。
silvae_realpath() {
  local p="$1" t n=0 d
  while [ -L "$p" ]; do
    t="$(readlink "$p")" || return 1
    case "$t" in /*) p="$t" ;; *) p="$(dirname "$p")/$t" ;; esac
    n=$((n + 1)); [ "$n" -le 40 ] || return 1
  done
  d="$(cd -P "$(dirname "$p")" 2>/dev/null && pwd -P)" || return 1
  printf '%s/%s\n' "$d" "$(basename "$p")"
}

# 统一处理一个安装软链。参数：链接路径、期望目标的物理路径、建链时写入的目标、名称、是否只体检(1/0)、类型(file/dir)。
# 只体检时不写入任何文件。结果写入变量 SILVAE_LINK_RESULT：ok / created / rewritten / other / plain / fail。
#   ok=已指向期望目标  created=新建  rewritten=悬空后被重写  other=指向别处（保持不动）
#   plain=该位置是普通文件或拷贝出来的目录（保持不动，由调用方提示）  fail=缺失、被占用或类型不对
silvae_ensure_link() {
  local p="$1" want="$2" mk="$3" name="$4" ro="$5" kind="$6" klabel="文件" old="" phys=""
  if [ "$kind" = dir ]; then klabel="目录"; fi
  SILVAE_LINK_RESULT="fail"
  if [ -L "$p" ]; then
    old="$(readlink "$p")"
    if [ ! -e "$p" ]; then
      if [ "$ro" = 1 ]; then red "✗ 软链悬空（${name}）: ${p} → ${old}（去掉 --check 重跑 init 可重写）"; return 0; fi
      if ln -sfn "$mk" "$p" && [ -L "$p" ] && [ -e "$p" ]; then
        yellow "  悬空软链已重写（${name}）: ${p}（原指向 ${old}）"; SILVAE_LINK_RESULT="rewritten"
      else
        red "✗ 悬空软链重写失败（${name}）: ${p}（原指向 ${old}）"
      fi
      return 0
    fi
    if { [ "$kind" = file ] && [ ! -f "$p" ]; } || { [ "$kind" = dir ] && [ ! -d "$p" ]; }; then
      red "✗ 软链指向的不是${klabel}（${name}）: ${p} → ${old}"; return 0
    fi
    phys="$(silvae_realpath "$p")" || phys=""
    if [ "$phys" = "$want" ]; then
      echo "✓ 软链已就位（${name}）: ${p}（随 silvae 仓库更新自动生效）"; SILVAE_LINK_RESULT="ok"; return 0
    fi
    yellow "! 软链指向他处，保持不动（${name}）: ${p} → ${old}"
    echo "    要改用当前这份 silvae: ln -sfn '${mk}' '${p}'"
    SILVAE_LINK_RESULT="other"; return 0
  fi
  if [ -e "$p" ]; then
    if [ -d "$p" ] && [ "$kind" = dir ]; then
      yellow "! 普通目录而不是软链，保持不动（${name}）: ${p}（这种安装方式不会随仓库更新）"
      echo "    要改为自动更新，请先移走这个目录，再重跑 init"
      SILVAE_LINK_RESULT="plain"; return 0
    fi
    if [ -d "$p" ]; then red "✗ 位置被一个目录占用，没有写入（${name}）: ${p}（请先移走这个目录）"; return 0; fi
    SILVAE_LINK_RESULT="plain"; return 0
  fi
  if [ ! -d "$(dirname "$p")" ]; then
    red "✗ 父目录不存在或不是目录（${name}）: $(dirname "$p")"; return 0
  fi
  if [ "$ro" = 1 ]; then red "✗ 缺软链（${name}）: ${p}（去掉 --check 重跑 init 可创建）"; return 0; fi
  if ln -sfn "$mk" "$p" && [ -L "$p" ] && [ -e "$p" ]; then
    green "  已建软链（${name}）: ${p}"; SILVAE_LINK_RESULT="created"
  else
    red "✗ 软链创建失败（${name}）: ${p}"
  fi
  return 0
}

# ── 目录链接（POSIX 软链 / Windows junction）与链接解除 ─────────────
silvae_make_dir_link() {   # $1=目标目录 $2=链接路径：Windows 优先 NTFS junction（免管理员），失败回退 ln -s
  local src="$1" dst="$2"
  if [ "$SILVAE_WINDOWS" = 1 ] && command -v cmd >/dev/null 2>&1; then
    if MSYS_NO_PATHCONV=1 cmd /c mklink /J "$(silvae_win_path "$dst")" "$(silvae_win_path "$src")" >/dev/null 2>&1 && [ -e "$dst" ]; then
      return 0
    fi
  fi
  ln -s "$src" "$dst"
}

silvae_unlink_link() {   # 只解除链接本身，不碰目标
  unlink "$1" 2>/dev/null || rm -f "$1" 2>/dev/null
}

# ── 多 Agent 安装适配器 ─────────────────────────────────────────────
# 每个 agent 定义：skill 目录（整仓软链/junction）+ 规则文件（软链/托管拷贝）。
# codex/opencode 没有 Claude 那种独立 rules 目录，规则并入各自的 AGENTS.md。
silvae_agent_names() { echo "claude codex opencode"; }

silvae_agent_skill_dir() {
  case "$1" in
    claude)   echo "$HOME/.claude/skills/silvae";;
    codex)    echo "$HOME/.codex/skills/silvae";;
    opencode) echo "$HOME/.config/opencode/skills/silvae";;
    *) return 1;;
  esac
}

silvae_agent_rule_path() {
  case "$1" in
    claude)   echo "$HOME/.claude/rules/silvae.md";;
    codex)    echo "$HOME/.codex/AGENTS.md";;
    opencode) echo "$HOME/.config/opencode/AGENTS.md";;
    *) return 1;;
  esac
}

# 追加式 AGENTS.md 托管块：幂等（有标记就更新块内容），不碰标记之外的用户内容。
silvae_agents_md_block_begin() { echo "<!-- silvae:begin · agent-rule -->"; }
silvae_agents_md_block_end()   { echo "<!-- silvae:end · agent-rule -->"; }

silvae_agents_md_install() {  # $1=AGENTS.md 路径 $2=agent-rule.md 源 $3=ro(1=check only)
  local p="$1" src="$2" ro="$3" tmp
  SILVAE_LINK_RESULT="fail"
  local begin end
  begin="$(silvae_agents_md_block_begin)"
  end="$(silvae_agents_md_block_end)"
  if [ -f "$p" ] && grep -qF "$begin" "$p"; then
    local want
    want="$(printf '%s\n%s\n%s\n' "$begin" "$(cat "$src")" "$end")"
    local have
    have="$(awk -v b="$begin" -v e="$end" '
      $0==b {inblk=1; print; next}
      $0==e {inblk=0; print; next}
      inblk {print; next}
      {print}
    ' "$p" | awk -v b="$begin" -v e="$end" '
      $0==b {inblk=1}
      inblk {print}
      $0==e {inblk=0}
    ')"
    if [ "$have" = "$want" ]; then
      echo "✓ AGENTS.md 托管块已就位: ${p}"; SILVAE_LINK_RESULT="ok"; return 0
    fi
    if [ "$ro" = 1 ]; then
      red "✗ AGENTS.md 托管块已过期: ${p}（去掉 --check 重跑 init 刷新）"; return 0
    fi
    tmp="$(mktemp "${p}.tmp.XXXXXX")" || { red "✗ 无法创建临时文件: ${p}"; return 0; }
    awk -v b="$begin" -v e="$end" -v srcfile="$src" '
      $0==b {print; while ((getline line < srcfile) > 0) print line; inblk=1; next}
      $0==e {print; inblk=0; next}
      !inblk {print}
    ' "$p" > "$tmp" && mv "$tmp" "$p" || { rm -f "$tmp" 2>/dev/null; red "✗ AGENTS.md 托管块更新失败: ${p}"; return 0; }
    yellow "  已刷新 AGENTS.md 托管块: ${p}"; SILVAE_LINK_RESULT="rewritten"; return 0
  fi
  if [ "$ro" = 1 ]; then
    red "✗ 缺 AGENTS.md 托管块（agent rules）: ${p}（去掉 --check 重跑 init 追加）"; return 0
  fi
  if [ -d "$p" ]; then
    red "✗ AGENTS.md 位置被目录占用: ${p}"; return 0
  fi
  if [ -f "$p" ]; then
    printf '\n%s\n' "$begin" >> "$p" || { red "✗ AGENTS.md 追加失败: ${p}"; return 0; }
    cat "$src" >> "$p" || { red "✗ AGENTS.md 写入失败: ${p}"; return 0; }
    printf '%s\n' "$end" >> "$p" || { red "✗ AGENTS.md 收尾失败: ${p}"; return 0; }
  else
    local parent; parent="$(dirname "$p")"
    if [ ! -d "$parent" ]; then
      red "✗ AGENTS.md 父目录不存在: ${parent}"; return 0
    fi
    { printf '%s\n' "$begin"; cat "$src"; printf '%s\n' "$end"; } > "$p" || { red "✗ AGENTS.md 创建失败: ${p}"; return 0; }
  fi
  green "  已追加 AGENTS.md 托管块: ${p}"; SILVAE_LINK_RESULT="created"; return 0
}

# ── Windows(Git Bash) 安装件 ────────────────────────────────────────
# 无管理员权限时不能建文件软链，所以三件安装物分别用：
#   wrapper = ~/.local/bin/silvae 启动包装脚本（exec 仓库入口，随仓库更新自动生效）
#   junction = ~/.claude/skills/silvae 目录 junction（cmd mklink /J，免管理员）
#   copy = ~/.claude/rules/silvae.md 托管拷贝（内容比对 + .install-state 记录；git pull 后重跑 init 刷新）
silvae_install_state_file() { echo "$HOME/.config/silvae/.install-state"; }
silvae_install_state_get() {
  local f; f="$(silvae_install_state_file)"
  [ -f "$f" ] || return 1
  awk -F '\t' -v k="$1" '$1==k {v=$2} END {if (v!="") print v; else exit 1}' "$f"
}
silvae_install_state_set() {
  local f tmp; f="$(silvae_install_state_file)"
  mkdir -p "$(dirname "$f")" || return 1
  tmp="$(mktemp "${f}.XXXXXX")" || return 1
  if [ -f "$f" ]; then awk -F '\t' -v k="$1" '$1!=k' "$f" > "$tmp" || { rm -f "$tmp"; return 1; }; else : > "$tmp" || { rm -f "$tmp"; return 1; }; fi
  printf '%s\t%s\n' "$1" "$2" >> "$tmp" || { rm -f "$tmp"; return 1; }
  mv "$tmp" "$f" || { rm -f "$tmp"; return 1; }
}
silvae_win_wrapper_content() {
  local entry="$1" esc
  esc="$(printf '%s' "$entry" | sed "s/'/'\\\\''/g")"
  printf '%s\n' '# silvae wrapper (Git Bash install; exec repo entry)'
  printf "exec '%s' \"\$@\"\n" "$esc"
}

# 结果写入 SILVAE_LINK_RESULT，取值与 silvae_ensure_link 一致：ok/created/rewritten/other/plain/fail。
silvae_ensure_win_install() {
  local p="$1" want="$2" name="$3" ro="$4" mode="$5"
  SILVAE_LINK_RESULT="fail"
  if [ -L "$p" ]; then   # 用户已用真软链（开发者模式）→ 走原软链逻辑
    if [ "$mode" = junction ]; then silvae_ensure_link "$p" "$want" "$want" "$name" "$ro" dir
    else silvae_ensure_link "$p" "$want" "$want" "$name" "$ro" file; fi
    return 0
  fi
  case "$mode" in
    wrapper)
      if [ -d "$p" ]; then red "✗ 位置被目录占用（${name}）: ${p}"; return 0; fi
      local wcontent; wcontent="$(silvae_win_wrapper_content "$want")"
      if [ -f "$p" ]; then
        if ! grep -q '^# silvae wrapper' "$p" 2>/dev/null; then
          yellow "! 已存在不是 silvae wrapper 的文件，保持不动（${name}）: ${p}"; SILVAE_LINK_RESULT="plain"; return 0
        fi
        if [ "$(cat "$p" 2>/dev/null)" = "$wcontent" ]; then
          echo "✓ wrapper 已就位（${name}）: ${p}（随 silvae 仓库更新自动生效）"; SILVAE_LINK_RESULT="ok"; return 0
        fi
        if [ "$ro" = 1 ]; then red "✗ wrapper 指向的不是当前仓库（${name}）: ${p}（去掉 --check 重跑 init 可重写）"; return 0; fi
        if printf '%s\n' "$wcontent" > "$p"; then
          yellow "  已重写 wrapper（${name}）: ${p}"; SILVAE_LINK_RESULT="rewritten"
        else
          red "✗ wrapper 写入失败（${name}）: ${p}"
        fi
        return 0
      fi
      if [ "$ro" = 1 ]; then red "✗ 缺命令安装（${name}）: ${p}（去掉 --check 重跑 init 可创建）"; return 0; fi
      if [ ! -d "$(dirname "$p")" ]; then red "✗ 父目录不存在或不是目录（${name}）: $(dirname "$p")"; return 0; fi
      if printf '%s\n' "$wcontent" > "$p" && [ -f "$p" ]; then
        chmod +x "$p" 2>/dev/null || true
        green "  已建 wrapper（${name}）: ${p}"; SILVAE_LINK_RESULT="created"
      else
        red "✗ wrapper 创建失败（${name}）: ${p}"
      fi
      return 0
      ;;
    junction)
      if [ -f "$p" ] && [ ! -d "$p" ]; then red "✗ 位置被文件占用（${name}）: ${p}"; return 0; fi
      if [ -d "$p" ]; then
        if [ -f "$p/SKILL.md" ] && cmp -s "$p/SKILL.md" "$want/SKILL.md" && [ -f "$p/silvae" ] && cmp -s "$p/silvae" "$want/silvae"; then
          echo "✓ 目录已就位（${name}，junction/一致副本）: ${p}"; SILVAE_LINK_RESULT="ok"; return 0
        fi
        yellow "! 目录已存在但不是指向本仓库的 junction/一致副本，保持不动（${name}）: ${p}"; SILVAE_LINK_RESULT="plain"; return 0
      fi
      if [ "$ro" = 1 ]; then red "✗ 缺目录链接（${name}）: ${p}（去掉 --check 重跑 init 可创建）"; return 0; fi
      if [ ! -d "$(dirname "$p")" ]; then red "✗ 父目录不存在或不是目录（${name}）: $(dirname "$p")"; return 0; fi
      if silvae_make_dir_link "$want" "$p" && [ -f "$p/SKILL.md" ]; then
        green "  已建目录 junction（${name}）: ${p}"; SILVAE_LINK_RESULT="created"
      else
        red "✗ 目录 junction 创建失败（${name}）: ${p}"
      fi
      return 0
      ;;
    copy)
      local wsum csum rec
      if [ -d "$p" ]; then red "✗ 位置被目录占用（${name}）: ${p}"; return 0; fi
      wsum="$(cksum < "$want" | awk '{print $1 ":" $2}')" || { red "✗ 读取安装源失败: ${want}"; return 0; }
      if [ -f "$p" ]; then
        csum="$(cksum < "$p" | awk '{print $1 ":" $2}')" || csum=""
        if [ "$csum" = "$wsum" ]; then
          echo "✓ 规则已就位（${name}，Windows 拷贝安装）: ${p}"; SILVAE_LINK_RESULT="ok"; return 0
        fi
        rec="$(silvae_install_state_get "$p" 2>/dev/null || true)"
        if [ -n "$rec" ] && [ "$rec" = "$csum" ]; then
          if [ "$ro" = 1 ]; then
            red "✗ 规则拷贝已过期（${name}）: ${p}（git pull 后重跑 init 刷新）"; return 0
          fi
          if cp "$want" "$p" && silvae_install_state_set "$p" "$wsum"; then
            yellow "  已刷新规则拷贝（${name}）: ${p}"; SILVAE_LINK_RESULT="rewritten"
          else
            red "✗ 规则拷贝刷新失败（${name}）: ${p}"
          fi
          return 0
        fi
        yellow "! 规则文件不是 silvae 托管拷贝，不覆盖（${name}）: ${p}"; SILVAE_LINK_RESULT="plain"; return 0
      fi
      if [ "$ro" = 1 ]; then red "✗ 缺规则拷贝（${name}）: ${p}（去掉 --check 重跑 init 可创建）"; return 0; fi
      if [ ! -d "$(dirname "$p")" ]; then red "✗ 父目录不存在或不是目录（${name}）: $(dirname "$p")"; return 0; fi
      if cp "$want" "$p" && silvae_install_state_set "$p" "$wsum"; then
        green "  已装入规则拷贝（${name}）: ${p}（Windows 拷贝安装，git pull 后重跑 init 刷新）"; SILVAE_LINK_RESULT="created"
      else
        red "✗ 规则拷贝失败（${name}）: ${p}"
      fi
      return 0
      ;;
  esac
  return 0
}

# ── 命令级清理与任务锁 ──────────────────────────────────────────────
SILVAE_LOCK_DIR=""
SILVAE_TEMP_FILES=()
SILVAE_TRAPS_INSTALLED=0
SILVAE_ASSERTED_BRANCH=""
SILVAE_TASK_CUSTOMER=""

silvae_release_lock() {
  [ -n "$SILVAE_LOCK_DIR" ] || return 0
  rm -f "$SILVAE_LOCK_DIR/pid" "$SILVAE_LOCK_DIR/started" "$SILVAE_LOCK_DIR/command" 2>/dev/null || true
  rmdir "$SILVAE_LOCK_DIR" 2>/dev/null || true
  SILVAE_LOCK_DIR=""
}

silvae_cleanup() {
  local i
  for ((i=0; i<${#SILVAE_TEMP_FILES[@]}; i++)); do rm -f "${SILVAE_TEMP_FILES[$i]}" 2>/dev/null || true; done
  silvae_release_lock
}

silvae_install_cleanup() {
  [ "$SILVAE_TRAPS_INSTALLED" = 0 ] || return 0
  trap silvae_cleanup EXIT
  trap 'silvae_cleanup; exit 129' HUP
  trap 'silvae_cleanup; exit 130' INT
  trap 'silvae_cleanup; exit 143' TERM
  trap 'silvae_cleanup; exit 141' PIPE
  SILVAE_TRAPS_INSTALLED=1
}

silvae_acquire_lock() {
  local task="$1"
  mkdir -p "$WORKTREE_DIR/.locks" || die "无法创建锁目录"
  if ! mkdir "$WORKTREE_DIR/.locks/$task" 2>/dev/null; then
    die "工作项 $task 正被另一个 silvae 写命令操作或存在残锁；先运行 silvae unlock '$task' 判活/清理（无 PID 旧锁需 --yes）"
  fi
  SILVAE_LOCK_DIR="$WORKTREE_DIR/.locks/$task"
  if ! printf '%s\n' "$$" > "$SILVAE_LOCK_DIR/pid" || \
     ! date '+%Y-%m-%dT%H:%M:%S%z' > "$SILVAE_LOCK_DIR/started" || \
     ! printf '%s\n' "$0" > "$SILVAE_LOCK_DIR/command"; then
    silvae_release_lock
    die "无法完整写入锁 owner 信息"
  fi
  silvae_install_cleanup
}

silvae_temp_file() {
  local var="$1" f
  f="$(mktemp "${TMPDIR:-/tmp}/silvae.XXXXXX")" || die "无法创建临时文件"
  SILVAE_TEMP_FILES+=("$f")
  printf -v "$var" '%s' "$f"
  silvae_install_cleanup
}

# ── 单元发现 ────────────────────────────────────────────────────────
silvae_units() {
  local u
  find "$WORKER_DIR" -maxdepth 4 -name .git -prune -print 2>/dev/null \
    | sed "s|^$WORKER_DIR/||; s|/.git$||" | while IFS= read -r u; do
        case "$u" in */.*) continue;; esac
        echo "$u"
      done | LC_ALL=C sort
}

silvae_group_of() { case "$1" in */*) echo "${1%%/*}";; *) echo "";; esac; }

silvae_group_roots() {
  local units u o
  units="$(silvae_units)"
  while IFS= read -r u; do
    [ -z "$u" ] && continue
    for o in $units; do
      case "$o" in "$u"/*) echo "$u"; break;; esac
    done
  done <<< "$units"
}

# 不用 grep -q：pipefail 下它命中即退出会让上游吃 SIGPIPE，整条管道被误判失败。
silvae_is_group_root() { silvae_group_roots | awk -v g="$1" '$0==g{f=1} END{exit !f}'; }
silvae_is_excluded()  { local e; for e in ${EXCLUDED_UNITS:-}; do [ "$e" = "$1" ] && return 0; done; return 1; }

silvae_dispatchable_units() {
  local u roots; roots="$(silvae_group_roots)"
  for u in $(silvae_units); do
    case " $(echo $roots) " in *" $u "*) continue;; esac
    silvae_is_excluded "$u" && continue
    echo "$u"
  done
}

silvae_unit_is_safe() {
  case "$1" in
    ""|/*|*/|..|../*|*/..|*/../*|.|./*|*/.|*/./*|*//*|*" "*|*$'\t'*|*$'\n'*) return 1;;
    *) return 0;;
  esac
}

silvae_unit_exists() { silvae_unit_is_safe "$1" && [ -d "$WORKER_DIR/$1/.git" ]; }

# 整组扩写：命中 SILVAE_FULL_GROUPS 的组，把"组根 + 全部子仓"一次性纳入
silvae_expand_units() {
  local u grp out=""
  for u in "$@"; do
    grp="$(silvae_group_of "$u")"
    if [ -z "$grp" ] && silvae_is_group_root "$u"; then grp="$u"; fi
    case " ${SILVAE_FULL_GROUPS:-} " in
      *" $grp "*)
        for x in $(silvae_units | grep "^$grp/"); do out="$out $x"; done
        [ -d "$WORKER_DIR/$grp/.git" ] && out="$out $grp"
        ;;
      *) out="$out $u" ;;
    esac
  done
  for x in $out; do echo "$x"; done | LC_ALL=C sort -u
}

silvae_is_full_group_unit() {
  local grp; grp="$(silvae_group_of "$1")"
  [ -z "$grp" ] && silvae_is_group_root "$1" && grp="$1"
  case " ${SILVAE_FULL_GROUPS:-} " in *" $grp "*) return 0;; esac; return 1
}

# ── 路径：任务为中心 ────────────────────────────────────────────────
task_root() { echo "$WORKTREE_DIR/$1"; }
dev_tree()  { echo "$WORKTREE_DIR/$1/dev"; }
mrg_tree()  { echo "$WORKTREE_DIR/$1/mrg-$2"; }
dev_dir()   { echo "$WORKTREE_DIR/$2/dev/$1"; }      # $1=unit $2=task
mrg_dir()   { echo "$WORKTREE_DIR/$2/mrg-$3/$1"; }

# 分支登记采用 append-only，避免并行命令用临时文件重写整表而丢记录。
# 字段：task / unit / tree(dev|mrg-target) / branch / owned / active
silvae_branch_registry() { echo "$WORKTREE_DIR/.branches"; }

silvae_record_branch() {
  local task="$1" unit="$2" tree="$3" branch="$4" owned="$5" reg
  reg="$(silvae_branch_registry)"
  mkdir -p "$WORKTREE_DIR" || return 1
  printf '%s\t%s\t%s\t%s\t%s\t1\n' "$task" "$unit" "$tree" "$branch" "$owned" >> "$reg"
}

silvae_forget_branch() {
  local task="$1" unit="$2" tree="$3" branch="$4" reg
  reg="$(silvae_branch_registry)"
  [ -f "$reg" ] || return 0
  printf '%s\t%s\t%s\t%s\t0\t0\n' "$task" "$unit" "$tree" "$branch" >> "$reg"
}

silvae_branch_record() {
  local task="$1" unit="$2" tree="$3" reg
  reg="$(silvae_branch_registry)"
  [ -f "$reg" ] || return 1
  awk -F '\t' -v t="$task" -v u="$unit" -v k="$tree" \
    '$1==t && $2==u && $3==k {line=$0; found=1} END {if (found) print line; else exit 1}' "$reg"
}

silvae_recorded_branch() {
  local rec
  rec="$(silvae_branch_record "$1" "$2" "$3")" || return 1
  printf '%s\n' "$rec" | awk -F '\t' '$6==1 {print $4; found=1} END {if (!found) exit 1}'
}

silvae_branch_owned() {
  local task="$1" unit="$2" tree="$3" reg
  reg="$(silvae_branch_registry)"
  [ -f "$reg" ] || return 1
  awk -F '\t' -v t="$task" -v u="$unit" -v k="$tree" \
    '$1==t && $2==u && $3==k {owned=$5; active=$6; found=1}
     END {exit !(found && active==1 && owned==1)}' "$reg"
}

# 任务级客户绑定：task / customer(- 表示默认) / active
silvae_task_registry() { echo "$WORKTREE_DIR/.tasks"; }

# 客户策略指纹：防止活动/历史客户任务在策略编辑后悄悄换基线或交付分支。
# 按客户粒度计算（该客户在所有单元的策略行），新增其他客户的策略不会误伤。
silvae_policy_fingerprint() {
  local customer="${1:-}" unit policy
  if [ -z "$customer" ] || [ "$customer" = "-" ]; then
    printf 'none\n'; return 0
  fi
  if [ ! -f "${SILVAE_POLICY_FILE:-}" ]; then
    printf 'missing\n'; return 0
  fi
  while IFS= read -r unit; do
    policy="$(silvae_delivery_policy "$unit" "$customer" 2>/dev/null)" || policy=""
    printf '%s=%s\n' "$unit" "$policy"
  done < <(silvae_units) | cksum | awk '{print $1 ":" $2}'
}

silvae_task_policy_guard() {
  local task="$1" rec saved current
  rec="$(silvae_task_record "$task" 2>/dev/null)" || return 0
  local customer
  customer="$(printf '%s\n' "$rec" | awk -F '\t' '{print $2}')"
  [ "$customer" = "-" ] && return 0
  saved="$(printf '%s\n' "$rec" | awk -F '\t' '{print $4}')"
  [ -n "$saved" ] || return 0
  current="$(silvae_policy_fingerprint "$customer")"
  [ "$saved" = "$current" ] || {
    red "  任务 $task 创建后客户策略已变化，禁止继续；请恢复策略或人工核对后使用 silvae re-pin"
    return 1
  }
}

silvae_task_record() {
  local task="$1" reg active
  reg="$(silvae_task_registry)"; [ -f "$reg" ] || return 1
  # 登记为 append-only，正常至多 1 条活动行；多条 = 疑似篡改，响亮告警（写层仍 fail closed）
  active="$(awk -F '\t' -v t="$task" '$1==t && $3==1' "$reg" | wc -l | tr -d ' ')"
  [ "$active" -gt 1 ] && red "  警告: 任务 $task 在登记中出现 $active 条活动记录（疑似篡改），以登记文件最后状态为准，请人工核对" >&2
  awk -F '\t' -v t="$task" '$1==t {line=$0; found=1} END {if (found) print line; else exit 1}' "$reg"
}

silvae_task_customer_from_registry() {
  local task="$1" reg active c
  reg="$(silvae_task_registry)"; [ -f "$reg" ] || return 1
  # 登记为 append-only，正常至多 1 条活动行；多条 = 疑似篡改，响亮告警并以最早一条（原始绑定）为准
  active="$(awk -F '\t' -v t="$task" '$1==t && $3==1' "$reg" | wc -l | tr -d ' ')"
  if [ "$active" -gt 1 ]; then
    red "  警告: 任务 $task 在登记中出现 $active 条活动记录（疑似篡改），以最早一条为准，请人工核对" >&2
    c="$(awk -F '\t' -v t="$task" '$1==t && $3==1 {print $2; exit}' "$reg")"
  else
    c="$(awk -F '\t' -v t="$task" '$1==t {cust=$2; act=$3} END {if (act==1) print cust; else exit 1}' "$reg")"
  fi
  [ -n "$c" ] || return 1
  echo "$c"
}

silvae_task_customer() {
  if [ -n "$SILVAE_TASK_CUSTOMER" ]; then echo "$SILVAE_TASK_CUSTOMER"; return 0; fi
  local c
  c="$(silvae_task_customer_from_registry "$1")" && { echo "$c"; return 0; }
  echo "-"
}

silvae_validate_customer() {
  local c="$1"
  [ "$c" = - ] && return 0
  [ -n "$c" ] || return 1
  case "$c" in *[!A-Za-z0-9._-]*) return 1;; esac
  return 0
}

silvae_bind_task() {
  local task="$1" customer="$2" dry="${3:-0}" rec existing="" previous="" previous_fp="" fp
  silvae_validate_customer "$customer" || die "客户标识只能含字母/数字/._-，且不能是保留值 -"
  fp="$(silvae_policy_fingerprint "$customer")"
  rec="$(silvae_task_record "$task" 2>/dev/null)" || rec=""
  if [ -n "$rec" ]; then
    previous="$(printf '%s\n' "$rec" | awk -F '\t' '{print $2}')"
    previous_fp="$(printf '%s\n' "$rec" | awk -F '\t' '{print $4}')"
    if [ -n "$previous" ] && [ "$previous" != "$customer" ]; then
      die "任务 $task 曾绑定客户 ${previous}，不能改成 ${customer}（含已收尾任务）；请使用新任务名，避免复用历史分支"
    fi
    if [ -n "$previous_fp" ] && [ "$previous_fp" != "$fp" ]; then
      die "任务 $task 创建后客户策略已变化；请恢复策略或人工核对后使用 silvae re-pin"
    fi
    existing="$(printf '%s\n' "$rec" | awk -F '\t' '$3==1{print $2}')"
  fi
  SILVAE_TASK_CUSTOMER="$customer"
  if [ "$dry" != 1 ] && [ -z "$existing" ]; then
    printf '%s\t%s\t1\t%s\n' "$task" "$customer" "$fp" >> "$(silvae_task_registry)" || die "任务客户绑定登记失败"
  fi
}

silvae_forget_task() {
  local task="$1" customer fp reg
  reg="$(silvae_task_registry)"; [ -f "$reg" ] || return 0
  customer="$(silvae_task_customer_from_registry "$task" 2>/dev/null)" || return 0
  fp="$(silvae_task_record "$task" 2>/dev/null | awk -F '\t' '{print $4}')"
  printf '%s\t%s\t0\t%s\n' "$task" "$customer" "$fp" >> "$reg"
}

# 人工核对后承认当前策略为新基线；这是指纹防漂移的唯一逃生门，不掩盖静默改基线。
silvae_repin_task() {
  local task="$1" reg rec customer current
  [ -n "$task" ] || die "用法: silvae re-pin <任务>"
  reg="$(silvae_task_registry)"
  [ -f "$reg" ] || die "没有任务登记: $reg"
  rec="$(silvae_task_record "$task" 2>/dev/null)" || die "任务 $task 没有登记记录"
  [ "$(printf '%s\n' "$rec" | awk -F '\t' '{print $3}')" = 1 ] || die "任务 $task 不是活跃任务，无需重钉"
  customer="$(printf '%s\n' "$rec" | awk -F '\t' '{print $2}')"
  current="$(silvae_policy_fingerprint "$customer")"
  awk -F '\t' -v t="$task" -v fp="$current" -v OFS='\t' \
    '$1==t && $3==1 { $4=fp } { print }' "$reg" > "$reg.tmp" \
    && mv "$reg.tmp" "$reg" || die "重钉 $task 失败"
  echo "已重钉 ${task}（客户 ${customer}，指纹 ${current}）"
  echo "请自行确认新策略确实是预期基线；重钉后旧基线不再受保护"
}

# 把 --pick 传入的短 SHA/完整 SHA 展开为完整提交 SHA（在指定 worker 仓里解析）。
# 成功输出完整 SHA；失败（不存在/有歧义）输出空并写 SILVAE_RESOLVE_SHA_ERR。
silvae_resolve_pick_sha() {  # $1=worker 仓目录 $2=用户传入的 SHA
  local w="$1" input="$2" full err cands
  SILVAE_RESOLVE_SHA_ERR=""
  case "$input" in *[!0-9a-fA-F]*|'')
    SILVAE_RESOLVE_SHA_ERR="--pick 必须是十六进制提交 SHA: $input"; return 1;;
  esac
  if [ "${#input}" -eq 40 ] || [ "${#input}" -eq 64 ]; then
    printf '%s\n' "$input"; return 0
  fi
  if ! full="$(g "$w" rev-parse --quiet --verify --end-of-options "$input^{commit}" 2>/dev/null)"; then
    # 短 SHA 有歧义时 git 会列出候选（hint: 行）；改用 LC_ALL=C 重查一次把候选捞出来，别把提示吞掉。
    err="$(LC_ALL=C g "$w" rev-parse --verify --end-of-options "$input^{commit}" 2>&1 || true)"
    case "$err" in
      *ambiguous*)
        cands="$(printf '%s\n' "$err" | sed -n 's/^hint:   //p' | sed 's/^/    /')"
        SILVAE_RESOLVE_SHA_ERR="--pick 短 SHA 有歧义，无法唯一确定: $input
  候选（请改用更长前缀或完整 SHA）：
${cands:-    （Git 未列出候选）}"
        return 1;;
    esac
    SILVAE_RESOLVE_SHA_ERR="--pick 无法解析为提交 SHA（在 $w 里不存在或不是提交）: $input"; return 1
  fi
  if [ -z "$full" ]; then
    SILVAE_RESOLVE_SHA_ERR="--pick 无法解析为提交 SHA: $input"; return 1
  fi
  printf '%s\n' "$full"; return 0
}

silvae_expected_dev_branch() {
  local b
  b="$(silvae_recorded_branch "$2" "$1" dev 2>/dev/null)" && { echo "$b"; return; }
  echo "${FEAT_PREFIX}$2"
}

silvae_expected_mrg_branch() {
  local b
  b="$(silvae_recorded_branch "$2" "$1" "$3" 2>/dev/null)" && { echo "$b"; return; }
  echo "$MRG_PREFIX/$2-${3#mrg-}"
}

silvae_expected_branch() {
  case "$3" in
    dev) silvae_expected_dev_branch "$1" "$2";;
    mrg-*) silvae_expected_mrg_branch "$1" "$2" "$3";;
    *) return 1;;
  esac
}

silvae_canonical_dir() { (cd "$1" 2>/dev/null && pwd -P); }

silvae_git_common_dir() {
  local d="$1" c
  c="$(g "$d" rev-parse --git-common-dir 2>/dev/null)" || return 1
  case "$c" in /*|[A-Za-z]:*) ;; *) c="$d/$c";; esac
  silvae_canonical_dir "$c"
}

# 所有会写工作树/索引/本地分支的命令都必须先过这里。
# 目录名不是安全依据：同时核对仓身份、真实 HEAD 与登记/预期分支。
silvae_assert_context() {
  local unit="$1" task="$2" tree="$3" dir expected actual top common worker_common
  silvae_unit_exists "$unit" || { red "  单元不存在或路径非法: $unit"; return 1; }
  case "$tree" in
    dev) dir="$(dev_dir "$unit" "$task")";;
    mrg-*) dir="$(mrg_dir "$unit" "$task" "${tree#mrg-}")";;
    *) red "  未知工作树类型: $tree"; return 1;;
  esac
  [ -d "$dir" ] || { red "  没有工作树: $dir"; return 1; }
  if ! g "$dir" rev-parse --git-dir >/dev/null 2>&1; then
    red "  $dir 不是 git 仓（疑似组根检出未建成或已损坏）——拒绝写操作"; return 1
  fi
  actual="$(g "$dir" symbolic-ref --short HEAD 2>/dev/null)" || { red "  $dir 是 detached HEAD，拒绝写操作"; return 1; }
  silvae_is_protected_for_unit "$unit" "$actual" && { red "  拒绝操作受保护/客户交付分支 $actual ($dir)"; return 1; }
  expected="$(silvae_expected_branch "$unit" "$task" "$tree")" || return 1
  [ "$actual" = "$expected" ] || {
    red "  分支身份不符: 当前 ${actual}，预期 ${expected} ($dir)"; return 1;
  }
  top="$(silvae_canonical_dir "$(g "$dir" rev-parse --show-toplevel 2>/dev/null)")"
  [ -n "$top" ] && [ "$top" = "$(silvae_canonical_dir "$dir")" ] || { red "  目录不是独立仓库根: $dir"; return 1; }
  common="$(silvae_git_common_dir "$dir")"; worker_common="$(silvae_git_common_dir "$WORKER_DIR/$unit")"
  [ -n "$common" ] && [ "$common" = "$worker_common" ] || { red "  工作树不属于预期 worker 仓: $dir"; return 1; }
  SILVAE_ASSERTED_BRANCH="$actual"
  return 0
}

silvae_path_has_component() {
  local p="/$1/" c
  for c in $2; do case "$p" in *"/$c/"*) return 0;; esac; done
  return 1
}

silvae_is_tool_path() {
  local p="${1%/}" root
  for root in $SILVAE_TOOL_PATHS; do case "$p" in "$root"|"$root"/*) return 0;; esac; done
  return 1
}

silvae_is_build_path() { silvae_path_has_component "${1%/}" "$SILVAE_BUILD_DIR_NAMES"; }

silvae_is_configured_local_path() {
  local unit="$1" p="$2" rules f rel
  rules="$(meta_of "$unit")"; rules="${rules#*|}"
  [ -n "$rules" ] || return 1
  local IFS=','
  for f in $rules; do
    rel="${f%=*}"
    case "$p" in "$rel"|"$rel"/*) return 0;; esac
  done
  return 1
}

silvae_is_allowed_local_path() {
  local unit="$1" p="$2"
  silvae_is_tool_path "$p" || silvae_is_build_path "$p" || silvae_is_configured_local_path "$unit" "$p"
}

silvae_is_unchanged_config_copy() {
  local unit="$1" dir="$2" p="$3" rules f rel mode src
  rules="$(meta_of "$unit")"; rules="${rules#*|}"
  [ -n "$rules" ] || return 1
  local IFS=','
  for f in $rules; do
    rel="${f%=*}"; mode="${f##*=}"
    [ "$p" = "$rel" ] || continue
    if [ "$mode" != copy ]; then
      # Windows 无软链权限时 symlink 规则按拷贝落地，按 copy 同样比对
      if ! { [ "$SILVAE_WINDOWS" = 1 ] && [ "$mode" = symlink ]; }; then return 1; fi
    fi
    src="$WORKER_DIR/$unit/$rel"
    [ -f "$dir/$rel" ] && [ ! -L "$dir/$rel" ] && [ -f "$src" ] && cmp -s "$dir/$rel" "$src"
    return $?
  done
  return 1
}

# 整组检出：输出嵌在被检目录树内的其他单元 dev/mrg 检出相对后缀（属本任务的合法状态）
silvae_nested_managed_suffixes() {
  local task="$1" dir="$2" u d t
  for u in $(silvae_units_for_task_any "$task"); do
    d="$(dev_dir "$u" "$task")"; case "$d" in "$dir"/*) printf '%s\n' "${d#"$dir"/}";; esac
    for t in $SILVAE_TARGETS; do
      d="$(mrg_dir "$u" "$task" "$t")"; case "$d" in "$dir"/*) printf '%s\n' "${d#"$dir"/}";; esac
    done
  done
}

silvae_is_managed_nested_path() {
  local dir="$1" rel="$2" task="${3:-}" s
  [ -n "$task" ] || return 1
  for s in $(silvae_nested_managed_suffixes "$task" "$dir"); do
    case "$rel" in "$s"|"$s"/*) return 0;; esac
  done
  return 1
}

silvae_unexpected_untracked() {
  local unit="$1" dir="$2" task="${3:-}" p files
  files="$(g "$dir" ls-files --others --exclude-standard)" || return 1
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    silvae_is_allowed_local_path "$unit" "$p" && continue
    silvae_is_managed_nested_path "$dir" "$p" "$task" && continue
    printf '%s\n' "$p"
  done <<< "$files"
}

silvae_assert_clean() {
  local dir="$1" unit="$2" task="${3:-}" d unexpected p
  d="$(tracked_dirty "$dir")"
  unexpected="$(silvae_unexpected_untracked "$unit" "$dir" "$task")" || { red "  无法读取未跟踪文件: $dir"; return 1; }
  [ "$d" -eq 0 ] && [ -z "$unexpected" ] || {
    red "  工作树不干净: $d 处已跟踪改动；以下未跟踪文件不在本地文件白名单内："
    [ -z "$unexpected" ] || printf '%s\n' "$unexpected" | sed 's|^|    |'
    return 1
  }
  for p in MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
    if g "$dir" rev-parse -q --verify "$p" >/dev/null 2>&1; then
      red "  存在未完成的 Git 操作 $p ($dir)"; return 1
    fi
  done
  return 0
}

silvae_unit_of_path() {   # 输入含 dev/mrg-* 的路径，返回单元（最长前缀）
  local p="$1" u best=""
  for u in $(silvae_units); do
    case "$p" in "$WORKTREE_DIR"/*"/dev/$u"*) [ "${#u}" -gt "${#best}" ] && best="$u";; esac
    case "$p" in "$WORKTREE_DIR"/*"/mrg-"*/"$u"*) [ "${#u}" -gt "${#best}" ] && best="$u";; esac
  done
  echo "$best"
}

silvae_task_of_path() {   # 输入路径，返回任务名（WORKTREE_DIR 下第一层）
  local p="$1" rest
  rest="${p#$WORKTREE_DIR/}"; [ "$rest" = "$p" ] && { echo ""; return; }
  echo "${rest%%/*}"
}

silvae_units_for_task() {   # 该任务已有 dev 检出的单元
  local t="$1" u
  for u in $(silvae_units); do
    [ -d "$(dev_dir "$u" "$t")" ] && echo "$u"
  done | LC_ALL=C sort
}

silvae_units_for_task_any() { # dev 或任一受支持沙盘还存在；供 status 展示残留沙盘
  local t="$1" u target found
  for u in $(silvae_units); do
    found=0; [ -d "$(dev_dir "$u" "$t")" ] && found=1
    for target in $SILVAE_TARGETS; do [ -d "$(mrg_dir "$u" "$t" "$target")" ] && found=1; done
    [ "$found" = 1 ] && echo "$u"
  done | LC_ALL=C sort
}

# ── 任务、目标与基线 ────────────────────────────────────────────────
silvae_is_protected_branch() {
  local b
  b="$(printf '%s' "${1#refs/heads/}" | tr '[:upper:]' '[:lower:]')"
  case "$b" in
    test|develop|dev|pre|uat|stage|sit|main|master|prod|production|release|hotfix) return 0;;
    *) return 1;;
  esac
}

silvae_task_is_safe() {
  local task="$1"
  [ -n "$task" ] && [ "${#task}" -le 72 ] || return 1
  case "$task" in
    */*|*" "*|*~*|*^*|*:*|*"?"*|*"*"*|*"["*|*"\\"*|*$'\t'*|*$'\n'*) return 1;;
  esac
  git check-ref-format --branch "$task" >/dev/null 2>&1
}

silvae_validate_task() {
  local task="$1" mode="${2:-existing}"
  silvae_task_is_safe "$task" || { red "任务名非法或长度超过 72: $task"; return 1; }
  if [ "$mode" = new ] && silvae_is_protected_branch "$task"; then
    red "任务名不能直接是测试/生产等受保护分支名: $task"; return 1
  fi
  return 0
}

silvae_target_is_legal() {
  local t
  for t in $SILVAE_TARGETS; do [ "$t" = "$1" ] && return 0; done
  return 1
}

silvae_validate_target() {
  silvae_target_is_legal "$1" || { red "目标只允许 test/develop/pre/main/master/deploy（deploy 仅客户任务），收到: $1"; return 1; }
}

meta_of() { local m; m="$(silvae_repo_meta "$1")"; [ -n "$m" ] && echo "$m" || echo "auto|"; }

base_of() {
  local repo="$1" d ov oh b t best="" bestt=-100
  d="$WORKER_DIR/$repo"
  ov="$(meta_of "$repo")"; ov="${ov%%|*}"
  if [ -n "$ov" ] && [ "$ov" != "auto" ]; then echo "$ov"; return; fi
  for b in master main; do
    if g "$d" rev-parse --verify --quiet "refs/heads/$b" >/dev/null; then
      t="$(g "$d" log -1 --format=%ct "refs/heads/$b" 2>/dev/null || echo 0)"
      [ -n "$t" ] || t=0
      if [ "$t" -ge "$bestt" ]; then bestt="$t"; best="$b"; fi
    fi
  done
  [ -n "$best" ] && { echo "$best"; return; }
  oh="$(g "$d" symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null | sed 's|origin/||')"
  case "$oh" in ""|test|develop|dev|pre|uat|stage) oh="";; esac
  [ -n "$oh" ] && { echo "$oh"; return; }
  echo master
}

silvae_ref_is_safe() {
  local ref="$1"
  [ -n "$ref" ] && [ "$ref" != - ] || return 1
  case "$ref" in origin/*|refs/*|/*|*..*|*" "*|*$'\t'*|*$'\n'*) return 1;; esac
  git check-ref-format --branch "$ref" >/dev/null 2>&1
}

silvae_policy() {
  local unit="$1" customer="$2" policy base test deploy extra
  [ "$customer" != - ] || return 1
  case " $(silvae_customers "$unit") " in *" $customer "*) ;; *) return 1;; esac
  policy="$(silvae_delivery_policy "$unit" "$customer")" || return 1
  base=""; test=""; deploy=""; extra=""
  IFS='|' read -r base test deploy extra <<< "$policy"
  [ -z "$extra" ] && silvae_ref_is_safe "$base" && silvae_ref_is_safe "$deploy" || return 1
  { [ "$test" = - ] || silvae_ref_is_safe "$test"; } || return 1
  # 硬边界①：客户基线不得是环境集成分支（main/master 合法，test/develop/dev/pre 等禁止）
  case "$base" in test|develop|dev|pre|uat|stage|sit) return 1;; esac
  printf '%s|%s|%s\n' "$base" "$test" "$deploy"
}

silvae_policy_base_for() {
  local unit="$1" customer="$2" policy base test deploy
  policy="$(silvae_policy "$unit" "$customer")" || return 1
  IFS='|' read -r base test deploy <<< "$policy"
  echo "$base"
}

silvae_base_for() {
  local unit="$1" task="$2" customer base
  silvae_task_policy_guard "$task" || return 1
  customer="$(silvae_task_customer "$task")"
  if [ "$customer" = - ]; then base_of "$unit"; return; fi
  base="$(silvae_policy_base_for "$unit" "$customer")" || { red "  单元 $unit 没有客户 $customer 的合法交付策略"; return 1; }
  echo "$base"
}

silvae_resolve_target() {
  local unit="$1" task="$2" requested="$3" customer policy base test deploy
  silvae_task_policy_guard "$task" || return 1
  customer="$(silvae_task_customer "$task")"
  if [ "$customer" = - ]; then
    [ "$requested" != deploy ] || { red "  默认任务没有 deploy 逻辑目标，请使用 main/master"; return 1; }
    silvae_target_is_legal "$requested" || return 1
    echo "$requested"
    return 0
  fi
  policy="$(silvae_policy "$unit" "$customer")" || return 1
  IFS='|' read -r base test deploy <<< "$policy"
  case "$requested" in
    test) [ "$test" != - ] || { red "  客户 $customer 未配置测试目标"; return 1; }; echo "$test";;
    deploy) echo "$deploy";;
    *) red "  客户任务只允许逻辑目标 test/deploy；通用 main/master 合并请另开默认任务"; return 1;;
  esac
}

silvae_is_delivery_branch() {
  local unit="$1" branch="$2" c policy base test deploy
  for c in $(silvae_customers "$unit"); do
    policy="$(silvae_policy "$unit" "$c" 2>/dev/null)" || continue
    IFS='|' read -r base test deploy <<< "$policy"
    for policy in "$base" "$test" "$deploy"; do [ "$policy" != - ] && [ "$branch" = "$policy" ] && return 0; done
  done
  return 1
}

silvae_is_protected_for_unit() {
  local unit="$1" branch="$2"
  silvae_is_protected_branch "$branch" || silvae_is_delivery_branch "$unit" "$branch"
}

# 拒绝把共享环境分支或任一客户交付历史的独有提交带入任务。
# 能机检的是 merge 血缘；cherry-pick 副本没有血缘，仍必须靠 MR 净 diff 复核。
silvae_assert_task_history() {
  local unit="$1" task="$2" sha="$3" base="$4" c policy b t d candidate
  {
    printf '%s\n' test develop dev pre uat stage sit
    for c in $(silvae_customers "$unit"); do
      policy="$(silvae_policy "$unit" "$c" 2>/dev/null)" || continue
      IFS='|' read -r b t d <<< "$policy"
      for candidate in "$b" "$t" "$d"; do [ "$candidate" != - ] && printf '%s\n' "$candidate"; done
    done
  } | awk 'NF && !seen[$0]++' | while IFS= read -r candidate; do
    [ "$candidate" != "$base" ] || continue
    g "$WORKER_DIR/$unit" rev-parse --verify --quiet "refs/remotes/origin/$candidate" >/dev/null || continue
    # 已成为任务基线一部分的历史是合法的；只拦基线之外的独有历史。
    g "$WORKER_DIR/$unit" merge-base --is-ancestor "origin/$candidate" "origin/$base" && continue
    if g "$WORKER_DIR/$unit" merge-base --is-ancestor "origin/$candidate" "$sha"; then
      red "  任务 $task 包含基线外环境/客户分支历史: origin/$candidate"
      return 1
    fi
  done
}

silvae_base_is_legal() {
  case "$1" in main|master) return 0;; *) return 1;; esac
}

# 默认任务只允许 main/master；客户任务必须命中显式策略，不能传任意基线。
silvae_base_is_legal_for_task() {
  local unit="$1" task="$2" base="$3" customer expected
  customer="$(silvae_task_customer "$task")"
  if [ "$customer" = - ]; then silvae_base_is_legal "$base"; return; fi
  expected="$(silvae_policy_base_for "$unit" "$customer" 2>/dev/null)" || return 1
  [ "$base" = "$expected" ]
}

# ── 状态 ────────────────────────────────────────────────────────────
tracked_dirty() { g "$1" status --porcelain -uno | wc -l | tr -d ' '; }
untracked_n()   { g "$1" ls-files --others --exclude-standard 2>/dev/null | wc -l | tr -d ' '; }
ignored_n()     { g "$1" status --porcelain --ignored 2>/dev/null | awk '$1=="!!"{n++} END{print n+0}'; }

has_worktree_branch() {
  # awk 读完全部输入再判定，避免 grep -q 提前退出在 pipefail 下触发 SIGPIPE 假阴性。
  g "$WORKER_DIR/$1" worktree list --porcelain \
    | awk -v b="$2" '/^branch /{sub("refs/heads/","",$2); if ($2==b) f=1} END{exit !f}'
}

# 该单元的 worktree 列表里是否有位于（或等于）指定目录的检出（规整 git 的 Windows 路径后比较）
silvae_has_worktree_under() {
  local unit="$1" want="$2" wt wtp
  while IFS= read -r wt; do
    [ -n "$wt" ] || continue
    wtp="$(silvae_path_norm "$wt")"
    case "$wtp" in "$want"|"$want"/*) return 0;; esac
  done <<< "$(g "$WORKER_DIR/$unit" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')"
  return 1
}

# 列出该单元在 WORKTREE_DIR 之外、也不是 worker 主检出的 worktree 路径（silvae 管不到的裸/临时 worktree）
silvae_stray_worktrees() {
  local unit="$1" wt c root_wk root_wt
  root_wk="$(silvae_canonical_dir "$WORKER_DIR" 2>/dev/null)" || root_wk="$WORKER_DIR"
  root_wt="$(silvae_canonical_dir "$WORKTREE_DIR" 2>/dev/null)" || root_wt="$WORKTREE_DIR"
  while IFS= read -r wt; do
    [ -n "$wt" ] || continue
    wt="$(silvae_path_norm "$wt")"
    c="$(silvae_canonical_dir "$wt" 2>/dev/null)" || c="$wt"
    case "$c" in
      "$root_wk/$unit"|"$root_wt"/*) continue;;
      *) printf '%s\n' "$wt";;
    esac
  done <<< "$(g "$WORKER_DIR/$unit" worktree list --porcelain 2>/dev/null | sed -n 's/^worktree //p')"
}

silvae_dev_branch() {   # 状态展示用真实分支；无检出时使用登记/预期分支
  local d; d="$(dev_dir "$1" "$2")"
  if [ -d "$d" ]; then g "$d" symbolic-ref --short HEAD 2>/dev/null && return; fi
  silvae_expected_dev_branch "$1" "$2"
}

# 0=开发分支相对其分叉基线有净改动；1=无改动；2=无法判断。
silvae_dev_is_changed() {
  local unit="$1" task="$2" dir base rc
  dir="$(dev_dir "$unit" "$task")"; base="$(silvae_base_for "$unit" "$task")" || return 2
  silvae_base_is_legal_for_task "$unit" "$task" "$base" || return 2
  g "$WORKER_DIR/$unit" rev-parse --verify --quiet "refs/remotes/origin/$base" >/dev/null || return 2
  g "$dir" diff --quiet "origin/$base...HEAD" >/dev/null 2>&1; rc=$?
  case "$rc" in 1) return 0;; 0) return 1;; *) return 2;; esac
}

silvae_where() {
  local cwd unit rest task kind base up tree n
  cwd="$(cd "${1:-$PWD}" 2>/dev/null && pwd)" || { echo "目录不存在"; return 2; }
  echo "目录  : $cwd"
  echo "worker : $WORKER_DIR"
  echo "工作区 : $WORKTREE_DIR"
  if ! g "$cwd" rev-parse --git-dir >/dev/null 2>&1; then
    # 不是 git 仓 ≠ 无处可去：先识别是不是 silvae 管理目录，给出可执行的下一步
    case "$cwd" in
      "${WORKER_DIR%/}")
        n="$(silvae_units | wc -l | tr -d ' ')"
        echo "状态  : worker 仓库总管（顶层不是 git 仓，这是预期设计：单元检出在子目录）"
        echo "单元  : ${n} 个；只读侦查就在 <组>/<仓> 子目录里做"
        echo "下一步: silvae units 列单元；git -C <单元> log 看历史；silvae find <关键词> 定位代码"
        return 0;;
      "${WORKER_DIR%/}"/*)
        echo "状态  : worker 子目录（单元检出在 <组>/<仓> 层；本层不是 git 仓属预期）"
        echo "下一步: silvae units 确认单元；只读侦查用 git -C <组>/<仓> log/grep"
        return 0;;
      "${WORKTREE_DIR%/}")
        echo "状态  : 任务工作区根（一个任务一个子目录）"
        echo "下一步: silvae status 总览；git 检出在 dev|mrg-<目标>/<组>/<仓> 叶子目录"
        return 0;;
      "${WORKTREE_DIR%/}"/*)
        echo "状态  : 任务工作区内（本层不是 git 仓属预期）"
        echo "下一步: git 检出在 dev|mrg-<目标>/<组>/<仓> 叶子目录；全局看 silvae status"
        return 0;;
      *)
        echo "状态  : 不是 git 仓（也不在 worker / 任务工作区里）"
        return 3;;
    esac
  fi
  echo "分支  : $(g "$cwd" symbolic-ref --short HEAD 2>/dev/null || echo '<detached>')"
  up="$(g "$cwd" rev-parse --abbrev-ref '@{u}' 2>/dev/null || true)"
  echo "上游  : ${up:-<无>}"
  case "$cwd" in
    "$WORKTREE_DIR"/*)
      task="$(silvae_task_of_path "$cwd")"; unit="$(silvae_unit_of_path "$cwd")"
      case "$cwd" in
        "$WORKTREE_DIR/$task/dev/"*) tree=dev;;
        "$WORKTREE_DIR/$task/mrg-"*/"$unit"*) tree="$(echo "${cwd#$WORKTREE_DIR/$task/}" | cut -d/ -f1)";;
        *) tree="(子目录)";;
      esac
      echo "状态  : 在 worktree 里"
      echo "任务  : $task   树: $tree   客户: $(silvae_task_customer "$task")"
      echo "单元  : ${unit:-未知}"
      [ -n "$unit" ] && echo "基线  : origin/$(silvae_base_for "$unit" "$task")"
      ;;
    *)
      echo "状态  : 不在 worktree 里（旧检出）"
      local in_sys=0 branch
      case "$cwd" in "$WORKER_DIR"/*) in_sys=1;; esac
      [ "$in_sys" = 0 ] && echo "提示  : 此仓不在 worker 体系内，silvae 管不到它的登记；可先放入 worker，或用 silvae adopt 把活迁入任务"
      branch="$(g "$cwd" symbolic-ref --short HEAD 2>/dev/null)"
      if [ -n "$branch" ] && silvae_is_protected_branch "$branch"; then
        echo "判断  : 停在受保护分支 ${branch}（环境/交付分支）——不要在这里干活"
        if [ "$in_sys" = 1 ]; then echo "下一步 : 新任务走 silvae new"; else echo "下一步 : 先放入 worker，或用 silvae adopt 迁入任务"; fi
      elif [ "$(tracked_dirty "$cwd")" -gt 0 ] || [ "$(untracked_n "$cwd")" -gt 0 ]; then
        echo "判断  : 有未提交内容 → 这活还在进行，原地干完 或 silvae adopt <任务> <本目录> 迁移"
      else
        echo "判断  : 停在特性分支但工作区干净 → 可能已完成/搁置；要接着干就 silvae adopt"
      fi
      [ "$in_sys" = 0 ] && echo "注    : 以上判断仅按本目录的 git 状态推断，不含 MR 在跑、其他检出同分支等信息"
      ;;
  esac
  echo "脏    : $(tracked_dirty "$cwd") 处已跟踪改动 / $(untracked_n "$cwd") 个未跟踪文件"
}

# ── 端口 ────────────────────────────────────────────────────────────
# ── 端口分配/清理的跨任务串行化（.ports 读改写竞态防护；陈旧锁 >60s 可抢占）──
silvae_ports_lock() {
  local lock="$WORKTREE_DIR/.ports.lock" tries=0 now mtime
  until mkdir "$lock" 2>/dev/null; do
    tries=$(( tries + 1 ))
    if [ "$tries" -gt 100 ]; then rmdir "$lock" 2>/dev/null || true; return 1; fi
    now="$(date +%s)"; mtime="$(stat -f %m "$lock" 2>/dev/null || stat -c %Y "$lock" 2>/dev/null || echo "$now")"
    [ $(( now - mtime )) -gt 60 ] && { rm -rf "$lock"; continue; }
    sleep 0.1
  done
  return 0
}
silvae_ports_unlock() { rmdir "$WORKTREE_DIR/.ports.lock" 2>/dev/null || true; }

port_for_task() {
  local task="$1" reg="$WORKTREE_DIR/.ports"
  mkdir -p "$WORKTREE_DIR"; touch "$reg"
  local hit; hit="$(awk -F'\t' -v t="$task" '$1==t{print $2}' "$reg" | head -1)"
  if [ -n "$hit" ]; then echo $(( PORT_BASE + hit * PORT_STEP )); return; fi
  silvae_ports_lock || die "端口分配锁长期被占用: $WORKTREE_DIR/.ports.lock"
  # 新环境首个任务用序号 0（端口 = PORT_BASE）；已有登记（含旧版 1 起序号）原样保留，新任务取当前最大序号 + 1
  local max next
  max="$(awk -F'\t' 'NF>=2{if($2+0>m)m=$2+0; n++} END{if(n)print m; else print -1}' "$reg")"
  next=$(( max + 1 ))
  printf '%s\t%s\n' "$task" "$next" >> "$reg"
  silvae_ports_unlock
  echo $(( PORT_BASE + next * PORT_STEP ))
}

# ── 本地文件搬运 ────────────────────────────────────────────────────
silvae_link_local_tools() {
  local unit="$1" dst="$2" rel src
  for rel in $SILVAE_AUTO_LINK_PATHS; do
    src="$WORKER_DIR/$unit/$rel"
    { [ -e "$src" ] || [ -L "$src" ]; } || continue
    if [ -e "$dst/$rel" ] || [ -L "$dst/$rel" ]; then
      [ -L "$dst/$rel" ] && continue
      # 仓库自己跟踪该工具路径（如仓库跟踪 .claude/CLAUDE.md）：检出里的真实目录/文件
      # 属于仓库内容，不建软链、不报错。
      if [ -n "$(g "$dst" ls-files -- "$rel" | head -1)" ]; then
        dim "  keep  ${rel}（仓库已跟踪内容，不建软链）"
        continue
      fi
      red "  本地工具路径已存在且不是软链: $dst/$rel"; return 1
    fi
    silvae_make_dir_link "$src" "$dst/$rel" || return 1
    dim "  link  $rel -> worker"
  done
  return 0
}

carry_local_files() {
  local repo="$1" dst="$2" rules f rel mode src
  rules="$(meta_of "$repo")"; rules="${rules#*|}"
  [ -z "$rules" ] && return 0
  local IFS=','
  for f in $rules; do
    rel="${f%=*}"; mode="${f##*=}"; src="$WORKER_DIR/$repo/$rel"
    if [ ! -f "$src" ]; then yellow "  ! 本地文件不存在，跳过: $src"; continue; fi
    if [ "$mode" = "symlink" ]; then
      if [ "$SILVAE_WINDOWS" = 1 ]; then
        mkdir -p "$dst/$(dirname "$rel")" && cp -p "$src" "$dst/$rel" && dim "  cp  ${rel}（Windows：symlink 规则按拷贝）"
      else
        ln -sfn "$src" "$dst/$rel" && dim "  ln  $rel -> 主仓"
      fi
    else mkdir -p "$dst/$(dirname "$rel")" && cp -p "$src" "$dst/$rel" && dim "  cp  $rel"; fi
  done
}
