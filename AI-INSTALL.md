# silvae AI 安装引导（AI-INSTALL）

> 给 coding agent 读的安装/配置引导。用户刚 `git clone` 本仓库、说「帮我安装 silvae」「引导我配置」时，
> 按本文件一步步执行。安装完成后的日常开发流程见 `SKILL.md` 与 `agent-rule.md`。

## 你的角色与红线

你负责引导用户完成 silvae 的首次安装/配置，语气简洁、每步先说明再动手。

- 只读诊断先行；任何写入（配置、软链、改文件）前先用 1-2 句说明将要做什么并等用户确认。
- 不覆盖已有配置/文件/指向他处的软链；不删除用户数据；不执行 `git commit` / `git push` / force 操作；不改用户业务仓库。
- 关键选择必须问用户：worker 目录、工作区目录、哪些组用整组检出、为哪些 agent 安装。其余选项给默认值，用户不选就保持默认。
- 不确定命令参数时先 `./silvae help` 或 `./silvae <子命令> --help`，不要猜。
- 本次安装结束后不提交、不推送任何东西。
- 如果本机已安装（`command -v silvae` 有结果且 `~/.config/silvae/config.sh` 已存在）：不要重跑首次安装覆盖，直接做第 6 节体检并询问是否需要调整配置。

## 0. 先介绍 silvae（30 秒版）

讲清以下几点即可（可参考 README.md）：

- 一个任务一个工作区：`$WORKTREE_DIR/<任务>/` 下为涉及的每个仓建 git worktree，并行任务互不干扰。
- 两种目录：`WORKER_DIR` 是只读的「仓库总管」（只 fetch、快进本地基线、管理 worktree，不改业务代码）；`WORKTREE_DIR` 放任务工作区。
- 两种检出规格：普通检出（只检点名单元）与整组检出（`SILVAE_FULL_GROUPS` 列出的组，组根 + 全部子仓一起检入，子仓嵌在组根工作树内；空格分隔可配多组）。
- 主要能力：`new` 建开发检出、`mrg` 合并沙盘 / MR 合并分支、`resync` 主基线回灌测试类分支、`sync` 同步基线进开发分支、`preflight` 冲突预检、`backfill` 回填提交、`adopt` 迁移已有检出、`done` 安全清理；装好后 agent 会自动按 `SKILL.md` 使用。
- 安全边界：worker 只读、默认基线只认 main/master、客户交付走独立策略、生产/客户合并需五要素确认、脚本永不自动 commit/push。
- 安装会写哪些位置：`~/.config/silvae/config.sh`、`~/.local/bin/silvae`（软链）、选定 agent 的 skills/规则（Claude Code：`~/.claude/skills/silvae` 与 `~/.claude/rules/silvae.md` 软链；Codex/OpenCode：skills 软链 + 各自 `AGENTS.md` 的托管块）。

## 1. 环境检查（只读）

在 silvae 仓库根目录执行：

```bash
./silvae init --check
bash --version | head -1
git --version
command -v perl || true
```

判读与处理：

- `bash` 必须 4+。macOS 自带 3.2：确认是否装了 Homebrew bash（`ls /opt/homebrew/bin/bash` 或 `brew --prefix bash`）；若已装，提示用户把 `/opt/homebrew/bin` 放到 PATH 前面（例如 `~/.zshrc` 里 `export PATH="/opt/homebrew/bin:$PATH"`），或本次会话用 `PATH="/opt/homebrew/bin:$PATH"` 前缀运行 `./silvae`。未装则建议 `brew install bash`。注意 `./silvae` 的 shebang 是 `#!/usr/bin/env bash`，认的是 PATH 里的 bash。
- `git` 需 2.38+（`preflight` 用到 `merge-tree --write-tree`）；低于此版本提示升级。
- `perl` 只在跑回归测试 `tests/safety.sh` 时需要，没装不阻塞安装。
- `~/.local/bin` 需在 PATH；不在则提示用户往 shell rc 加 `export PATH="$HOME/.local/bin:$PATH"`，装完后重开终端或 `source`。
- 平台：macOS/Linux 原生；Windows 走 Git Bash（MSYS2），另有换行/长路径注意，见 README「Windows（Git Bash）」；WSL 按 Linux 使用。

## 2. 设置两个目录并发现仓库

这一节要**设置两个目录**（**两个都要，不是二选一**）：worker 存仓库、worktree 放任务工作区。先给默认值，用户回车即用默认。

1. `WORKER_DIR`（仓库总管）：**必须解释**——silvae 只在这里 fetch、快进本地基线、管理 worktree，业务代码永远不在 worker 里改。默认 `~/silvae/worker`。
2. `WORKTREE_DIR`（任务工作区根）：每个任务一个子目录。默认 `~/silvae/worktrees`。

- 两个目录不要相同；worktree 不要嵌套在 worker 里。

然后用只读扫描帮用户把 worker 准备好（任何 clone/软链写入前先征得用户确认）：

- **用户已有集中放仓库的目录**（常见如 `~/repos`、`~/projects`、`~/code`、`~/src`、`~/GitHubRepository`，或用户指定）：只读扫描其中 git 仓库（`find <dir> -maxdepth 4 -name .git -prune`），把识别到的组/仓展示给用户；询问是直接把它作为 `WORKER_DIR`，还是把仓库 clone/软链进默认 worker。定下后进入第 3 步配置检出规格。
- **没有这样的目录**：问用户「你常用的项目放在哪个目录？」；只读扫描该目录下已有项目（每个项目的路径、`origin` 地址、主干分支 main/master）。
  - 向用户展示「从主干 clone 到 worker」的计划（目标 `<WORKER_DIR>/<组>/<仓>`，原项目目录不动），**用户确认后**再逐个执行 `git clone --branch <主干> <origin-url> <目标>`。
  - 若某项目没有可用 origin 或用户不想 clone，可改为软链进 worker（`ln -s <项目> <WORKER_DIR>/<组>/<仓>`）或跳过，逐项让用户决定。
  - 全部到位后运行 `WORKER_DIR="<worker>" ./silvae units` 确认单元已识别，再进入第 3 步。
- **用户暂时没有仓库**：worker 留空即可，按默认普通检出完成安装，之后再把仓库 clone 或软链进 `<worker>/<组>/<仓>`。
- 单元 = worker 下的 `<组>/<仓>`（最多 3 段）；组 = 一级目录名；组根（下含子仓的目录）本身若是 git 仓也可作为单元。
- **已有进行中的项目/分支**：问用户有没有正在做、但不在 silvae 工作区里的需求。有的话先只读 `./silvae where <源目录>`，按 `README.md`「第一次使用：已有的进行中项目怎么办」的决策表处理：快收尾或已有 MR 在跑的原地干完不迁移；还要继续改一段时间的，先演示 `./silvae adopt --dry-run <任务> <源目录>` 给用户看计划，用户确认后再 `./silvae adopt <任务> <源目录>`；全新任务用 `silvae new`。迁移后提醒用户源目录停止改动、自行清理，并先核对/提交迁移出的改动再做 sync/mrg/preflight/backfill。

## 3. 选择检出规格（基于扫描到的组）

若 worker 里已有仓库，先只读扫描并把结果展示给用户：

```bash
WORKER_DIR="<worker>" ./silvae units
WORKER_DIR="<worker>" ./silvae status
```

- 列出扫描出的组，询问哪些组启用**整组检出**：
  - **普通检出**（默认）：`SILVAE_FULL_GROUPS` 留空，只检入 `new` 点名的单元，目录 `dev/<组>/<仓>/` 平铺。
  - **整组检出**：在配置写 `SILVAE_FULL_GROUPS`（空格分隔，可多个组，如 `app frontend`）；选中该组任一子仓或组根时，组根仓（若存在）+ 整组子仓一起检入，子仓嵌套在组根工作树内 `dev/<组>/<子仓>/`。适合组根里有 AGENTS.md / docs / 部署脚本、被相对路径引用的布局。
  - 组名不能含空格。整组扩写只影响 `silvae new`，不影响 `mrg` / `preflight`。
- 如果 worker 为空，跳过本步（默认普通检出）。

## 4. 选择安装的 agent（其他配置默认即可）

- **安装哪些 agent**：只支持 `claude` / `codex` / `opencode` 三种。先只读探测本机装了哪些，再用多选方式问用户（不要开放式提问）：

  ```bash
  command -v claude codex opencode 2>/dev/null
  ls -d "${CODEX_HOME:-$HOME/.codex}" "$HOME/.claude" "$HOME/.config/opencode" 2>/dev/null
  ```

  判读：`claude` = 有命令或 `~/.claude` 目录；`codex` = 有命令或 `${CODEX_HOME:-~/.codex}` 目录；`opencode` = 有命令或 `~/.config/opencode` 目录。
  向用户展示类似：「检测到已安装：claude、codex（未检测到 opencode）。要安装到哪些 agent？可多选：claude / codex / opencode / 全部（默认：检测到的那些）」。用户也可以手动选未检测到的 agent（比如打算稍后安装）。
- **其他配置默认即可**：不要主动拿参数名去问新用户「是否用默认」（新用户看不懂）。直接告诉用户：「其余参数都有默认值，先不用改；以后需要时可以在 `~/.config/silvae/config.sh` 里调整」。只有用户主动问「能自定义什么」或有特殊需求时，才用大白话按下表解释，并按用户选择写入配置：

  - `FEAT_PREFIX`：开发分支名要不要统一加前缀（默认不加，分支名就是任务名；想统一成 `feat/<任务名>` 就写 `feat/`）
  - `MRG_PREFIX`：合并沙盘分支前缀（默认 `mrg`）
  - `PORT_BASE` / `PORT_STEP`：每个任务分到不同本地端口，默认从 5173 开始、每个任务隔 100
  - `EXCLUDED_UNITS`：`--all` 时不想带上的仓库（默认无）
  - `SILVAE_TARGETS`：允许合并的目标分支白名单（默认 test/develop/pre/master/main/deploy）
  - `SILVAE_TOOL_PATHS` / `SILVAE_AUTO_LINK_PATHS`：检出里哪些工具目录要保留、哪些自动软链（一般不用改）
  - `SILVAE_ADOPT_PATH_MAP`：把旧目录检出迁进来时的路径映射（一般不用改）
  - `silvae_repo_meta()`：按仓库固定基线或搬运本地文件（高级，示例见 `examples/config.sh`）
  - `SILVAE_POLICY_FILE`：客户交付策略（默认不启用；启用前必须先创建策略文件，可从 `silvae-policies.sh` 复制修改，否则所有命令会因缺少策略文件直接失败；用户没这需求就不要配）

## 5. 执行安装

- 若 `~/.config/silvae/config.sh` 不存在：把选定的值通过环境变量传给 `init`，让生成的配置带上这些值：

  ```bash
  WORKER_DIR="<worker>" WORKTREE_DIR="<worktree>" SILVAE_FULL_GROUPS="<空格分隔组，无则留空>" ./silvae init --agents <claude,codex,...>
  ```

  （`SILVAE_POLICY_FILE` 只有在文件已存在时才会被写进配置；未创建就不要传。）

- 若配置已存在：`init` 会跳过生成、不覆盖现有内容；如需改配置，先备份（`cp ~/.config/silvae/config.sh ~/.config/silvae/config.sh.bak-$(date +%Y%m%d%H%M%S)`），把 diff 展示给用户确认后，再按 `VAR="${VAR:-值}"` 分层写法编辑，然后重跑 `./silvae init --agents <...>`。
- 用户主动要求改可选参数（步骤 4 表格）：`init` 只自动写 `WORKER_DIR` / `WORKTREE_DIR` / `SILVAE_FULL_GROUPS` / `SILVAE_POLICY_FILE`，其他参数需在用户确认后追加到 `~/.config/silvae/config.sh`（同样用 `${VAR:-值}` 写法）。
- 读 `init` 输出：`✗` 必须修；`!` 是警告/提示（如普通文件不是软链、PATH 缺 `~/.local/bin`、可选 RULE.md/policies 未配），逐条告诉用户含义与处理建议；不要擅自重写/删除已有文件或软链。

## 6. 验证安装

```bash
./silvae init --check                 # 应退出 0、无 ✗
command -v silvae                     # 应输出 ~/.local/bin/silvae（PATH 见上）
silvae where                          # 打印 worker/工作区根路径
silvae units                          # worker 为空时输出为空，属正常
silvae status
```

可选（用户要求时）：在 silvae 仓库根跑回归套件（需 bash 4+ 与 perl）：

```bash
PATH="/opt/homebrew/bin:$PATH" bash tests/safety.sh   # 按实际 bash 路径调整
```

`init --check` 可能对可选能力（RULE.md / 客户策略）给 `!` 提示，不算失败。

## 7. 功能速览与第一次使用

用简洁列表介绍（细节见 `README.md` 与安装后的 `SKILL.md`）：

- `silvae new <任务> <单元...>`：建开发检出（`--all` 全部可派发单元、`--dry-run` 预演、`--no-fetch` 接受旧基线、`--customer` 客户任务）。
- `silvae mrg <任务> <目标> [--branch 名] [--pick SHA]...`：建合并沙盘 / MR 合并分支（生产目标需 `--confirm-production`，且先走五要素确认）。
- `silvae resync <test|develop|pre>`：主基线整体回灌测试类分支；`silvae sync <任务>`：基线同步进开发分支（非快进只暂存）。
- `silvae preflight <任务> <目标>`：固定 SHA 冲突预检；`silvae backfill`：回填额外提交（只暂存）。
- `silvae adopt <任务> <源目录>`：迁移已有检出；`silvae find`：按关键词定位受影响仓；`silvae fetch`：拉最新基线。
- `silvae status` / `ports` / `units` / `where`：查看状态；`silvae done <任务> --yes`：安全清理任务工作区；`silvae unlock`：清理残锁。
- 目录布局：`$WORKTREE_DIR/<任务>/dev/<组>/<仓>`（整组检出时子仓嵌在组根工作树下）、`mrg-<目标>/...`、`resync-<目标>-<日期>/mrg-<目标>/...`。
- 使用方式：装好后直接对 agent 说需求即可（skill 与全局规则已挂载）；脚本永不自动 commit/push，commit/push/MR 会先问用户；生产/客户合并需五要素确认。

建议下一步：

1. 把要开发的仓库 clone（或软链）进 worker：`mkdir -p <worker>/<组> && git clone <url> <worker>/<组>/<仓>`。
2. 试建一个任务：`silvae new DEMO-1 <组>/<仓>`，查看 `silvae status`，体验后 `silvae done DEMO-1 --yes` 清理。

## 8. 收尾汇报

向用户汇总：装了哪些 agent、写入/更新的路径、当前生效配置（worker/工作区/整组组列表/其他自定义项）、扫描到的单元与组、验证结果（哪些 ✓、哪些 `!` 待处理）、下一步建议。不要提交或推送任何改动。
