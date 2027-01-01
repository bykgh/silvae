#!/usr/bin/env bash
# silvae.config.sh — 唯一配置点（被 silvae.lib.sh source，不单独执行）
#
# 分层（低 → 高）：
#   1. 内置默认（本文件，通用值，不含任何私有信息）
#   2. 用户配置  ~/.config/silvae/config.sh（用 SILVAE_USER_CONFIG 可指向别处）
#      写法固定为 VAR="${VAR:-值}"：不覆盖同名环境变量
#   3. 环境变量（WORKER_DIR / WORKTREE_DIR / SILVAE_POLICY_FILE / ...）
#
# 目录约定：
#   <WORKER_DIR>/                只读"仓库总管"：<组>/<仓>/（以 .git 目录判定单元）
#   <WORKTREE_DIR>/<任务>/       一个任务一个工作区
#     ├── dev/<组>/<仓>/         开发检出（分支 = 任务分支）
#     └── mrg-<目标>/<组>/<仓>/  合并沙盘检出（分支 mrg/<任务>-<目标>）

# ── 第 2 层：用户配置（先于默认值；写法见 examples/config.sh）──
SILVAE_USER_CONFIG="${SILVAE_USER_CONFIG:-$HOME/.config/silvae/config.sh}"
# shellcheck disable=SC1090
[ -f "$SILVAE_USER_CONFIG" ] && source "$SILVAE_USER_CONFIG"

# ── 第 3+1 层：环境变量优先，否则内置默认 ──
WORKER_DIR="${WORKER_DIR:-$HOME/silvae/worker}"
WORKTREE_DIR="${WORKTREE_DIR:-$HOME/silvae/worktrees}"

# 整组检出的组：命中后把"组根 + 全部子仓"一次纳入（贴合整树部署/monorepo 布局）
SILVAE_FULL_GROUPS="${SILVAE_FULL_GROUPS:-}"

FEAT_PREFIX="${FEAT_PREFIX:-}"        # 分支前缀（原样拼在任务名前，要 feat/<任务> 就写 feat/）；留空 = 分支名就是任务名
MRG_PREFIX="${MRG_PREFIX:-mrg}"
SILVAE_TARGETS="${SILVAE_TARGETS:-test develop pre master main deploy}"  # 逻辑目标白名单；deploy 仅客户任务，物理分支由策略解析；可在用户配置覆盖
PORT_BASE="${PORT_BASE:-5173}"
PORT_STEP="${PORT_STEP:-100}"

EXCLUDED_UNITS="${EXCLUDED_UNITS:-}"   # 不参与 --all 的单元（空格分隔）

# adopt 反查失败时的路径映射：<旧前缀>=<新前缀>，空替换 = 去前缀（空格分隔；不含结尾 /）
SILVAE_ADOPT_PATH_MAP="${SILVAE_ADOPT_PATH_MAP:-}"

# 本地文件分类：工具路径可在写命令中保留；done 只自动解出"软链"。
SILVAE_TOOL_PATHS="${SILVAE_TOOL_PATHS:-.claude .vscode .idea .cursor .codegraph .serena .zcode}"
SILVAE_AUTO_LINK_PATHS="${SILVAE_AUTO_LINK_PATHS:-.claude .vscode}"
# 构建目录按任意层级的路径组件匹配；只放公认可重建产物，不要加本地配置。
SILVAE_BUILD_DIR_NAMES="${SILVAE_BUILD_DIR_NAMES:-target build dist node_modules .gradle .cache .turbo .next out coverage __pycache__ .pytest_cache}"

# ── 客户交付策略（可选能力）──
# 私有策略放自己机器上（例如 ~/.config/silvae/policies.sh），不要提交进任何公开仓库。
# 未配置时使用内置 no-op 模板（等于不启用客户流程）。
if [ -n "${SILVAE_POLICY_FILE:-}" ]; then
  [ -f "$SILVAE_POLICY_FILE" ] || { echo "缺少 silvae 客户策略文件: $SILVAE_POLICY_FILE" >&2; return 1; }
  # shellcheck disable=SC1090
  source "$SILVAE_POLICY_FILE" || return 1
else
  # shellcheck disable=SC1091
  source "$SILVAE_HOME/silvae-policies.sh"
fi
type silvae_customers >/dev/null 2>&1 || { echo "策略文件未定义 silvae_customers()" >&2; return 1; }
type silvae_delivery_policy >/dev/null 2>&1 || { echo "策略文件未定义 silvae_delivery_policy()" >&2; return 1; }

# 每单元元数据：输出 "<基线|auto>|<本地文件规则>"；可在用户配置中整体覆盖此函数做按仓定制。
# 用户配置在上面已 source：只有用户没有自定义时才落默认实现，不能无条件重定义把人家的覆盖冲掉。
if ! declare -F silvae_repo_meta >/dev/null 2>&1; then
  silvae_repo_meta() {
    case "$1" in
      *) echo "auto|" ;;
    esac
  }
fi
