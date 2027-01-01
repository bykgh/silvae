#!/usr/bin/env bash
# silvae 用户配置示例 —— 拷贝到 ~/.config/silvae/config.sh 按需修改。
#
# 分层：这里的赋值低于同名环境变量、高于内置默认，因此写法必须是 VAR="${VAR:-值}"。
# 不要把公司/客户信息提交进任何公开仓库；客户策略单独放在 SILVAE_POLICY_FILE 指向的私有文件里。
#
# ⚠️ 若启用 SILVAE_POLICY_FILE，必须先创建该文件（哪怕先用内置模板内容），
#    否则所有 silvae 命令会在启动时因"策略文件缺失"直接失败——这是刻意的快失败。

# 仓库总管（只读基线检出）与任务工作区根。下面两个值与内置默认一致，可原样保留：
WORKER_DIR="${WORKER_DIR:-$HOME/silvae/worker}"
WORKTREE_DIR="${WORKTREE_DIR:-$HOME/silvae/worktrees}"

# 整组检出的组（组根 + 全部子仓一次检出，贴合整树部署 / monorepo）。默认空：
# SILVAE_FULL_GROUPS="${SILVAE_FULL_GROUPS:-silvae}"

# 特性分支前缀。默认空（分支名 = 任务名）；要统一前缀才取消注释：
# FEAT_PREFIX="${FEAT_PREFIX:-feat/}"

# 客户交付策略（可选能力）。默认不启用（内置 no-op）；要启用时取消注释并先创建该文件：
# SILVAE_POLICY_FILE="${SILVAE_POLICY_FILE:-$HOME/.config/silvae/policies.sh}"

# adopt 反查失败时的路径映射：<旧前缀>=<新前缀>，空替换 = 去前缀（不含结尾 /，空格分隔）。
# 例：历史检出散落在 ~/GitHubRepository 的旧目录里：
# SILVAE_ADOPT_PATH_MAP="${SILVAE_ADOPT_PATH_MAP:-GitHubRepository/legacy= GitHubRepository/old-layout=silvae}"

# —— 以下均为可选，默认值见 silvae.config.sh；按需取消注释覆盖 ——
# MRG_PREFIX="${MRG_PREFIX:-mrg}"                # 沙盘分支前缀（分支 = mrg/<任务>-<目标>）
# PORT_BASE="${PORT_BASE:-5173}"                 # 任务端口起始值
# PORT_STEP="${PORT_STEP:-100}"                  # 任务端口步长
# EXCLUDED_UNITS="${EXCLUDED_UNITS:-}"           # 不参与 --all 的单元（空格分隔）
# SILVAE_TARGETS="${SILVAE_TARGETS:-test develop pre master main deploy}"  # 逻辑目标白名单
# SILVAE_TOOL_PATHS="${SILVAE_TOOL_PATHS:-.claude .vscode .idea .cursor .codegraph .serena .zcode}"
# SILVAE_AUTO_LINK_PATHS="${SILVAE_AUTO_LINK_PATHS:-.claude .vscode}"
# SILVAE_BUILD_DIR_NAMES="${SILVAE_BUILD_DIR_NAMES:-target build dist node_modules .gradle .cache .turbo .next out coverage __pycache__ .pytest_cache}"

# 按仓元数据覆盖示例（基线固定 + 本地文件搬运规则；整体替换内置 silvae_repo_meta）：
# silvae_repo_meta() {
#   case "$1" in
#     silvae/app) echo "auto|.vscode=copy,config/local.json=copy";;
#     *) echo "auto|";;
#   esac
# }
