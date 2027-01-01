# silvae 仓库 AI 指引

本仓库是 silvae 工具本身的源码仓。

- **用户刚克隆本仓库、想安装/配置 silvae**（如「帮我安装」「引导我配置」）：先读 `AI-INSTALL.md`，按其中步骤一步步引导；写操作前先向用户确认，不要跳过流程直接 `init`。
- **已安装后在本机其他仓库干活**：按 `SKILL.md` 与 `agent-rule.md` 执行（`silvae init` 会把它们挂到各 agent）。
- **在本仓库内做开发/修 bug**：改动后跑 `tests/safety.sh` 验证（需要 bash 4+ 与 perl，例如 macOS Homebrew：`PATH="/opt/homebrew/bin:$PATH" bash tests/safety.sh`）；不要自动 commit/push，提交用显式文件列表。
