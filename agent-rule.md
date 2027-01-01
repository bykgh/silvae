# silvae worktree 工作流（入口规则）

> 本文件是 silvae 仓库的一部分（`agent-rule.md`），由 `silvae init` 以软链挂到 `~/.claude/rules/silvae.md`：
> 仓库更新即规则更新（git pull 即生效），无需重新安装。本文件不写死任何目录名，环境信息用 `silvae where` 运行时查询。

涉及**多个仓 / 多个需求同时推进 / 起开发分支 / 合并验证 / 发版合并 / 清理检出 / 客户分支交付**时，
先加载 skill `silvae`（`~/.claude/skills/silvae/SKILL.md`），按它执行；不要临时自己拼 `git worktree` 命令。
用户只说自然语言需求即可，agent 自动调用底层 silvae，不要把命令手册当成用户待办。

**用户定制规则**：若 silvae 仓库目录下或 `~/.config/silvae/` 存在 `RULE.md`，先读——
其中的规则视同用户与团队的显式规则，优先于本文件的默认值；读不到就按本文件默认执行。

动手之前（以下都是只读操作，不建检出、不切分支）：

- 不确定某个子命令用法时，先 `silvae help` 查总览，或 `silvae <子命令> --help` 查详情——不要猜参数、不要凭记忆拼。
- 运行 `silvae where`（不带参数，或在某个目录下运行）查看环境：输出里的 `worker :` 是仓库总管目录，
  `工作区 :` 是任务工作区的根目录；任务工作区的布局是 `<工作区根目录>/<任务>/{dev,mrg-<目标>}/<组>/<仓>`；
- 运行 `silvae status` 查看现有任务；
- 先讨论方案：用 `silvae find`、grep、git log 做只读侦查，定下"改哪些仓、每仓改什么"，用户确认后才用 `silvae new <任务> <单元...>` 建检出。

红线（即使 skill 没加载也必须成立）：

- worker 仓只做 fetch 与 worktree 管理，不在里面改业务代码；
- 默认基线只能是 main/master；客户交付只能使用已登记的客户策略（`~/.config/silvae/policies.sh`）里写明的基线，
  **禁止从 test/develop/pre 等环境分支切开发分支**；环境分支只能作为合并目标，不能作为合并源；
  禁止把环境名或 main/master 直接作为新任务名；dev/mrg 检出的真实 HEAD 与登记分支不符时立即停止，不许强绕；
- **五要素确认**：向用户逐项说明，并得到明确的"是"——①改动（业务一句话加变更摘要）②来源分支及其 SHA ③目标分支及其 SHA
  ④变动内容（文件、影响面、回滚办法）⑤是否确认。生产基线（main/master）和客户交付分支的推送与合并，必须先走完五要素确认；
  生产沙盘在确认之后才可加 `--confirm-production`；
- **任何 commit、任何 push、任何 MR 都必须先经用户确认**（含 test/develop）；silvae 的脚本不会替你执行这些动作；
- `--pick` 接受完整或短提交 SHA（工具会在对应仓里自动展开）；短 SHA 有歧义时工具会报错并列出候选，不要自己猜补位。
- test 冲突先走"整体回灌"：用 `silvae resync <test|develop|pre> [单元...]` 建回灌工作区（主基线 → 测试类分支，只合并/暂存），
  回灌后仍然冲突才用 `silvae mrg ... --allow-test-exception`，且需用户确认；
- **worktree 一律建在 silvae 工作区内**：silvae 管的仓，所有 worktree（开发检出、合并沙盘、`<任务>_to_<目标>` MR 合并分支、
  回灌分支、临时验证）都必须走 silvae 命令建在 `$WORKTREE_DIR` 内——开发检出 `silvae new`，合并沙盘 / MR 合并分支
  `silvae mrg <任务> <目标> [--branch <名>] [--pick <SHA>]`，回灌 `silvae resync <目标>`；
  **禁止**在 `$WORKTREE_DIR` 之外（尤其 `/tmp`）对 worker 管的仓执行 `git worktree add`（`/tmp` 临时 worktree 只适用于 worker 体系之外的仓）；
  `silvae status` 会列出体系外 worktree、`silvae done` 会告警，看到就人工清理；
- 提交一律用显式文件列表，禁止 `git add -A` / `git add .`；
- 残锁用 `silvae unlock <任务>` 判活与清理，活锁不得强删；adopt 后先核对并提交或清理未提交的内容，再 sync/mrg/preflight/backfill；
- 客户交付只允许 `silvae new --customer <客户> <任务> <单元>` 或 `silvae adopt --customer <客户> <任务> <源目录>`：
  基线与交付目标必须来自已登记的客户策略并固定 SHA；任务名与首次绑定的客户永久一致；策略文件变化后，旧任务必须停止并人工核对；
- `silvae sync` 的非快进合并与 `silvae backfill --pick` 只暂存、不自动提交；
  `silvae done <任务> --yes` 不豁免普通本地文件、真实工具目录或已修改的配置（已知的构建产物可以清理）；
  任何 remove 失败都必须保留剩余现场，禁止用递归 `rm -rf` 绕过。

当前目录不在任务工作区下时不要硬套 worktree 流程——先运行 `silvae where` 判断真实状态，再决定"原地干完"还是用 `silvae adopt` 迁移。

worker 管的仓上干活一律走 `silvae new` 建任务——需求是流式到达的，"当前单需求"是多需求并行的前夜，不设"单需求直接切分支"的例外。

与用户或团队的显式规则冲突时，以那些规则为准（RULE.md 定制、AGENTS.md、团队规则文件等）。
