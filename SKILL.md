---
name: silvae
description: 多需求并行（同仓或跨仓）的 worktree 开发与客户交付工作流（silvae）。触发场景：用户要同时推进多个需求/多个仓（同仓并行、跨仓联动都是；"并行开发""开个工作项""这个需求和那个需求同时改""分身开发"），要给某需求起开发分支、合 test 做部署验证、发版合主干、清理已完工作项，或提到 worktree / silvae / worker / 任务工作区；用户说"私有部署""客户分支""客户交付""定制分支""给某客户做需求""按客户分支开发"时也必须触发。触发词：worktree、工作项、并行开发、开分支、合 test、发版冲突、清理检出、silvae、私有部署、客户分支、客户交付、定制分支、需求要改哪些仓、不知道改哪个仓。
---

# 多需求并行（同仓或跨仓）worktree 开发（silvae）

> **规则优先级**：用户当场指示 > RULE.md 定制规则（若存在） > 本 skill 的通用流程。发现冲突时**停下并指出冲突点**，不要默默选边。
> **RULE.md（可选定制）**：按顺序探测 silvae 目录下的 `RULE.md` 与 `~/.config/silvae/RULE.md`；存在则先读，其规则视同用户与团队的显式规则；都不存在则跳过——silvae 永不创建该文件。
> 三条硬边界：①默认基线只能是 main/master；**任何"不想从 main/master、而要从指定基线切开发分支"的场景**（客户定制、长期分叉版本、hotfix 基线……）都必须先经策略登记，禁止直接从 test/develop/pre 等环境分支切；②生产基线（main/master）及客户交付分支的合并/推送必须走五要素确认（①改动②来源分支③目标分支④变动内容⑤是否确认）；③test/develop 的 MR 只作内部通道，**不作为交付物交给用户**。

## 目录模型（记住这一张图就够）

```
$WORKER_DIR/                ← "仓库总管"：<组>/<仓>/，只 fetch + 本地基线 ff 快进，不改业务代码、不提交
└── <组>/                    组 = 一级目录（例 silvae/，以实际配置为准）

$WORKTREE_DIR/<任务>/       ← 一个任务一个工作区
├── dev/<组>/<仓>/           开发检出（分支 = 任务分支）
└── mrg-<目标>/<组>/<仓>/    合并沙盘（分支 mrg/<任务>-<目标>）
```

- 实际目录由配置分层决定（内置默认 < `~/.config/silvae/config.sh` < 环境变量，写法见 `examples/config.sh`）；拿不准就 `silvae where`——它会直接打印 worker / 工作区两个根路径。
- **worker 顶层本身不是 git 仓**——它是单元目录的容器，这是预期设计，不是"路径错了"；
  只读侦查都在 `<组>/<仓>` 子目录里做。`silvae where <worker目录>` 会明确说明这一点并给出下一步。
- 单元名 = `<组>/<仓>`，例：`silvae/app`、`silvae/lib`。
- **整组检出**：`SILVAE_FULL_GROUPS` 里的组（如 monorepo 根 + 子仓整树部署的布局），
  任一子仓被选中时整棵树一起检入，保证 `deploy/` 相对路径与组根仓里的 AGENTS.md、docs/ 照旧生效。
  整组检出 ≠ 整组合并：`mrg` 未显式传单元时，会跳过相对开发基线没有净改动的仓。整组检出的根仓工作树内嵌着各子单元的检出——清洁校验对它们自动豁免（那是本任务的合法状态，不是杂散文件）；清理顺序子仓先、组根后，一次 `done` 即可清干净。
- **端口**：每个任务分配一个稳定的本地服务端口（`PORT_BASE` + 序号 × `PORT_STEP`），
  并行任务的 dev server 互不冲突；`silvae ports` 查看。
- **worktree 一律建在 `$WORKTREE_DIR` 内**：silvae 管的仓，开发检出走 `silvae new`、合并沙盘 / MR 合并分支走
  `silvae mrg [--branch <名>] [--pick <SHA>]`、回灌走 `silvae resync`、迁移走 `silvae adopt`；
  **不要**对 worker 管的仓在 `$WORKTREE_DIR` 之外（尤其 `/tmp`）执行 `git worktree add`（`/tmp` 临时 worktree 只适用于 worker 体系之外的仓）。
  `silvae status` 会列出体系外 worktree，`silvae done` 也会告警。
- **worker 只读（业务代码零改动）**：工具自身的 fetch/引用写入与软链除外，任何业务写操作都不许发生在 worker 里；worktree 只隔离工作树和索引，
  **不是权限边界**，服务端分支保护必须照常存在。

## 唯一入口：`silvae`

| 目的 | 命令 |
|---|---|
| 建开发检出（每仓一份） | `silvae new <任务> <单元...>`（`--dry-run` 预演 / `--no-fetch` 接受旧基线） |
| 建客户交付任务 | `silvae new --customer <客户> <任务> <单元...>` |
| 合进 test/develop/pre（仅限"回灌"后仍冲突的例外；回灌 = 主干 → 测试分支的反向合并，见阶段三） | `silvae mrg <任务> test --allow-test-exception` |
| 建 MR 合并分支（如 `<任务>_to_<目标>`；test/develop/pre 目标不要求例外参数；生产/交付目标仍需五要素确认） | `silvae mrg <任务> <目标> --branch <分支名> [--pick <SHA>]... [单元...]`（`--pick` 只 cherry-pick 并暂存；接受短 SHA，工具在对应仓里自动展开为完整 SHA，短 SHA 不唯一时报错并列出候选） |
| **主基线 → 测试类分支整体回灌**（工作区在 `<WORKTREE_DIR>/resync-<目标>-<YYYYMMDD>/mrg-<目标>/`，分支 `sync/<基线>-to-<目标>-<YYYYMMDD>`；只合并/暂存） | `silvae resync <test\|develop\|pre> [单元...] [--all --yes] [--dry-run]` |
| 合进 main/master（五要素确认后建本地沙盘） | `silvae mrg <任务> master --confirm-production` |
| 客户交付沙盘（逻辑 deploy，物理分支由策略决定） | `silvae mrg <任务> deploy --confirm-production` |
| 主干同步进开发分支（非快进只暂存，不自动提交） | `silvae sync <任务> [单元...]` |
| 全局状态 | `silvae status` |
| 清理（构建产物可放行；本地状态分类保护） | `silvae done <任务> --yes` |
| 解除残锁（活锁拒绝，无 PID 旧锁需确认） | `silvae unlock <任务> [--yes]` |
| 查看沙盘额外提交 | `silvae backfill <任务> test` |
| 回填单个额外提交（只暂存，不自动提交） | `silvae backfill <任务> test --unit <单元> --pick <SHA>`（接受短 SHA，同上自动展开） |
| 侦查阶段：按关键词定位影响到的仓 | `silvae find [--unit <单元>]... <关键词...>` |
| 侦查前拉最新（默认或客户基线；`--no-local` 只拉引用） | `silvae fetch [--customer <客户>] [--no-local] <单元...>` |
| **提 MR 前冲突预检（固定 SHA，失败非零退出）** | `silvae preflight <任务> test\|master` |
| **诊断"现在到底在哪"** | `silvae where [目录]` |
| **迁移进行中的活** | `silvae adopt [--dry-run] <任务> <源目录>`（反查失败可配 `SILVAE_ADOPT_PATH_MAP`，见 examples/config.sh） |
| 有哪些单元 / 端口分配 | `silvae units` / `silvae ports` |

默认任务目标只允许实际分支 `test/develop/pre/main/master`；客户任务另提供逻辑目标
`test/deploy`，物理分支只能由策略解析（目标白名单可在用户配置覆盖 `SILVAE_TARGETS`）。前端测试基线通常是 `develop`，后端通常是 `test`；
生产基线按仓库实际是 `main` 或 `master`，不要把示例里的 `master` 当常量。

`command -v silvae` 验证安装；首次部署先跑 `silvae init`（幂等生成配置，默认装 Claude Code：`agent-rule.md` 软链到 `~/.claude/rules/silvae.md`、命令软链到 `~/.local/bin/silvae`；多 agent 用 `--agents claude,codex,opencode`，codex/opencode 规则以托管块并入各自 AGENTS.md；规则随仓库更新自动生效，详见 README）。
脚本**永不** commit / push / force / 自动解冲突 / 发 MR；`sync` 的非快进合并与
`backfill --pick` 也只暂存。commit / push / MR 必须先问用户，由用户确认后执行。
preflight 不改工作树或本地分支，但会 fetch 远端跟踪引用，并由 `merge-tree --write-tree` 写 Git 对象。

退出码约定：`where` 0 正常 / 2 目录不存在 / 3 不是 git 仓且不在 worker/任务工作区内；`find` 无命中 = 2；`fetch` 任一单元失败整体非零。

## 五要素确认（生产 / 客户交付的合并闸门）

`--confirm-production` 不是随手可加的参数，它背后是**必须先走完的人闸门**。
在执行 `silvae mrg <任务> <main|master|deploy> --confirm-production` 之前，
一次性向用户陈述以下五项，并拿到明确的"是"：

```text
【五要素确认】任务 <任务> → <目标分支>
① 改动   ：<一句话业务描述>；净 diff：<N> 个文件 / <M> 行
           （依据：git log --oneline origin/<基线>..HEAD 与 git diff --stat origin/<基线>...HEAD）
② 来源分支：<source 分支> @ <source SHA>        ← preflight 固定
③ 目标分支：<target 分支> @ <target SHA>        ← preflight 固定
④ 变动内容：<文件级清单>；影响面：<谁依赖 / 是否需要发版 / 回滚方式>
⑤ 请确认 ：是否按以上内容建生产沙盘（--confirm-production）？
```

执行规则：

- ①–④ 必须是可核对的具体事实（SHA、文件、数字），"一些优化""若干修复"这类含糊话**不合格**，被打回就重新取证；
- 五要素**一次说全**，用户确认的是这一整套事实；任何一项事后变化（dev 有新提交、目标分支前进）都必须重新 preflight、重新过一遍，不许拿旧确认顶新状态（技术边界：preflight 的 SHA 只在其运行输出里，`mrg` 执行时会按当下状态重新解析——所以"重新过一遍"必须真的重跑 preflight 并重述五要素，不能引用旧输出）；
- 用户回复"等下""先别""我再看看"都算**未确认**；只有明确认可才允许 `--confirm-production`；
- 该参数只代表本次本地沙盘确认，不是后续远端 MR 合入的永久授权；远端合入前重新核对最新 SHA 与净 diff，并再次说明"这次合并的就是上面那组 SHA"。

## 客户交付：Agent 默认入口（不要求用户记命令）

> 这套"策略登记"本质上不限于客户：**任何想从指定基线（而非 main/master）切开发分支的场景**——客户定制、长期维护的分叉版本、hotfix 基线——都走同一套机制；"客户"只是最常见的叫法。

用户不需要学习或手动拼接 silvae 命令。以下说法都应进入本流程：

- "给 Acme 私有部署修复通话记录创建时间"
- "在 Acme 客户分支上做这个需求"
- "把 Acme 的改动交付到客户生产分支"
- "同步 / 预检 / 清理 Acme 这个工作项"

**Agent 必须自动完成路由，不要把一串 CLI 命令丢给用户当使用说明：**

1. 从对话提取客户、需求、仓库和任务线索；读取策略文件（`SILVAE_POLICY_FILE`）与已有 `.tasks`。只有一个匹配客户时可据此判断，无法唯一确定时才问客户。
2. 已登记客户：自动解析开发基线、测试目标、交付目标和单元，先用只读方式侦查并给出方案，再自动调用对应的 `silvae fetch/new/adopt/sync/preflight/mrg/done`。用户只需说需求，不需要记这些命令。
3. 未登记客户：不要直接报"请手动编辑配置/执行命令"。Agent 先通过 `silvae units`、远端分支只读查询等收集信息，向用户一次性确认「客户标识、仓库单元、开发基线、测试目标（可无）、交付目标」，展示解析结果，经用户确认后代为写入私有策略文件；没有依据的分支名不得猜。
4. 任务创建后，后续会话通过任务登记自动沿用客户；任务名不能改绑客户，策略文件变化时停止并说明处理方式。
5. 普通开发、同步、预检和本地沙盘由 agent 推进；**任何 commit/push/MR 仍按用户与团队的约定逐次确认，生产/客户交付必须先走五要素确认**。
6. 汇报时用自然语言说明"客户、实际基线、工作区、预检结果、沙盘和下一步"，不要把底层命令作为用户待办清单。

### 策略文件格式（Agent 代维护）

客户分支不是环境分支白名单的例外，而是**任务级交付策略**。在私有策略文件（不进公开仓库）按仓库登记：

```bash
# 返回该仓支持的客户标识
silvae_customers() { case "$1" in silvae/app) echo "acme";; *) echo "";; esac; }

# 格式：开发基线|测试目标|生产交付目标；不含 origin/ 前缀，测试无目标用 -
silvae_delivery_policy() {
  case "$1:$2" in
    silvae/app:acme) echo "customer/acme-prod|customer/acme-test|customer/acme-prod";;
    *) return 1;;
  esac
}
```

```bash
silvae fetch --customer acme silvae/app          # 客户模式必须显式指定单元
silvae new --customer acme <任务> silvae/app     # 从登记的客户基线检出并固定 SHA
silvae adopt --customer acme <任务> <源目录>      # 迁入特性分支；直接交付分支拒绝
silvae preflight <任务> test                      # 映射客户测试分支
silvae preflight <任务> deploy                    # 映射客户交付分支
silvae mrg <任务> deploy --confirm-production
silvae backfill <任务> deploy --unit silvae/app --pick <SHA>
```

- 任务写入 `.tasks` 后，后续命令自动读取客户，不重复传；任务名与首次客户**永久一致**，
  已收尾也不能改绑默认/其他客户，避免复用历史特性分支。登记同时保存客户策略指纹；
  客户任务的策略变化后旧任务拒绝继续，需恢复策略、人工核对后新建任务，或 `silvae re-pin` 承认新基线。
- 客户任务只接受逻辑 `test/deploy`，不能直接 `main/master/pre`。客户交付分支按生产保护；
  通用改动回合 main 必须另开默认任务，禁止把客户分支反向合入 main。
- 客户测试与交付物理分支都纳入保护；`mrg-deploy` 是逻辑沙盘名，实际 MR 目标以逐仓输出的
  `target=origin/...` 为准；若沙盘分支名撞上客户交付/测试分支，首次创建前直接拒绝。
- new/adopt/sync/preflight/mrg/backfill 会检查 merge 血缘，拒绝基线外的 test/其他客户历史；
  cherry-pick 副本没有血缘，仍必须人工复核 MR 净 diff，机检无法覆盖这类无血缘带入的历史。
- `silvae find` 默认只搜 worker 当前主基线；客户分支只读侦查用
  `git -C $WORKER_DIR/<单元> log/show/grep origin/<客户基线>`，不要 checkout worker。
- 接线：策略文件写好后，还要在用户配置（`~/.config/silvae/config.sh`）里设置
  `SILVAE_POLICY_FILE="${SILVAE_POLICY_FILE:-$HOME/.config/silvae/policies.sh}"`；文件缺失会启动即失败（刻意快失败），未设置时内置 no-op 生效。

## 阶段一：需求 → 方案（只读侦查，**不建检出**）

用户说需求后，先**一起把方案讨论清楚**，别急着建 worktree。这个阶段只做只读的事：

- **先拉最新**：`silvae fetch <单元...>`（fetch 后把 worker 本地基线 ff-only 快进到
  `origin/<基线>`：脏/分叉/detached 自动跳过并提示；`--no-local` 只更新引用。
  对应团队工作流的"排查前以主基线为基准且最新"）
- 读代码/检索：已知候选仓时优先 `silvae find --unit <组/仓> <关键词>`（可重复 `--unit`）；
  只有确实需要跨仓定位时才全量 `silvae find <关键词>`，关键词必须具体。grep/读文件都在 `$WORKER_DIR/` 里做
- 看历史与演进：`git -C $WORKER_DIR/<单元> log/blame/show`（路径真实值看 `silvae where` 输出；只读，不要 checkout）
- 查资料：用户/团队的工单索引、模块地图与知识库
- 讨论：可以多轮，用户要的是"怎么改、改哪些仓"的判断依据，不是仓名单

**方案讨论阶段禁止**：`silvae new`、`git checkout/switch`、改 `$WORKER_DIR/` 里的任何文件。
方案里如果必须跑起来验证（spike），先说明"这只是验证"，用单独一次性任务名建检出，用完 `silvae done`。

方案落稿时要明确四件事：

1. 改哪些仓（`组/仓` 全名，标依据）
2. 每个仓改什么（文件/模块级别，不写"优化一下"这种空话）
3. 分支与合并顺序（哪些改动必须先合 test 才能验证下一个）
4. 风险点与需要用户拍板的取舍

## 任务名怎么起（决定分支名 / 目录名 / 端口记录）

**分支名 = 任务名**（默认不加前缀）。规则：

| 情况 | 任务名 | 例子 |
|---|---|---|
| 有工单号 | `<工单号>-<简短描述>-<YYYYMMDD>` | `DEMO-142-订单导出CSV-20260115` |
| 没工单号 | `<简短描述>-<YYYYMMDD>` | `通话记录创建时间-20261128` |
| 迁移老分支 | 任务名只用来分目录，**分支名保留原来的** | `silvae adopt DEMO-142 <旧目录>` |

约束：允许中文；**禁止** `/ 空格 ~ ^ : ? * [ \`；≤72 字符；此外还受 Git 分支名通用规则约束（不能含 `..`、不能以 `.` 开头或 `.lock` 结尾等），被拒时换名即可。
日期后缀是为了同一需求多次迭代时不撞名。
想统一加前缀就设 `FEAT_PREFIX="feat/"`（默认空）。合并分支固定 `mrg/<任务>-<target>`。

起名时先问用户"有工单号吗"，没有再按描述+日期；用户可以在建检出前改。

## 阶段二：方案定了 → 建检出

用户确认方案后：

1. 把方案里的仓清单整理成 `silvae new` 的入参
2. `silvae new <任务> <组/仓...>` → 输出各检出路径、任务端口；随后**由你**按方案给每个 agent 会话写开场说明
3. 逐仓起 coding agent 会话；开场说明里带上"本仓在这个方案里要改什么"（方案已经在会话里，别让每个会话重新推一遍）

只命中 1 个仓时也**照常 `silvae new`**，不要因为"单仓 / 当前只有这一个需求"就建议直接切分支：
需求是流式到达的，明天可能就有第二个需求同改这个仓；裸做的分支届时要靠 `adopt` 迁入，比一开始就登记更贵。
除非用户明确说"临时改一下，不要登记"（此时也优先用一次性任务名建检出、用完 `done`），否则一律建任务。

## 阶段三：开发 → test → 发版 → 收尾

- 开发：在任务目录的 `dev/` 里；`silvae sync <任务>` 只吸收基线（默认任务 = main/master；客户任务 = 登记的客户基线）。非快进合并成功后会保留 `MERGE_HEAD` 和已暂存改动，必须审查 `git diff --cached` 再显式 commit，脚本不自动提交
- 进测试环境：**先 `silvae preflight <任务> <test|develop>`**（固定 source/target SHA；fetch 失败、身份异常或有冲突都非零退出）
- 有冲突时**按团队规定的顺序**：
  1. 先发起「主基线 → 测试基线」整体回灌 MR：`silvae resync <test|develop|pre> [单元...]`
     （工作区在 `<WORKTREE_DIR>/resync-<目标>-<YYYYMMDD>/mrg-<目标>/`，分支 `sync/<基线>-to-<目标>-<YYYYMMDD>`；
     无冲突/有冲突都只合并或暂存——审查后显式 commit → push 分支 → 提 MR 到目标分支，完成后 `silvae done resync-<目标>-<YYYYMMDD> --yes`）；
  2. 回灌后仍冲突（或回灌本身撞冲突），**才**用 `silvae mrg <任务> <test|develop|pre> --allow-test-exception` 走例外沙盘；缺少该参数脚本会拒绝，汇报里必须注明"走了例外"
- 目标分支分叉/结构性冲突、要基于目标拉合并分支提 MR 时：`silvae mrg <任务> <目标> --branch <任务>_to_<目标> [--pick <SHA>]...`
  （合并分支建在任务沙盘目录内并登记进 `.branches`；`--pick` 走 `cherry-pick -n` 只暂存；`done` 可清）
- **任何 push、任何 MR 都要先问用户**（含 test/develop；按用户与团队的约定执行）
- 发版：`silvae preflight <任务> <main|master>` → 走完五要素确认（定义与陈述模板见「五要素确认」一节）→ 用户明确确认后才以 `--confirm-production` 建本地沙盘 → 提 MR。该参数只代表本次本地沙盘确认，**不是后续远端 MR 合入的永久授权**；远端合入前重新核对最新 SHA 与净 diff
- 沙盘解冲突产生的额外提交要回填时：`silvae backfill <任务> <目标> --unit <单元> --pick <SHA>`（接受短 SHA）；必须逐仓逐提交，脚本只暂存，不自动 cherry-pick commit
- 收尾：`silvae done <任务>`；已跟踪改动、普通未跟踪文件、真实工具目录、已修改配置及分支身份异常都会阻断。已知构建产物可随 worktree 清理；工具软链只会 unlink，worker 目标不动；与 worker 相同的配置副本可移除，修改过则阻断。`--yes` 只豁免"未推送/未合并"告警，任何 `worktree remove` 失败都会保留剩余现场，不递归强删任务目录。收尾会删除 silvae 创建的开发/沙盘分支（`branch -d`，未合并时 Git 自己会拒绝）；adopt 迁入的既有分支保留

## 进行中的工作（不在 worktree 里）

用户接着聊的活可能已经在旧检出目录里，本 skill 的 worktree 流程和现实不一致 ——
**先 `silvae where` 看真实状态，再决定，不许硬套流程**：

| 情况 | 怎么做 |
|---|---|
| 这活快完了 / 只剩收尾 | **原地干完**，不要迁移（迁移有成本，容易把改动弄丢） |
| 还要继续改一段时间，想在干净检出里推进 | `silvae adopt <任务> <源目录>`：源目录只读，把当前**特性分支**（含仅本地提交）+ 已暂存/未暂存/未跟踪改动搬到 `$WORKTREE_DIR/<任务>/dev/<组>/<仓>`；环境分支、同名不同 SHA、任一 apply/copy 失败都会停止。搬完人工核对，**源目录的改动由用户自己清理** |
| 已经在合 test / 有 MR 在跑 | **不迁移**，在原目录走完；只有**新**任务才用 worktree |

迁移后的自定义特性分支会登记到 `.branches`，后续写命令同时核对登记分支与真实 HEAD。
**adopt 后只要还有 staged / unstaged / 普通 untracked 内容，sync/mrg/preflight/backfill 就会拒绝**：
先核对迁移结果，提交或清理这些改动，再执行上述命令。这是刻意保护，不要用强制命令绕。
提醒用户：不同 clone 之间没有 Git worktree 独占保护，迁移后源目录必须停止在同一分支上改东西。

## 硬约束

- **生产基线（main/master）**：不推送、不合并，除走完五要素确认
- **任何分支的 push 与 MR 都要先问用户**；commit 同样要先问用户，由用户确认后执行
- 提交只用显式文件列表，禁止 `git add -A` / `git add .`
- 基线只能是 main/master（脚本使用白名单）；**禁止从 test/develop/pre 切分支**，也禁止把这些环境名或 main/master 直接作为新任务名
- `new/adopt/sync/mrg/backfill/done/resync` 会核对真实 HEAD、登记/预期分支和仓身份；发现 dev/mrg 被切到环境分支或 detached HEAD 时必须停止，不要用 `--force` / `--ignore-other-worktrees` 绕
- 分支登记在 `$WORKTREE_DIR/.branches`；同任务写命令通过 `.locks/<任务>` 串行，锁内记录 PID/开始时间/命令。残锁用 `silvae unlock <任务>`：活锁拒绝，死锁可清；无 PID 的旧锁需人工确认后 `--yes`。不要在并行任务中直接递归删锁
- 不在 `$WORKER_DIR/` 里改代码；它只用于 fetch（含本地基线快进）和管 worktree
- silvae 管的仓，所有 worktree 都必须用 silvae 命令建在 `$WORKTREE_DIR` 内（`new` / `mrg [--branch] [--pick]` / `resync` / `adopt`）；
  不得在 `$WORKTREE_DIR` 外（尤其 `/tmp`）`git worktree add`——`silvae status` 会列出体系外 worktree，`silvae done` 会告警，看到就人工清理
- 不同分支不能在同一 worktree 出现（git 本身会拦，别用 `--force` 绕）
- 组级文档（组根仓的 `AGENTS.md`/`docs`）：配置了整组检出（SILVAE_FULL_GROUPS）时，组根仓就在 `dev/<组>/` 树上、相对路径天然可达；未配置整组时不可达——别复制它们到检出里

## 常见状况

| 现象 | 处理 |
|---|---|
| 新检出里 `.claude/`、`.vscode/` 不见了 | `silvae new` 会把 worker 中已有的 `.claude/.vscode` 自动做成软链；这些工具路径不妨碍 sync/mrg/preflight/backfill。done 只 unlink 软链，不碰 worker 目标；若是真实工具目录则先备份/人工清理 |
| Agent 会话不继承历史 | worktree 是新项目目录，属正常；要续旧会话用原目录的 resume（如 `claude --resume`） |
| `silvae new` 报 fetch 失败 | 默认失败关闭；只有用户明确接受旧基线时才用 `--no-fetch`，之后先 `silvae sync`、审查并提交，再预检 |
| 分支被别的检出占用 | 说明该任务已在别处检出，先 `silvae status` 查，别强删 |
| mrg 分支落后开发分支 | 先保证 dev 已提交且干净，再重跑带相应确认参数的 `silvae mrg`；目标分支已前进导致沙盘过期时，停下人工同步/重建，不要 force |
| `silvae done` 报普通本地文件/真实工具目录/配置已修改 | 先提交、备份或人工清理；`--yes` 不豁免这些状态。构建产物和受管软链不属于该类阻断 |
| `silvae mrg` 返回 1，但沙盘目录已存在 | 表示有冲突或校验失败；冲突时沙盘已建好并等待解冲突，**非零不等于没创建**。先 `silvae status` / `git status` 看现场 |
| 审批/合并需要 `_to_<目标>` 分支或回灌分支 | 用 `silvae mrg <任务> <目标> --branch <名> [--pick <SHA>]` 或 `silvae resync <目标>`，不要建 `/tmp` worktree |
| `silvae status` 列出"体系外 worktree" / `done` 告警 | 有人在 `$WORKTREE_DIR` 之外（如 `/tmp`）建了 worktree；确认无用后 `git -C <worker单元> worktree remove <路径>`（或 `worktree prune`），以后改走 silvae 命令 |
| `silvae new` 整组中途失败 | 已建仓保留、缺失仓可重跑同一命令补齐；也可核对后 `silvae done` 清理，不把部分成功当成整组完成 |
| kill -9 后提示任务锁存在 | 用 `silvae unlock <任务>`；活锁会拒绝，不要直接 `rm -rf .locks` |
| 不确定子命令参数 | 先 `silvae help` 看总览，或 `silvae <子命令> --help` 查详情；不要猜参数 |
| 在 worker/工作区目录跑 `where` 显示"不是 git 仓" | 不会了——`where` 会识别 worker 总管/工作区根并说明检出位置；若真显示"也不在 worker / 任务工作区里"，说明你跑错了地方，先 `silvae units` / `silvae status` 确认 |
| Windows（Git Bash）上 `agent-rule` 不是软链 | Windows 无管理员权限建不了文件软链：`silvae init` 用 wrapper + 目录 junction + 规则拷贝；`git pull` 后重跑 `silvae init` 刷新规则拷贝（`--check` 会提示是否过期） |
| 改了 silvae 配置后，旧任务行为变了 | 客户策略有指纹防漂移（该客户策略变化后会拒绝继续，`silvae re-pin` 可人工承认）；其余配置项（工具路径/端口/白名单等）**没有**指纹，随当前配置生效——改配置前先 `silvae status` 想清楚影响中的任务 |
