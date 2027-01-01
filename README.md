# silvae

**一个任务一个工作区：多仓并行开发、合并预检与回灌，都收口在 `silvae` 的同一套 worktree 里。**
Multi-repo task worktrees with agent guardrails —— 让多个 coding agent 在多个仓库上并行干活，而不必相信它们会守规矩。
自带 Agent Skill（SKILL.md）：`silvae init` 自动挂载进你的 coding agent，说需求就行；命令行也可以直接用。

> **刚克隆本仓库？** 把仓库目录交给你的 coding agent，说「按 AI-INSTALL.md 引导我安装/配置」——它会先体检环境、问清目录与检出规格（普通 / 整组），再执行 `silvae init` 并验证。对应文件：`AI-INSTALL.md`。

> silvae 是拉丁语"森林"：一个任务在涉及的每个仓库里各长出一棵工作树（git worktree），这些树共用同一个 git 对象库——故名。

---

## English TL;DR

`silvae` is a dependency-free bash toolkit (bash + git + standard POSIX utilities; no third-party runtime deps) for
**multi-repo task worktrees with agent guardrails**. It turns "parallel demands × repos × isolated sandboxes" into
single commands, and re-checks its safety invariants before every write — because agents (and humans) make mistakes.

**Model**

- `WORKER_DIR` — a read-only "repo manager": `<group>/<repo>/` clones used only for `fetch`, fast-forwarding the
  local baseline, and managing worktrees (never for editing business code).
- `WORKTREE_DIR/<task>/` — one workspace per task:
  - `dev/<group>/<repo>/` — development checkout (branch = task branch)
  - `mrg-<target>/<group>/<repo>/` — merge sandbox (branch = `mrg/<task>-<target>`, or any name given with `--branch`)
- A "unit" is `<group>/<repo>` (pure directory scan, no registration). Optional **full-group checkout**
  (`SILVAE_FULL_GROUPS`) checks out the group-root repo (if it is a unit) plus every sub-repo, nested inside the
  group root's worktree.
- Per-task registry files: `.branches` and `.tasks` (append-only), `.ports` (port = `PORT_BASE + seq × PORT_STEP`),
  and `.locks/<task>` (task-level mutual exclusion with liveness checks).

**Safety — what makes it more than "yet another worktree script"**

- Before any write (`sync` / `preflight` / `mrg` / `backfill` / `done`), each existing dev/mrg worktree is verified:
  valid unit path; same git common dir as the expected worker repo; standalone repo root; not detached; branch is
  neither protected (`main/master/dev/test/develop/pre/...`) nor a customer delivery branch; branch equals the
  expected/registered branch; tree is clean; no merge/cherry-pick/revert in progress. Any violation exits non-zero —
  never bypass it with `--force`.
- It **never** auto-commits, auto-pushes, force-anything, resolves conflicts, or opens MRs. Non-fast-forward
  `sync`/`mrg` merges and `backfill --pick` only stage changes. `preflight` touches nothing except remote-tracking
  refs and `merge-tree` objects.
- Production/customer-delivery targets (`main`/`master`/`deploy`) require the five-element confirmation gate
  (`--confirm-production`); test targets need `--allow-test-exception` unless you are creating a named MR branch
  (`mrg --branch`).
- Customer delivery policies are fingerprint-protected against silent drift; merge-history lineage is
  machine-checked (cherry-pick copies still require human MR review).
- All worktrees live inside `WORKTREE_DIR`: `silvae status` lists worktrees found outside it, and `silvae done`
  warns about them (warn only, never deletes).

**Commands (short list)**

| Goal | Command |
|---|---|
| Create dev worktrees for a task | `silvae new <task> <unit...>` (`--all --yes`, `--dry-run`, `--no-fetch`) |
| Sync the baseline into the task branch (stage-only on non-ff) | `silvae sync <task> [unit...]` |
| Pre-merge conflict check at pinned SHAs | `silvae preflight <task> <target>` |
| Merge sandbox OR named MR branch | `silvae mrg <task> <target> [--branch <name>] [--pick <sha>]... [--allow-test-exception\|--confirm-production]`（`--pick` accepts short or full SHA; auto-expands per repo） |
| Backfill sandbox-only commits into dev (stage only) | `silvae backfill <task> <target> [--unit <u>] [--pick <sha>]`（同上，接受短 SHA） |
| Baseline → test-branch backfill workspace | `silvae resync <test\|develop\|pre> [unit...]` |
| Migrate in-flight work (source dir stays read-only) | `silvae adopt [--dry-run] [--customer <c>] <task> <src-dir>` |
| Fetch + fast-forward worker baselines | `silvae fetch [--customer <c>] [--no-local] [unit...]` |
| Find affected repos by keyword | `silvae find [--unit <u>]... <keyword...>` |
| Diagnose "where am I" | `silvae where [dir]` |
| Clean up a task | `silvae done <task> [--yes]` |
| Init / health check (multi-agent install) | `silvae init [--check] [--agents claude,codex,opencode]` |

**Quick start**

```bash
git clone <this repo> && cd silvae
./silvae init        # idempotent: config skeleton + command symlink + agent installs (default: claude)
silvae help          # all subcommands
bash tests/safety.sh # self-contained regression suite (synthetic repos under /tmp; ~201 assertions)
```

Requirements: bash 4+, git 2.38+ (`merge-tree --write-tree`), `~/.local/bin` on PATH; `perl` for the test suite.
On Windows use Git Bash (bundled with Git for Windows): `silvae init` installs a wrapper script, a directory junction
for the skill, and a managed copy of the agent rule — see the Windows section below.
Exit codes: 0 ok; `where` 2 = directory missing, 3 = not a git repo and not under worker/worktrees; `find` 2 = no
match; other failures exit 1. The Chinese sections below are the full reference; `silvae help` is authoritative.

---

## 它解决什么问题

Agent 时代的第一矛盾：**你同时开 3 个 agent，它们钻进同一份检出互相踩文件。**
git worktree 是标准答案——但截至撰写时，现成工具在"一个任务跨多个仓"这件事上，大多只做到单仓检出这一层：

- ADE 类（Orca / Paradev / T3 Code…）：基本单位是单仓 worktree；Orca 自 2026-12 起支持多仓项目（每个成员仓一个 worktree、共享面板），
  但没有任务登记、合并沙盘和交付策略；
- Claude Code 的 `--worktree` / Agent Teams：单仓。

这些工具与 silvae 是**分层关系**而非竞争：宿主管"agent 在哪跑、终端/浏览器/编排怎么给"，
silvae 管"多仓工作树怎么开、怎么合、怎么收"。可以只用其一；也可以宿主用 Orca、
检出全走 silvae（Orca 只挂 folder workspace、不建 worktree）。

而真实开发的两种常态都是乘法：**同一个项目上多个需求并行**（各自错峰合并 test/主干，
后来者要先吸收先合者的内容），以及**一个需求横跨 lib + N 个服务 + 前端**（每仓一条分支、
每仓一次同步、每仓一次合并预检）——手工做就是记忆负担，交给 agent 做就是事故温床。

silvae 把这件事变成一个以**任务为中心**的机械流程，并且假设操作者（人或 agent）
随时会犯错：所有会改动工作树/索引/本地分支的命令，都必须先通过写前断言。

## 模型（记住这一张图）

```text
<WORKER_DIR>/                仓库总管（业务文件只读）：<组>/<仓>/，只 fetch + 本地基线 ff 快进 + worktree 管理
<WORKTREE_DIR>/<任务>/       一个任务一个工作区
├── dev/<组>/<仓>/           开发检出（分支 = 任务分支）
└── mrg-<目标>/<组>/<仓>/    合并沙盘检出（分支 mrg/<任务>-<目标>）
```

- **单元** = 相对 worker 目录的路径（`<仓>`、`<组>/<仓>` 或更深的 `<组>/<子组>/<仓>`，最多 3 段），组即一级目录；
  单元发现是对 worker 目录的纯目录扫描（找 `.git`，跳过路径中含 `/.` 段的单元），无需登记；`silvae units` 列出全部单元。
- **可派发单元** = 全部单元去掉组根（下面还有子单元的那个目录）和 `EXCLUDED_UNITS`：`--all`、不传单元的 `fetch` / `find`、
  `adopt` 反查都以它为范围。组根默认不派发，但整组检出时会随整组一起检入。
- **两种检出方式**：默认是**普通检出**（只检入 `new` 点名的单元）；配置 `SILVAE_FULL_GROUPS` 后进入**整组检出**
  （选中组里任一单元时把组根仓 + 全部子仓一起检入，子仓检出嵌在组根工作树内）。差别、配置方法与注意事项见下节。
- **分支命名**：开发分支 = `FEAT_PREFIX` + 任务名（默认无前缀，就是任务名）；沙盘分支 = `<MRG_PREFIX>/<任务>-<目标>`（默认 `mrg/<任务>-<目标>`）。
  任务名 ≤72 字符，不能含 `/ 空格 ~ ^ : ? * [ \`、`..` 等（最终由 `git check-ref-format` 判定）；新任务名不能直接是受保护分支名（main/master/test/develop/pre/…）。
- **状态文件**（都在 `<WORKTREE_DIR>/` 下，见下表）。

| 文件 | 字段 | 语义 |
|---|---|---|
| `.branches` | `任务\t单元\t树\t分支\towned\tactive`（`树` = `dev` 或 `mrg-<目标>`） | 分支登记，**只追加**；同一 (任务,单元,树) 以最后一行为准；`owned=1` 表示 silvae 创建（`done` 会尝试 `git branch -d`，非受保护且已合并才成功），`0` 表示既有分支（`adopt` 迁入或复用，`done` 保留）；`mrg` 树的预期分支以登记为准（`mrg --branch` / `resync` 会登记自定义分支名） |
| `.tasks` | `任务\t客户\tactive\t策略指纹` | 任务-客户绑定，**只追加**；`客户=-` 表示默认流程（指纹为 `none`，不参与策略防漂移）；客户任务指纹按该客户在所有单元的策略行计算。任务名与首次绑定的客户永久一致（含已收尾任务不能改绑） |
| `.locks/<任务>/` | `pid`、`started`、`command` | 任务级互斥锁（`mkdir` 原子抢锁）；`new`（非 dry-run）/`adopt`/`sync`/`preflight`/`mrg`/`backfill`/`done` 持有 |
| `.ports` | `任务\t序号` | 端口登记，端口 = `PORT_BASE + 序号 × PORT_STEP`（新环境序号 0 起）；`done` 时移除 |
| `.ports.lock/` | 目录锁 | `.ports` 读改写的短临界区锁（超过 60s 视为陈旧可抢占） |

- **worker 顶层不是 git 仓**（它是单元容器，这是预期设计）：`silvae where` 对
  worker / 任务工作区目录会直接说明这一点并给出下一步，而不是只丢一句"不是 git 仓"。
- **端口**：每个任务分配一个稳定的本地服务端口（`PORT_BASE` + 序号 × `PORT_STEP`；新环境序号从 0 起，首个任务 = `PORT_BASE`，默认 5173；
  已有 `.ports` 登记原样保留，新任务取当前最大序号 + 1），
  并行任务的 dev server 互不冲突；`silvae ports` 按当前配置换算 `.ports` 里的序号查看（改 `PORT_BASE`/`PORT_STEP` 会整体平移已有任务的端口）。
- **基线与 worker 本地分支**：worker 里每个单元一般停在基线同名的本地分支上；
  `silvae fetch` 把它 ff-only 快进到 `origin/<基线>`（只在本地位于基线分支、无已跟踪改动、能 ff 时才动，否则跳过并提示）；
  写命令的对账基准始终是 `origin/<基线>`（各自 fetch 核对，本地分支快进失败不拦写命令）。
  基线判定：`silvae_repo_meta` 显式指定时用显式值；`auto` 时看本地 `master`/`main` 分支的提交时间，较新者胜（相同取 `main`），
  都没有再看 `origin/HEAD`（排除 test/develop/dev/pre/uat/stage），兜底 `master`。
  注意**默认任务的基线只接受 main/master 白名单**：`silvae_repo_meta` 的显式值只能在这两者间做确定性选择；要别的基线走"指定基线策略"。

## 两种检出方式：普通检出 vs 整组检出

区别只在 `silvae new` 检入哪些仓、目录怎么排；检出之后，`sync` / `preflight` / `mrg` / `backfill` / `done` 处理的都是"该任务的 dev 单元"，命令本身不区分模式。

| | 普通检出（默认） | 整组检出（配置 `SILVAE_FULL_GROUPS`） |
|---|---|---|
| 怎么开启 | 无需配置（`SILVAE_FULL_GROUPS` 留空） | 在 `~/.config/silvae/config.sh` 写 `SILVAE_FULL_GROUPS="${SILVAE_FULL_GROUPS:-<组名> [<组名>...]}"`（空格分隔多个组），或用同名环境变量；`silvae init` 首次生成配置时也会把当时环境里的 `SILVAE_FULL_GROUPS` 写进去 |
| 检入哪些仓 | 只检入 `new` 点名的单元（`--all` = 全部可派发单元） | 点名单元所在的组命中名单时，自动扩写为：组根仓（`<组>` 本身是单元时）+ 该组全部子仓 |
| 目录布局 | `dev/<组>/<仓>/`（按单元路径平铺） | 组根在 `dev/<组>/`，子仓检出**嵌在组根工作树内**：`dev/<组>/<子仓>/`（沙盘 `mrg-<目标>/...` 同理） |
| 组根仓 | 不参与（组根不是可派发单元） | 是单元时一并检出 |
| 适合 | 只改某几个仓，不需要组根仓里的 AGENTS.md / docs / 部署脚本 | 组根仓有整树文件（AGENTS.md、docs/、部署脚本等），子仓或工具按相对路径引用它们 |
| 清洁校验 | 普通规则 | 组根工作树里嵌着的"本任务子单元检出"自动豁免（是合法状态，不算杂散文件） |
| `mrg` / `preflight` | 只处理相对开发基线有净改动的单元 | 同样只处理有净改动的仓（整组检出 ≠ 整组合并），没改动的上下文仓自动跳过 |
| `done` | 逐单元移除 | 单元倒序（子仓先、组根后）移除，一次清干净 |

### 普通检出（默认，无需配置）

```bash
# SILVAE_FULL_GROUPS 留空（默认）
silvae new DEMO-142-订单导出CSV silvae/app silvae/lib
# 目录：
#   <WORKTREE_DIR>/DEMO-142-订单导出CSV/dev/silvae/app
#   <WORKTREE_DIR>/DEMO-142-订单导出CSV/dev/silvae/lib
```

同一组里多个仓一起改就直接都点名（如 `silvae/app silvae/lib`），不会顺带检出组根或其它子仓。

### 整组检出（按组配置）

```bash
# ~/.config/silvae/config.sh（空格分隔多个组）
SILVAE_FULL_GROUPS="${SILVAE_FULL_GROUPS:-silvae}"

# 选中该组任一子仓（或组根）→ 组根（若是单元）+ 全部子仓一起检入
silvae new DEMO-142-订单导出CSV silvae/app
# 目录：
#   <WORKTREE_DIR>/DEMO-142-订单导出CSV/dev/silvae/          ← 组根仓（silvae 本身是单元时）
#   <WORKTREE_DIR>/DEMO-142-订单导出CSV/dev/silvae/app/      ← 子仓检出嵌在组根工作树内
#   <WORKTREE_DIR>/DEMO-142-订单导出CSV/dev/silvae/lib/
```

注意事项：

- 整组扩写只发生在 `silvae new`；`mrg` / `preflight` 按该任务已检出的 dev 单元工作，不按组扩写。
- 组根不是可派发单元：`--all`、默认 `fetch` / `find`、`adopt` 反查都不含组根；但该组在 `SILVAE_FULL_GROUPS` 里时，把组根显式传给 `new` 同样会触发整组扩写。
- 组根仓通常在自己的 `.gitignore` 里忽略子仓目录（否则组根 `git status` 会看到它们）；即使没忽略，silvae 的清洁校验也会把本任务的嵌套子单元检出当合法状态豁免。
- `mrg` 未显式传单元、且整组里只有部分仓有改动时，没改动的上下文仓自动跳过；`preflight` 同理。`done` 移除组根前若发现嵌套子单元检出还在会阻断（按子仓 → 组根顺序清）。
- 整组检出会把组里没改动的仓也检出（磁盘与初始化成本）；不需要组根/整树布局就保持默认的普通检出。
- 显式请求的单元在 worker 里有已跟踪改动时会跳过并失败；整组带出来的上下文仓只告警。

## 安全设计（这是 silvae 与"又一个 worktree 脚本"的区别）

**写前断言**——对已存在的 `dev` / `mrg-*` 检出，`sync` / `preflight` / `mrg` / `backfill` / `done` 每次都先核对（`silvae_assert_context` + `silvae_assert_clean`）：

1. 单元路径合法（路径不含 `..`、空白等，worker 下确有该单元），且该检出的 git common dir 与 worker 里对应单元同源（工作树确实属于预期 worker 仓）；
2. 目录是独立仓库根（`toplevel == 目录`），当前不是 detached HEAD；
3. 当前分支不是受保护分支（`main/master/dev/test/develop/pre/uat/stage/sit/prod/production/release/hotfix`，大小写不敏感，+ 该单元已登记的全部客户基线/测试/交付分支）；
4. dev 当前分支 = 登记/预期开发分支（`FEAT_PREFIX`+任务名，或 `adopt` 迁入的既有分支）；mrg 当前分支 = 登记分支（`mrg --branch` / `resync` 写入 `.branches` 的名字）或默认 `<MRG_PREFIX>/<任务>-<目标>`；
5. 工作树干净：无已跟踪改动、无白名单外的未跟踪文件、没有未完成的 merge / cherry-pick / revert（`MERGE_HEAD`/`CHERRY_PICK_HEAD`/`REVERT_HEAD`）。

`new` / `adopt` 在创建新检出前各有自己的动前核对：任务名安全且不是受保护分支名；`new` 先核对全部单元存在（含整组扩写结果），写错单元名就直接拒绝，登记/端口/检出/分支/锁零副作用；基线在该任务类型下合法；分支不与受保护/客户交付分支或其它检出冲突；`adopt` 还要求源 HEAD 包含最新 `origin/<基线>`、同名的 worker 本地分支 SHA 一致（否则停止）、血缘纯净。

任何一项不符都非零退出。**不要**用 `--force`、`--ignore-other-worktrees` 或手改登记绕过。

**永不自动做任何远端/破坏性动作**：不 push、不 force、不发 MR、不自动解冲突、
不自动 commit（`sync`/`mrg` 的非快进合并与 `backfill --pick` 只暂存）。`preflight` 除 fetch 远端跟踪引用外，只用 `merge-tree --write-tree` 写 Git 对象，不动工作树与本地分支。`--confirm-production`
只是本次本地生产沙盘的五要素确认凭证，不是后续远端合入的永久授权。

**任务级互斥与防漂移**：除只读/非任务命令（`status`/`where`/`units`/`ports`/`find`/`fetch`/`unlock`、`new --dry-run`）外，
任务命令都抢 `.locks/<任务>`（活锁拒绝、PID 已死的锁可清、无/非法 PID 旧锁需 `--yes`、锁目录仍有未知文件时不递归删）；
`.branches` / `.tasks` 只追加不重写（同一任务出现多条活动行会告警，客户绑定以最早一条为准）；
客户任务的策略被修改后（该客户在所有单元的策略行变化），旧任务会被指纹校验拦下——基线和交付分支不允许"悄悄换"。新增其他客户的策略或修改默认任务不涉及的配置不会误伤；人工核对后可用 `silvae re-pin <任务>` 承认新策略为基线。

**merge 血缘机检**：`new`（复用既有分支时）/`adopt`/`sync`/`preflight`/`mrg`/`backfill --pick` 会拒绝把基线外的环境/客户历史带入任务。
候选分支 = `test develop dev pre uat stage sit` + 该单元所有已登记客户的基线/测试/交付分支；
若某候选的 `origin/<候选>` 不是 `origin/<基线>` 的祖先、却已是任务 HEAD 的祖先，即判拒绝。
cherry-pick 产生的无血缘副本机检测不到，仍必须人工复核 MR 净 diff——这条边界写在文档里，不假装能机检覆盖一切。

## 五要素确认（生产合并的人闸门）

`--confirm-production` 背后是一道**人的闸门**：在创建生产（或客户交付）沙盘之前，
操作方（agent 或人）必须逐项陈述以下五项事实，并得到用户的明确确认：

| # | 要素 | 必须说清什么 | 事实依据 |
|---|---|---|---|
| ① | 改动 | 这次合并到底改了什么：一句话业务描述 + 净 diff 摘要 | `git log --oneline origin/<基线>..HEAD`（提交清单）；`git diff --stat origin/<基线>...HEAD`（净 diff） |
| ② | 来源分支 | 从哪条分支来，HEAD 固定在哪个 SHA | `silvae preflight` 输出的 source SHA |
| ③ | 目标分支 | 合到哪条分支，目标当前在哪个 SHA | `silvae preflight` 输出的 target SHA |
| ④ | 变动内容 | 文件级变更清单 + 影响面（谁依赖、是否需要发版、怎么回滚） | `git diff --stat` + 方案文档 |
| ⑤ | 是否确认 | 明确问"确认按以上内容建生产沙盘吗？"，得到明确的"是" | 用户回复 |

规则：

- ①–④ 必须是**可核对的具体事实**（SHA、文件、数字），"一些优化""若干修复"这类含糊话不合格；
- 五要素一次说全，用户确认的是**这一整套事实**；任何一项事后变化（新提交、目标分支前进）都要重新过一遍；
- `--confirm-production` 只是本次本地沙盘的确认凭证，**不是**远端 MR 合入的永久授权；远端合入前重新核对最新 SHA 与净 diff。
- 脚本层面只检查参数：`mrg <main|master|deploy>` 没带 `--confirm-production` 直接拒绝，其它目标没带 `--allow-test-exception` 直接拒绝；陈述是否属实由操作者负责。

五要素存在的理由：前四项把"即将发生什么"钉死成可核对的事实，第五项把决定权留在人手里——
agent 最典型的失败模式就是把变更含糊带过然后一路绿灯，五要素让每一步都有对账单。

## 快速开始

silvae 的设计用法是**装进你的 coding agent 当 skill**：你只说需求，agent 调命令。

首次安装可以直接交给 AI：本仓库根的 `AGENTS.md` / `CLAUDE.md` 会把 agent 引到 `AI-INSTALL.md`，由它一步步引导完成体检、目录与检出规格选择、安装和验证；下面是不经 AI 的手工步骤。

前置条件：**bash 4+**（macOS 自带 3.2，先 `brew install bash`；`silvae init` 会检查并拒绝过旧版本）、**git 2.38+**（`preflight` 用到 `merge-tree --write-tree`）、`~/.local/bin` 在 PATH（装完用 `command -v silvae` 验证）；跑测试套件还需要 `perl`（以及 PATH 上的 `bash` 是 4+）。

```bash
# 0. 获取并初始化（init 幂等，从仓库目录直接跑；--check 只体检不写入，有缺项时非零退出）
#    默认装 Claude Code：~/.local/bin/silvae（命令）、~/.claude/skills/silvae（skill）、
#    ~/.claude/rules/silvae.md → 仓库 agent-rule.md（规则随仓库更新自动生效）
#    多 agent 安装：./silvae init --agents claude,codex,opencode（支持任意组合；codex/opencode
#    的 skill 装到各自 skills 目录，规则以"追加式托管块"并入各自 AGENTS.md，幂等不覆盖用户内容）
#    没有配置时生成 ~/.config/silvae/config.sh（交互时询问 worker/工作区目录，非交互用当前值/默认值）；
#    已有配置、普通文件、指向他处的软链都不覆盖；悬空软链会被重写
git clone <this repo> && cd silvae && ./silvae init

# 1. 用户配置（三层：内置默认 < 本文件 < 环境变量）
${EDITOR:-vi} ~/.config/silvae/config.sh

# 2. 把你的仓库放进 worker（或软链现有检出进去）
mkdir -p ~/silvae/worker/silvae
git clone git@example.com:team/app.git ~/silvae/worker/silvae/app
```

### 支持的 Agent

`silvae init --agents <列表>` 原生支持三种 coding agent（逗号分隔可多选，默认 `claude`）：

| agent | 对应工具 | 安装内容 | 规则更新方式 |
|---|---|---|---|
| `claude` | Claude Code | `~/.claude/skills/silvae`（skill 目录软链）、`~/.claude/rules/silvae.md`（软链到仓库 `agent-rule.md`） | 随仓库 `git pull` 自动生效 |
| `codex` | Codex | `~/.codex/skills/silvae`（软链）、`~/.codex/AGENTS.md` 追加 `<!-- silvae:begin · agent-rule -->` 托管块 | 重跑 `silvae init` 幂等刷新托管块；skill 软链即时生效 |
| `opencode` | OpenCode | `~/.config/opencode/skills/silvae`（软链）、`~/.config/opencode/AGENTS.md` 追加同款托管块 | 同 Codex |

命令入口 `~/.local/bin/silvae` 三种 agent 共用；Windows（Git Bash）下目录软链退化为 junction / 托管拷贝，见「Windows（Git Bash）」一节。

- 任意组合一起装：`./silvae init --agents claude,codex,opencode`（幂等；已有 `AGENTS.md` 只追加/刷新托管块，不覆盖用户内容）。
- 其他 agent 平台可用 `npx skills add <you>/silvae`（需 Node，可选路径）。注意 `npx skills add` 安装的是 skill 的一份拷贝，不会随本仓库 `git pull` 更新，也不会挂载 `agent-rule.md`；想自动更新，请用软链把你所用 agent 的 skill 目录指向本仓库。

然后直接对 agent 说人话：

> "开个工作项，改 silvae/app 的下单超时逻辑"

agent 会按 skill 里的流程走：只读侦查（`fetch`/`find`）→ 与你确认方案 →
`silvae new` 建检出 → 分仓派活 → `sync`/`preflight` → **需要 commit/push 时先问你**。

不想装 skill 也可以纯命令行用——下面的命令一览是速览，完整参数以 `silvae help` 为准。

依赖：bash 4+、git 2.38+（worktree list --porcelain / merge-tree --write-tree）。macOS、Linux 与 Windows（Git Bash，见下节）。

## 第一次使用：已有的进行中项目怎么办

如果你已经有正在做的需求（不在 silvae 工作区里），**先 `silvae where` 看真实状态，再按情况决定，不要硬套 worktree 流程**：

| 情况 | 怎么做 |
|---|---|
| 这活快完了 / 只剩收尾 | **原地干完**，不要迁移（迁移有成本，容易把改动弄丢） |
| 还要继续改一段时间，想在干净检出里推进 | `silvae adopt <任务> <源目录>`：把当前**特性分支**（含仅本地提交）+ 已暂存/未暂存/未跟踪改动搬进 `$WORKTREE_DIR/<任务>/dev/<组>/<仓>` |
| 已经在合 test / 有 MR 在跑 | **不迁移**，在原目录走完；只有**新**任务才用 worktree |
| 想开一个全新的任务 | `silvae new <任务> <单元...>`（不是 adopt） |

`adopt` 的要点：

- **源目录只读**：silvae 只读取源目录的分支与改动并搬到新检出，不改源目录；搬完由你自己清理源目录。
- 源必须是特性分支（受保护分支/环境分支、客户交付分支拒绝）；同名 worker 本地分支 SHA 不一致、HEAD 不包含最新 `origin/<基线>` 或血缘不纯都会停止；任一 apply/copy 失败都会停止。
- 先看计划：`silvae adopt --dry-run <任务> <源目录>`；反查不到单元时可配 `SILVAE_ADOPT_PATH_MAP`（见「配置参考」）。客户任务加 `--customer <客户>`。
- 迁移后分支名保留原来的（任务名只决定工作区目录）；`adopt` 迁入的分支登记 `owned=0`，`done` 时保留不删。
- **迁移后若还有 staged / unstaged / 普通未跟踪内容，`sync` / `mrg` / `preflight` / `backfill` 会拒绝**：先核对迁移结果，提交或清理后再执行（刻意保护，不要强绕）。
- 不同 clone 之间没有 Git worktree 独占保护，迁移后源目录必须停止在同一分支上继续改东西。

## Windows（Git Bash）

Windows 上以 **Git for Windows 自带的 Git Bash（MSYS2）** 为主目标——Claude Code 在 Windows 上执行 bash 工具走的就是它，
agent 用法与 macOS 一致（`silvae ...` 命令照旧）。WSL2 也可用（见本节末尾）。

前置：

- 安装 Git for Windows（自带 bash 4.4+、git 2.4x、perl、awk/sed/grep 等；`silvae init` 仍会检查 bash 4+ 与 git 2.38+）；
- 把 `~/.local/bin` 加进 Git Bash 的 PATH（如 `~/.bashrc` 里 `export PATH="$HOME/.local/bin:$PATH"`）；
- 建议 `git config --global core.autocrlf input`（或 `false`）：本仓库已带 `.gitattributes` 把脚本/文档锁成 LF；
  worker 里的业务仓也建议如此，避免 worktree 出现整文件换行差异；
- 路径尽量短：Windows 默认 `MAX_PATH` 是 260，`WORKTREE_DIR/<任务>/mrg-<目标>/<组>/<仓>` 叠得很深，
  可用 `C:\wt` 这类短目录，或开启系统的长路径支持。

`silvae init` 在 Git Bash 下的三件安装物（无需管理员权限）：

| 安装物 | 形式 | 更新方式 |
|---|---|---|
| `~/.local/bin/silvae` | wrapper 脚本（`exec "<仓库>/silvae" "$@"`） | 随仓库更新（路径指向仓库） |
| `~/.claude/skills/silvae` | NTFS 目录 junction（`cmd /c mklink /J`，免管理员） | 随仓库更新 |
| `~/.claude/rules/silvae.md` | 托管拷贝（`~/.config/silvae/.install-state` 记校验和） | `git pull` 后重跑 `silvae init` 刷新；手工改过的拷贝不覆盖（`--check` 会提示） |

首次 `silvae init`（Git Bash）会顺带做环境体检并给出下一步提示（只提示，不算失败）：

- 识别运行环境（`Windows + Git Bash`；WSL 则提示按 Linux 使用）；
- 检查 `~/.local/bin` 是否在 PATH，不在就打印要写进 `~/.bashrc` 的那一行（macOS 对应 `~/.zshrc`）；
- 检查 `core.autocrlf`（`true` 或未设置时建议 `git config --global core.autocrlf input`）；
- `WORKTREE_DIR` 超过 60 字符时提醒 Windows `MAX_PATH` 风险；
- 按提示把 PATH 那行写进 `~/.bashrc` 后**重开 Git Bash**，再跑一次 `silvae init --check` 确认全绿，随后 `silvae units` / `silvae status` 即可用。

其它差异：

- `silvae new` 把 worker 的 `.claude` / `.vscode` 链接进新检出时，Windows 用目录 junction；`done` 解除链接时不碰 worker 目标；
- `silvae_repo_meta` 的 `路径=symlink` 规则在 Windows 上退化为拷贝（无软链权限），`done` 仍按"与 worker 内容一致才移除"校验；
- `silvae status` 的体系外 worktree 巡检、`done` 的孤儿登记检测会先把 git 输出的 `C:/...` 归一化成 `/c/...` 再比较；
- 锁判活用 `kill -0`（MSYS PID），不再依赖 `ps -o`；
- `.gitattributes` 把 `*.sh` / `silvae` / `*.md` 锁为 LF，避免 `core.autocrlf` 把 shebang 变成 `#!/usr/bin/env bash\r`。

WSL2 也可用（在 WSL 里就是 Linux 环境，照常 `silvae init`）；建议把 worker/工作区放在 WSL 文件系统（`~/silvae`）而不是 `/mnt/c`。

## 配置参考（`silvae.config.sh` + `~/.config/silvae/config.sh`）

三层叠加：内置默认（`silvae.config.sh`）< 用户配置（`~/.config/silvae/config.sh`，可用 `SILVAE_USER_CONFIG` 改路径）< 环境变量。
用户配置里写法固定 `VAR="${VAR:-值}"`（否则会盖掉同名环境变量）；示例见 `examples/config.sh`。

| 变量 / 钩子 | 默认 | 作用 |
|---|---|---|
| `WORKER_DIR` | `~/silvae/worker` | 仓库总管目录（`<组>/<仓>`） |
| `WORKTREE_DIR` | `~/silvae/worktrees` | 任务工作区根（`<任务>/dev`、`<任务>/mrg-<目标>`） |
| `SILVAE_USER_CONFIG` | `~/.config/silvae/config.sh` | 用户配置文件路径（`init` 固定写 `~/.config/silvae/config.sh`） |
| `FEAT_PREFIX` | 空 | 开发分支前缀；默认分支名 = 任务名 |
| `MRG_PREFIX` | `mrg` | 沙盘分支前缀（`<MRG_PREFIX>/<任务>-<目标>`） |
| `SILVAE_TARGETS` | `test develop pre master main deploy` | 逻辑目标白名单（`preflight`/`mrg`/`backfill` 校验用） |
| `PORT_BASE` / `PORT_STEP` | `5173` / `100` | 端口 = `PORT_BASE + 序号 × PORT_STEP`（新环境序号从 0 起，首个任务 = `PORT_BASE`） |
| `SILVAE_FULL_GROUPS` | 空（= 普通检出） | 整组检出的组（空格分隔）；非空且命中时 `new` 做整组扩写（见"两种检出方式"） |
| `EXCLUDED_UNITS` | 空 | 不参与 `--all` / 默认 `fetch` / 默认 `find` / adopt 反查的单元 |
| `SILVAE_ADOPT_PATH_MAP` | 空 | adopt 反查回退：`<旧前缀>=<新前缀>`（空格分隔；空替换 = 去前缀；不含结尾 `/`） |
| `SILVAE_TOOL_PATHS` | `.claude .vscode .idea .cursor .codegraph .serena .zcode` | 允许保留、不阻断写命令的工具路径 |
| `SILVAE_AUTO_LINK_PATHS` | `.claude .vscode` | `new` 时若 worker 里存在则软链到新检出的路径 |
| `SILVAE_BUILD_DIR_NAMES` | `target build dist node_modules .gradle .cache .turbo .next out coverage __pycache__ .pytest_cache` | 任意层级的可重建构建目录名 |
| `SILVAE_POLICY_FILE` | 未设置（内置 no-op 模板） | 客户交付策略文件；设置后文件缺失会在启动时直接失败（刻意快失败） |
| `silvae_repo_meta <单元>` | 输出 `auto\|` | 按仓覆盖：`<基线\|auto>\|<逗号分隔规则>`，规则形如 `路径=copy` / `路径=symlink`（见"本地文件分类"）；可在用户配置里整体重定义该函数 |

## 仓库结构

| 文件 | 作用 |
|---|---|
| `silvae` | 唯一入口：子命令分发；`find`/`fetch`/`where`/`ports`/`init`/`help` 直接在入口内实现 |
| `silvae.lib.sh` | 共用函数：写前断言、清洁校验、登记/锁/端口、基线/目标解析、策略与血缘校验、单元发现、`where` |
| `silvae.config.sh` | 内置默认配置与分层加载（用户配置、策略文件） |
| `silvae-new.sh` / `silvae-mrg.sh` / `silvae-resync.sh` / `silvae-sync.sh` / `silvae-preflight.sh` / `silvae-backfill.sh` / `silvae-adopt.sh` / `silvae-repin.sh` / `silvae-done.sh` / `silvae-unlock.sh` / `silvae-status.sh` | 各子命令实现 |
| `silvae-policies.sh` | 内置 no-op 策略模板（未设 `SILVAE_POLICY_FILE` 时生效） |
| `agent-rule.md` | 全局红线；`silvae init` 软链到 `~/.claude/rules/silvae.md`（仓库更新即生效） |
| `SKILL.md` | Agent Skill 入口与流程手册；`silvae init` 把整个仓库目录软链到 `~/.claude/skills/silvae` |
| `AI-INSTALL.md` | 给 coding agent 读的安装/配置引导（克隆后让 AI 引导安装：环境体检、目录与普通/整组检出选择、验证） |
| `AGENTS.md` / `CLAUDE.md` | 仓库根 AI 入口：把「安装/配置」请求引到 `AI-INSTALL.md`，已安装后的日常流程指到 `SKILL.md` |
| `.gitattributes` | 换行符策略：脚本与文档锁定 LF（兼容 Windows 检出） |
| `examples/config.sh` | 用户配置示例（分层写法与全部可调项） |
| `tests/safety.sh` | 自包含安全回归（合成仓） |

## 用户定制规则（RULE.md，可选）

规则分三层，别改错文件：`SKILL.md`（仓库根，skill 入口与流程手册，agent 显式加载 skill 时读）；
`agent-rule.md`（仓库根，全局红线，`silvae init` 软链挂到 `~/.claude/rules/silvae.md`——
skill 没加载也生效，仓库更新即规则更新，**不要手改**，定制走下一层）；
`RULE.md`（用户/团队显式规则，优先级最高，不入仓）。

silvae 的 skill 启动时按顺序探测两处 `RULE.md`，存在则先读——其中的规则视同用户与团队的显式规则，优先于本 skill 的通用流程；都不存在则跳过（脚本本身不读 RULE.md，也永不创建该文件）：

1. silvae 仓目录下的 `RULE.md`（与 SKILL.md 同目录；已列入 .gitignore，不会被提交）
2. `~/.config/silvae/RULE.md`

典型内容：任务命名规范、部署/合并惯例、知识库位置、治理声明。骨架示例：

```markdown
## 治理声明
- 任何分支的 push 与 MR 都必须先问用户
## 命名规范
- <工单号>-<简短描述>-<YYYYMMDD>
## 环境语境
- 知识库：<路径>
```

边界：RULE.md 收"规则与语境"（agent 读的自然语言）；机械约束走 policies.sh（机器读的交付策略），脚本与扩展属于 skill/hooks 本体。

## 命令一览

| 目的 | 命令 |
|---|---|
| 初始化 / 体检（幂等；`--check` 只报告不写入；`--agents` 选 agent，默认 claude） | `silvae init [--check] [--agents claude,codex,opencode]` |
| 建开发检出（每仓一份；`--all` 全部可派发单元，需 `--yes`） | `silvae new <任务> <单元...>`（`--dry-run` 预演 / `--no-fetch` 接受旧基线 / `--yes`） |
| 建客户交付任务（可选策略） | `silvae new --customer <客户> <任务> <单元...>` |
| 主干同步进开发分支（非快进只暂存，不自动提交） | `silvae sync <任务> [单元...]` |
| **提合并前冲突预检（固定 SHA，失败非零）** | `silvae preflight <任务> <目标>` |
| 建合并沙盘（例外沙盘/生产与客户交付分别需显式确认参数） | `silvae mrg <任务> <目标> [--allow-test-exception\|--confirm-production] [单元...]` |
| 建 MR 合并分支（如 `<任务>_to_<目标>`；test 类目标不要求例外参数；生产/交付仍需 `--confirm-production`） | `silvae mrg <任务> <目标> --branch <分支名> [--pick <SHA>]... [单元...]`（`--pick` 只 cherry-pick 并暂存；接受短 SHA，自动展开） |
| **主基线 → 测试类分支整体回灌**（工作区 `<WORKTREE_DIR>/resync-<目标>-<YYYYMMDD>/mrg-<目标>/`，分支 `sync/<基线>-to-<目标>-<YYYYMMDD>`；只合并/暂存） | `silvae resync <test\|develop\|pre> [单元...] [--all --yes] [--dry-run]` |
| 回填沙盘额外提交（只暂存不提交） | `silvae backfill <任务> <目标> [--unit <单元>] [--pick <SHA>]`；不带 `--pick` 时仅列出额外提交（`--pick` 接受短 SHA，自动展开） |
| 迁移进行中的活（源目录只读） | `silvae adopt [--dry-run] [--customer <客户>] <任务> <源目录>` |
| 拉最新基线并 ff 快进 worker | `silvae fetch [--customer <客户>] [--no-local] [单元...]` |
| 按关键词定位影响的仓 | `silvae find [--unit <单元>]... <关键词...>` |
| 诊断"现在到底在哪" | `silvae where [目录]` |
| 全局状态 / 单元清单 / 端口分配 | `silvae status` / `silvae units` / `silvae ports` |
| 清理（构建产物放行，本地状态分类保护） | `silvae done <任务> [--yes]` |
| 解除残锁（持有者进程还在→拒绝；进程已死→可清；无 PID 旧锁需 `--yes`） | `silvae unlock <任务> [--yes]` |
| 人工核对后承认客户策略变化（重钉活跃任务指纹） | `silvae re-pin <任务>` |

别名：`mrg|merge`、`resync|回灌`、`status|st`、`done|rm`、`re-pin|repin`、`backfill|bf`、`find|grep`、`fetch|拉取`、`preflight|预检`、`where|诊断`、`adopt|迁移`、`units|ls`、`init|onboard`。完整参数以 `silvae help` 为准；每个子命令都支持 `--help` 查详情。

行为细节（以代码为准）：

- `new`：抢锁前先核对全部单元存在（含整组扩写结果），有不存在的直接拒绝并列出单元名——登记、端口、检出、分支、锁都不产生；`--customer` 先核对每个单元都登记了该客户的策略；默认 fetch 失败即拒；已有同名本地分支时复用，前提是它包含最新 `origin/<基线>` 且血缘纯净（复用登记 `owned=0`，`done` 不删）；显式请求的单元在 worker 有已跟踪改动时跳过并失败，整组上下文仓只告警；`--dry-run` 不建目录/分支/登记/锁/端口。`SILVAE_AUTO_LINK_PATHS` 对应的 worker 目录会软链进新检出。
- `sync`：每个 dev 检出 fetch `origin/<基线>` 后先试 `--ff-only`，不行再 `merge --no-ff --no-commit`（只暂存、留 `MERGE_HEAD` 等你审查后 commit）；冲突时保留现场并非零退出（未解决前其它写命令会被干净校验拦下）。
- `preflight`：对每个相对开发基线有净改动的仓，固定 `source SHA`（dev HEAD，要求 dev 干净）与 `target SHA`（fetch 后的 `origin/<物理目标>`）做 `merge-tree --write-tree`；无改动仓跳过；全部跳过时提示并以 0 退出。失败非零。
- `mrg`：`main/master/deploy` 必须带 `--confirm-production`；不带 `--branch` 时其它目标必须带 `--allow-test-exception`（例外沙盘）。`deploy` 只对已绑定客户的任务有效，客户任务只接受逻辑 `test`/`deploy`。不显式传单元 = 该任务全部 dev 单元，且跳过相对开发基线无净改动的仓。沙盘从目标 SHA 检出并 `merge --no-ff --no-commit` 开发 HEAD：无冲突→已暂存待提交；有冲突→沙盘保留在冲突状态、列出冲突文件并 exit 1（**非零 ≠ 没创建**）。已有沙盘/沙盘分支时必须包含最新目标 SHA 才复用，否则拒绝；沙盘分支撞受保护分支在创建前拒绝。
- `mrg --branch <名>`：合并分支用指定名字（如 `<任务>_to_<目标>`），仍建在任务沙盘目录 `mrg-<目标>/` 下并登记进 `.branches`（上次命名的分支会被记住，`assert_context` 按登记校验；`done` 可清）；test/develop/pre 目标不要求 `--allow-test-exception`，生产/交付目标仍要 `--confirm-production`。配 `--pick <SHA>`（可重复）时改为把这些 dev 分支历史的提交逐个 `cherry-pick -n` 到合并分支（只暂存，不合并整个 dev HEAD）；`--pick` 接受短或完整 SHA（在对应仓里自动展开为完整 SHA）、必须在 dev 历史内且不在目标历史里；短 SHA 有歧义或不存在时工具报错并列出候选。
- `resync`：主基线 → 测试类分支（`test`/`develop`/`pre`，`main/master/deploy` 直接拒绝）整体回灌。任务名 `resync-<目标>-<YYYYMMDD>`，工作区 `mrg-<目标>/<单元>`，分支 `sync/<基线>-to-<目标>-<YYYYMMDD>`（基线按单元取 main/master；分支登记进 `.branches`，`owned=1`）。跳过 `origin/<基线>` 已在 `origin/<目标>` 历史里的单元；否则从 `origin/<基线>` 建分支并把 `origin/<目标>` `merge --no-ff --no-commit` 进去（无冲突→已暂存/分支就绪，有冲突→保留现场并 exit 1）。只合并/暂存，不 commit、不 push；完成后用 `silvae done resync-<目标>-<YYYYMMDD> --yes` 清理。`--dry-run` 只打印计划；`--all` 需 `--yes`。
- `backfill`：列出/回填 `mrg/<任务>-<目标>` 上本仓"开发 HEAD 没有、目标也没有"的非 merge 提交（`--unit` 限定单仓）；`--pick` 必须同时给 `--unit`，接受短或完整 SHA（在对应仓里自动展开）、且必须在该仓候选集内，用 `cherry-pick -n` 只应用并暂存。候选为空且给了 `--pick` 时非零退出。
- `fetch`：不传单元 = 全部可派发单元；客户模式必须显式指定单元。按单元解析基线（默认任务 = main/master，且在白名单内；`--customer` = 策略基线）后 `git fetch origin <基线>`；默认还会把 worker 本地基线分支 ff-only 快进（本地位于别的分支/有已跟踪改动/分叉时只提示不动），`--no-local` 只拉引用。任一单元失败整体非零。
- `find`：多个关键词按扩展正则 `词1|词2|…` 做 OR、区分大小写匹配文件内容（`grep -rIlE`），跳过 `.git node_modules target build dist .idea .vscode` 目录；按单元输出命中文件数和前 2 个文件路径；无命中 exit 2。关键词以 `-` 开头时先写 `--`。
- `where`：打印目录、worker/工作区根、分支/上游/状态/任务/树/客户/单元/基线/脏；对 worker 根/工作区根/其子目录识别为"预期不是 git 仓"并给出下一步；对体系外 git 仓给"原地干完 / adopt"建议。退出码 0 正常 / 2 目录不存在 / 3 不是 git 仓且不在 worker/工作区。
- `status`：只读总览（dev 与 mrg 行、ahead / 客户 / 沙盘落后、单元数与组根/整组配置、端口登记、可 prune 的 worktree、**体系外 worktree**——不在 `WORKTREE_DIR` 内、silvae 管不到的 worker 仓 worktree 登记，如 `/tmp` 临时检出，只告警不删）。只读命令还有 `units`、`ports`、`find`、`where`。
- `adopt`：源目录只读。反查单元顺序：origin URL 匹配（可派发单元）→ `SILVAE_ADOPT_PATH_MAP` → 可派发单元里 basename 唯一同名。拒绝受保护分支 / 该单元的客户交付分支；拒绝同名本地分支但 SHA 不同；要求源 HEAD 包含最新 `origin/<基线>` 且血缘纯净（`--dry-run` 不 fetch、不导入源提交、不做可达性与血缘检查，但仍要求 worker 里已有 `origin/<基线>` 引用，只打印计划）。迁移 staged（`apply --index`）、unstaged（`apply`）、未跟踪文件，并核对源/目标已跟踪改动文件列表一致；一致才报完成。命名分支迁入后 `owned=0`；detached 源（仅默认流程）新建 `FEAT_PREFIX`+任务名 分支并 `owned=1`。
- `done`：`--yes` 只豁免"未推送/未合并"告警（无上游、有未推送提交、dev 距 `origin/<基线>` 有提交）；清理时也会告警该任务单元里位于 `WORKTREE_DIR` 之外的 worktree（silvae 管不到，不自动删）。阻断项：已跟踪改动、白名单外未跟踪/被忽略文件、真实工具目录、已修改的配置副本、身份/登记异常、整单元"隐身"（登记还在但 dev 与全部沙盘目录都没了）、任务目录缺失但 worker 仍有 worktree 登记、`worktree remove` 失败。清理顺序：单元倒序（子仓先、组根后）、每单元先沙盘后 dev；`owned=1` 且非受保护的分支用 `git branch -d`（未合并时 Git 拒绝、分支保留）；`adopt` 迁入的既有分支保留；之后 prune、只删空目录、清端口、注销任务登记。空壳任务（无检出无文件）可清；无目录但有活动登记、且没有任何 worktree 登记指向它的任务直接注销。
- `unlock`：PID 还活着→拒绝并打印开始时间/命令；PID 已死→清；无/非法 PID→要 `--yes`；锁目录里还有未知文件→`rmdir` 失败并保留。
- `init`：见"快速开始"。`--check` 只报告不写入（缺配置、缺/悬空软链、bash/git 过旧、`agent-rule.md` 缺失/为空、配置指向的客户策略文件缺失都会非零退出）。

> `--allow-test-exception` 仅用于受控场景：test/develop/pre 等属受保护的环境分支，silvae 默认拒绝把它们当合并目标；只有当"主干 → 测试分支的回灌合并"（`silvae resync`）完成后仍存在冲突时，才允许走例外沙盘（流程见 SKILL.md 阶段三）。
>
> **worktree 位置约束**：silvae 管的仓，所有 worktree（开发检出、合并沙盘、MR 合并分支、回灌分支、临时验证）都必须用 silvae 命令建在 `$WORKTREE_DIR` 内（`new` / `mrg [--branch] [--pick]` / `resync` / `adopt`）；不要在 `$WORKTREE_DIR` 之外（尤其 `/tmp`）对 worker 仓执行 `git worktree add`。`silvae status` 会列出体系外 worktree，`silvae done` 会告警（只告警、不自动删）。
>
> 退出码约定：成功 0；`where` 目录不存在 2、不是 git 仓且不在 worker/工作区 3；`find` 无命中 2；其余失败（`fetch` 任一单元失败、预检/沙盘冲突、校验/阻断/锁冲突等）非零（1）；`init --check` 有缺失项时 1。

## 指定基线策略（可选能力，"客户交付"是最常见用例）

这套机制解决的是"**不想从 main/master，而要从某个指定基线切开发分支**"的场景：
客户定制、长期维护的分叉版本、hotfix 基线……写一个私有策略文件
（**不要提交进任何公开仓库**），并在用户配置里指向它：

```bash
# ~/.config/silvae/policies.sh
silvae_customers() { case "$1" in silvae/app) echo "acme";; *) echo "";; esac; }
# <开发基线>|<测试目标>|<生产交付目标>；测试无目标用 -
silvae_delivery_policy() {
  case "$1:$2" in
    silvae/app:acme) echo "customer/acme-prod|customer/acme-test|customer/acme-prod";;
    *) return 1;;
  esac
}
```

之后 `silvae new --customer acme <任务> silvae/app` 会从登记的客户基线检出，
`preflight/mrg` 只接受逻辑目标 `test/deploy` 并映射到该客户的物理分支；
客户的基线/测试/交付物理分支都纳入保护清单（仅该单元），沙盘分支名撞上就拒绝创建；
客户任务不能直接用 `main/master/pre` 当目标（通用改动回合 main 请另开默认任务）。
未配置策略文件时，内置 no-op 模板生效，一切行为等同普通 main/master 流程。

硬边界（代码强制，不是约定）：

- 策略文件必须定义 `silvae_customers` 与 `silvae_delivery_policy` 两个函数，否则配置加载失败、所有命令拒绝运行；
- `silvae_delivery_policy` 只能输出 3 段 `<开发基线>|<测试目标>|<生产交付目标>`（多一段视为非法）；分支名不带 `origin/` 前缀、必须是合法分支名（不能是 `-`）；测试目标写 `-` 表示不走测试沙盘；
- **客户基线不得是环境集成分支**（`test/develop/dev/pre/uat/stage/sit` 直接拒绝）；
- 任务创建时把客户策略指纹写进 `.tasks`（默认任务指纹恒为 `none`）；客户任务的策略变化后，基线/目标解析与注销都会被拦下，需恢复策略、人工核对后新建任务，或用 `silvae re-pin <任务>` 显式承认新基线；
- `silvae find` 只搜 worker 工作树；客户分支的只读侦查用 `git -C $WORKER_DIR/<单元> log/show/grep origin/<客户基线>`，不要在 worker 里 checkout。

## 本地文件分类（"干净"的精确定义）

写命令的"干净" ≠ 目录里什么都不能有，而是**没有未提交业务代码或未登记文件**：

- 写前清洁校验（`sync`/`preflight`/`mrg`/`backfill`）用 `git ls-files --others --exclude-standard` 看未跟踪文件（**不含** `.gitignore` 命中的）；`done` 额外用 `git status --porcelain --ignored` 扫 `??` 与 `!!`（被忽略文件也算）。
- `SILVAE_TOOL_PATHS`（默认 `.claude .vscode .idea .cursor .codegraph .serena .zcode`）：写前放行；`done` 时只解出**软链**（`unlink`，目标不动），若该位置是真实文件/目录则阻断（可能含本地状态）。
- `SILVAE_AUTO_LINK_PATHS`（默认 `.claude .vscode`）：`new` 时若 worker 里存在就软链到新检出（与 `SILVAE_TOOL_PATHS` 是两套配置；目标位置已存在且不是软链时：若仓库自己跟踪该路径（如 `.claude/CLAUDE.md`）则视为仓库内容保留、不建链也不报错，否则该仓建检出失败）。
- `SILVAE_BUILD_DIR_NAMES`（默认 `target build dist node_modules ...`）：**任意层级**的路径组件命中的可重建构建目录——写前放行；`done` 随 worktree 一起删（若是软链只 unlink）。
- `silvae_repo_meta` 登记的文件规则（输出 `<基线|auto>|<逗号分隔规则>`，规则 `路径=copy` / `路径=symlink`）：
  - 写前清洁校验只看路径：等于或位于规则路径之下即放行；
  - `new`：`copy` 用 `cp -p` 从 worker 复制；`symlink` 建软链指向 worker（worker 里没有该文件则告警跳过）；
  - `done`：软链 → unlink（目标不动，不管规则写的是 copy 还是 symlink）；普通文件 → 仅 `copy` 规则且与 worker 现有文件逐字节一致（`cmp -s`）时移除；其余（改了/缺失/类型不符）阻断。
- 整组检出时，本任务嵌套在组根工作树内的子单元检出目录自动豁免（但移除组根前必须先移除子单元）。
- 其余未跟踪文件（`done` 还包括被忽略文件）一律阻断。
- 已跟踪改动、未完成的 merge/cherry-pick/revert 始终阻断；`--yes` 不豁免这些，也不豁免普通本地文件、真实工具目录或已修改配置。

## 测试

```bash
bash tests/safety.sh
```

需要 PATH 上的 bash 4+ 与 `perl`；当前基线约 201 项断言（随版本增长，以实际输出为准）。
全部在 `/tmp` 合成远端与合成仓上运行，不接触任何真实仓库（每条命令用 `SILVAE_USER_CONFIG` 隔离用户配置，涉及 HOME 的用例用隔离 HOME）。
覆盖范围（以用例名为准）：环境分支/客户基线拒绝、任务名环境名硬拒绝、单元名写错零副作用、固定 SHA 预检、
沙盘确认参数与冲突可见性、生产五要素闸门、回填只暂存与参数约束、sync 非快进只暂存、merge 血缘拒绝、
清理分类保护与 remove 失败保留现场、空壳/无目录/悬挂登记与整组孤儿登记、工具软链与真实工具目录、
端口唯一与并发分配、无策略模式、配置分层与注入拒绝、锁三态与 SIGPIPE/EPIPE 清理、登记篡改检测、
`where` 诊断与退出码、`find --unit`、`status`/`ports`、整组检出（组根+子仓嵌套，清理子仓先）、
mrg `--branch`/`--pick`（自定义合并分支登记与重跑、cherry-pick 只暂存）、resync（回灌工作区/跳过/冲突）、
体系外 worktree 巡检（status 列出、done 告警不删）、
adopt（dry-run / 同名不同 SHA / 未提交阻断 / basename 反查 / 客户历史拒绝）、客户交付与按客户粒度的策略指纹（漂移拦截 / `re-pin` 承认新基线 / 新增其他客户策略不误伤）、
init 幂等与软链治理（--check 只读 / 悬空重写 / 指向他处不动 / 普通文件保留 / 别名路径 / agent-rule 零占位符 / 私有词扫描）、
多 agent 安装（--agents claude,codex,opencode / AGENTS.md 托管块幂等 / 已有用户内容不覆盖 / 未知 agent 拒绝）、
每个子命令的 `--help` 用法出口、
全新环境自举、bash 5.3 变量名解析防护 lint。

**真实工作项仍应首跑观察。** 合成测试不等于你所在平台的服务端保护与权限已验证；
第一个真实任务建议单仓、非生产，并由人手工执行 push/MR。

## 状态与边界

- 这是作者在多仓企业交付中日常使用的个人工具，已在生产强度下打磨，断言以实际输出为准。
- 文档以中文为主；English deep-dive 待补。
- silvae 只隔离工作树与索引，**不是权限边界**；服务端的分支保护与权限照常必须存在。
- **worker 管的仓上干活，一律走 `silvae new`**，不要设"单需求就直接 git worktree / 直接切分支"的例外。
  需求是流式到达的：今天只有一个需求在改项目 P，明天第二个需求就可能到达并也要改 P——
  "当前单需求"不是稳定状态，而是多需求并行的前夜。裸做的检出没有登记、锁、端口与策略指纹，
  届时迁入管理（`adopt`）比一开始就 `new` 更贵；而 `new` 的边际成本只是一条命令，`done` 清理同样低。
  状态份数 = **并行需求数 × 仓数 ×（1 + 沙箱目标数）**（每仓 1 份开发检出 + 每目标 1 份沙盘），随需求的到达与收尾动态变化——簿记结构要从第一个需求起就在，而不是等"看起来变复杂了"才补。
  纯 `git worktree` 只适合 worker 体系之外的临时场景（一次性试验、不属于工作流的仓）。

## License

[MIT](LICENSE)
