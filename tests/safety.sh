#!/usr/bin/env bash
# silvae 安全反向测试：只使用 /tmp 合成仓，不接触真实 WORKER_DIR/WORKTREE_DIR。
set -euo pipefail

SILVAE_HOME="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
IS_WIN=0; case "$(uname -s 2>/dev/null)" in MINGW*|MSYS*|CYGWIN*) IS_WIN=1;; esac
TMP="$(mktemp -d /tmp/silvae-safety.XXXXXX)"
case "$TMP" in /tmp/silvae-safety.*) ;; *) echo "非法测试目录 $TMP" >&2; exit 1;; esac
cleanup() { local rc=$?; if [ "${SILVAE_TEST_KEEP:-0}" = 1 ]; then echo "保留测试现场: $TMP" >&2; else rm -rf "$TMP"; fi; exit "$rc"; }
trap cleanup EXIT
trap 'exit 130' INT

WORKER="$TMP/worker"
WORKTREES="$TMP/worktrees"
REMOTE="$TMP/remotes/demo.git"
SEED="$TMP/seed"
TASK="SAFE-100-安全回归"
POLICY="$TMP/silvae-policies.sh"
PASS=0

silvae_cmd() {
  # 隔离用户配置，保证测试对运行环境与 CI 机器上的 ~/.config/silvae 免疫
  env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" \
      WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" FEAT_PREFIX="" SILVAE_POLICY_FILE="$POLICY" "$SILVAE_HOME/silvae" "$@"
}

pass() { PASS=$((PASS+1)); printf 'ok %02d - %s\n' "$PASS" "$1"; }
fail() { echo "not ok - $1" >&2; [ ! -f "$TMP/last.out" ] || { sed 's/^/  | /' "$TMP/last.out" >&2; }; exit 1; }
expect_ok() {
  local label="$1"; shift
  if "$@" >"$TMP/last.out" 2>&1; then pass "$label"; else fail "${label}（本应成功）"; fi
}
expect_fail() {
  local label="$1"; shift
  if "$@" >"$TMP/last.out" 2>&1; then fail "${label}（本应失败）"; else pass "$label"; fi
}
assert_eq() { [ "$2" = "$3" ] || fail "$1: [$2] != [$3]"; }

mkdir -p "$TMP/remotes" "$WORKER/svc"
git init --bare "$REMOTE" >/dev/null
git init "$SEED" >/dev/null
git -C "$SEED" checkout -b main >/dev/null
git -C "$SEED" config user.name "silvae safety"
git -C "$SEED" config user.email "silvae-safety@example.invalid"
printf 'base\n' > "$SEED/app.txt"
printf 'base\n' > "$SEED/conflict.txt"
printf '*.local\ntarget/\nnode_modules/\n' > "$SEED/.gitignore"
git -C "$SEED" add app.txt conflict.txt .gitignore
git -C "$SEED" commit -m "base" >/dev/null
git -C "$SEED" remote add origin "$REMOTE"
git -C "$SEED" push -u origin main >/dev/null
git -C "$SEED" branch test main
git -C "$SEED" branch master main
git -C "$SEED" push origin test master >/dev/null
git -C "$REMOTE" symbolic-ref HEAD refs/heads/main
git clone "$REMOTE" "$WORKER/svc/demo" >/dev/null 2>&1
git -C "$WORKER/svc/demo" config user.name "silvae safety"
git -C "$WORKER/svc/demo" config user.email "silvae-safety@example.invalid"
cat > "$POLICY" <<'EOF'
silvae_customers() { return 0; }
silvae_delivery_policy() { return 1; }
EOF

expect_fail "任务名 test 被硬拒绝" silvae_cmd new test svc/demo
[ ! -e "$WORKTREES/test" ] || fail "拒绝任务名后仍创建目录"
expect_fail "任务名 master 被硬拒绝" silvae_cmd new master svc/demo

git -C "$SEED" switch test >/dev/null 2>&1
expect_fail "adopt 拒绝源 test 分支" silvae_cmd adopt unsafe-adopt "$SEED"
git -C "$SEED" switch main >/dev/null 2>&1

expect_ok "创建合法开发检出" silvae_cmd new "$TASK" svc/demo
DEV="$WORKTREES/$TASK/dev/svc/demo"
[ -d "$DEV" ] || fail "dev 未创建"
assert_eq "开发分支身份" "$TASK" "$(git -C "$DEV" symbolic-ref --short HEAD)"

expect_fail "非法目标路径被拒绝" silvae_cmd preflight "$TASK" ../test
expect_fail "生产沙盘缺少五要素显式确认参数" silvae_cmd mrg "$TASK" main
[ ! -e "$WORKTREES/$TASK/mrg-main" ] || fail "未确认生产仍创建沙盘"

# 人工把 dev 切到 test：sync 必须在任何 merge 前拒绝。
printf 'feature\n' > "$DEV/feature.txt"
git -C "$DEV" add feature.txt
git -C "$DEV" commit -m "feature" >/dev/null
git -C "$DEV" switch -c test >/dev/null 2>&1
TEST_HEAD="$(git -C "$DEV" rev-parse HEAD)"
expect_fail "dev 实际为 test 时 sync 拒绝写入" silvae_cmd sync "$TASK"
assert_eq "sync 拒绝后 test HEAD 不变" "$TEST_HEAD" "$(git -C "$DEV" rev-parse HEAD)"
git -C "$DEV" switch "$TASK" >/dev/null 2>&1
git -C "$WORKER/svc/demo" branch -D test >/dev/null

# 构造非快进同步：保留 HEAD，不得自动创建 merge commit。
printf 'upstream\n' > "$SEED/upstream.txt"
git -C "$SEED" add upstream.txt
git -C "$SEED" commit -m "upstream" >/dev/null
git -C "$SEED" push origin main >/dev/null
SYNC_HEAD="$(git -C "$DEV" rev-parse HEAD)"
expect_ok "非快进 sync 成功但只暂存" silvae_cmd sync "$TASK"
assert_eq "sync 不自动移动开发 HEAD" "$SYNC_HEAD" "$(git -C "$DEV" rev-parse HEAD)"
git -C "$DEV" rev-parse -q --verify MERGE_HEAD >/dev/null || fail "非快进 sync 未留下待提交合并"
git -C "$DEV" merge --abort

# 构造 feature→test 冲突，preflight 必须非零。
printf 'feature conflict\n' > "$DEV/conflict.txt"
git -C "$DEV" add conflict.txt
git -C "$DEV" commit -m "feature conflict" >/dev/null
git -C "$SEED" switch test >/dev/null 2>&1
printf 'test conflict\n' > "$SEED/conflict.txt"
git -C "$SEED" add conflict.txt
git -C "$SEED" commit -m "test conflict" >/dev/null
git -C "$SEED" push origin test >/dev/null
expect_fail "真实冲突 preflight 返回非零" silvae_cmd preflight "$TASK" test

# 测试沙盘需要例外参数；冲突保留在沙盘，dev 不受影响。
expect_fail "测试沙盘缺少例外确认参数" silvae_cmd mrg "$TASK" test
expect_fail "沙盘冲突可见且返回非零" silvae_cmd mrg "$TASK" test --allow-test-exception
MRG_DIR="$WORKTREES/$TASK/mrg-test/svc/demo"
[ -d "$MRG_DIR" ] || fail "测试沙盘未创建"
assert_eq "dev 未被沙盘冲突污染" "$TASK" "$(git -C "$DEV" symbolic-ref --short HEAD)"
printf 'resolved\n' > "$MRG_DIR/conflict.txt"
git -C "$MRG_DIR" add conflict.txt
git -C "$MRG_DIR" commit -m "resolve test conflict" >/dev/null

# 额外解冲突提交回填：必须指定单元和完整 SHA，且只暂存不提交。
printf 'backfill\n' > "$MRG_DIR/resolution-extra.txt"
git -C "$MRG_DIR" add resolution-extra.txt
git -C "$MRG_DIR" commit -m "extra resolution" >/dev/null
EXTRA="$(git -C "$MRG_DIR" rev-parse HEAD)"
expect_fail "backfill 缺少 unit 时拒绝 pick" silvae_cmd backfill "$TASK" test --pick "$EXTRA"
BF_HEAD="$(git -C "$DEV" rev-parse HEAD)"
expect_ok "backfill 应用候选提交但不自动 commit" silvae_cmd backfill "$TASK" test --unit svc/demo --pick "$EXTRA"
assert_eq "backfill 不移动开发 HEAD" "$BF_HEAD" "$(git -C "$DEV" rev-parse HEAD)"
git -C "$DEV" diff --cached --quiet -- resolution-extra.txt && fail "backfill 未暂存额外文件" || true
git -C "$DEV" reset --hard HEAD >/dev/null

# 已有沙盘被切到 test 后，再次 mrg 必须拒绝，不能 merge 到 test。
git -C "$MRG_DIR" switch test >/dev/null 2>&1
TEST_HEAD="$(git -C "$MRG_DIR" rev-parse HEAD)"
expect_fail "已有沙盘实际为 test 时 mrg 拒绝" silvae_cmd mrg "$TASK" test --allow-test-exception
assert_eq "mrg 拒绝后 test HEAD 不变" "$TEST_HEAD" "$(git -C "$MRG_DIR" rev-parse HEAD)"
git -C "$MRG_DIR" switch "mrg/$TASK-test" >/dev/null 2>&1

# 正常生产路径：预检通过、确认后建沙盘，status/done 都识别 main。
expect_ok "无冲突生产 preflight 正常通过" silvae_cmd preflight "$TASK" main
expect_ok "五要素确认后生产沙盘可创建" silvae_cmd mrg "$TASK" main --confirm-production
PROD_DIR="$WORKTREES/$TASK/mrg-main/svc/demo"
[ -d "$PROD_DIR" ] || fail "生产沙盘未创建"
expect_ok "status 覆盖 main 沙盘" silvae_cmd status
git -C "$PROD_DIR" merge --abort

# 默认 fetch 失败不能使用旧基线。
git clone "$REMOTE" "$WORKER/svc/broken" >/dev/null 2>&1
git -C "$WORKER/svc/broken" remote set-url origin "$TMP/no-such-remote.git"
expect_fail "new 默认 fetch 失败即失败" silvae_cmd new fetch-fail svc/broken
[ ! -e "$WORKTREES/fetch-fail" ] || fail "fetch 失败仍创建任务目录"

# adopt 同名不同 SHA 必须停止，不能沿用 worker 后仍搬补丁。
git -C "$WORKER/svc/demo" branch shared origin/main
git clone "$REMOTE" "$TMP/source2" >/dev/null 2>&1
git -C "$TMP/source2" config user.name "silvae safety"
git -C "$TMP/source2" config user.email "silvae-safety@example.invalid"
git -C "$TMP/source2" switch -c shared >/dev/null 2>&1
printf 'other\n' > "$TMP/source2/other.txt"
git -C "$TMP/source2" add other.txt
git -C "$TMP/source2" commit -m "other shared history" >/dev/null
expect_fail "adopt 同名不同 SHA 硬失败" silvae_cmd adopt adopt-shared "$TMP/source2"
[ ! -e "$WORKTREES/adopt-shared" ] || fail "adopt 分叉后仍创建目标"

# 未跟踪与 ignored 文件均阻断；--yes 不得豁免。
printf 'keep\n' > "$DEV/untracked.txt"
printf 'keep\n' > "$DEV/secret.local"
expect_fail "done 拒绝删除未跟踪/ignored 文件" silvae_cmd done "$TASK" --yes
[ -f "$DEV/untracked.txt" ] && [ -f "$DEV/secret.local" ] || fail "done 阻断后本地文件丢失"
rm -f "$DEV/untracked.txt" "$DEV/secret.local"

# worktree remove 失败时不得递归删任务根；解锁后可恢复清理。
git -C "$WORKER/svc/demo" worktree lock "$DEV"
expect_fail "locked worktree 清理失败并保留现场" silvae_cmd done "$TASK" --yes
[ -d "$WORKTREES/$TASK" ] && [ -d "$DEV" ] || fail "remove 失败后任务目录被递归删除"
git -C "$WORKER/svc/demo" worktree unlock "$DEV"
expect_ok "解除锁定后可完成清理" silvae_cmd done "$TASK" --yes
[ ! -e "$WORKTREES/$TASK" ] || fail "成功清理后任务目录仍存在"

# 无净改动的上下文仓不应被预检/合并扩大成全组发版。
git clone "$REMOTE" "$WORKER/svc/context" >/dev/null 2>&1
UNCHANGED="SAFE-101-无改动上下文"
expect_ok "建立无改动上下文任务" silvae_cmd new "$UNCHANGED" svc/context
expect_ok "无改动仓 preflight 正常跳过" silvae_cmd preflight "$UNCHANGED" test
expect_ok "无改动仓 mrg 正常跳过" silvae_cmd mrg "$UNCHANGED" test --allow-test-exception
[ ! -e "$WORKTREES/$UNCHANGED/mrg-test" ] || fail "无改动仓仍创建测试沙盘"
expect_ok "无改动任务正常清理" silvae_cmd done "$UNCHANGED" --yes

# adopt 正常路径：本地独有提交 + staged + unstaged + untracked 一起迁移，既有分支不被 done 删除。
git clone "$REMOTE" "$TMP/source3" >/dev/null 2>&1
git -C "$TMP/source3" config user.name "silvae safety"
git -C "$TMP/source3" config user.email "silvae-safety@example.invalid"
git -C "$TMP/source3" switch -c carry-feature >/dev/null 2>&1
printf 'local commit\n' > "$TMP/source3/local.txt"
git -C "$TMP/source3" add local.txt
git -C "$TMP/source3" commit -m "local only" >/dev/null
printf 'staged\n' > "$TMP/source3/staged.txt"
git -C "$TMP/source3" add staged.txt
printf 'unstaged\n' >> "$TMP/source3/app.txt"
printf 'untracked\n' > "$TMP/source3/untracked.txt"
expect_ok "adopt 正常迁移提交与三类改动" silvae_cmd adopt carry-task "$TMP/source3"
CARRY="$WORKTREES/carry-task/dev/svc/context"
[ -f "$CARRY/staged.txt" ] && [ -f "$CARRY/untracked.txt" ] || fail "adopt 文件迁移不完整"
assert_eq "adopt 保留本地独有提交" "$(git -C "$TMP/source3" rev-parse HEAD)" "$(git -C "$CARRY" rev-parse HEAD)"
expect_fail "adopt 后未提交内容阻断 sync" silvae_cmd sync carry-task
git -C "$CARRY" reset --hard HEAD >/dev/null
rm -f "$CARRY/untracked.txt"
expect_ok "adopt 任务可清理且保留原分支" silvae_cmd done carry-task --yes
git -C "$WORKER/svc/context" rev-parse --verify refs/heads/carry-feature >/dev/null || fail "done 删除了 adopt 的既有分支"

# adopt 后只要还有未提交内容就必须停下；flag 可前置且 dry-run 不建目标。
expect_ok "adopt 支持前置 dry-run" silvae_cmd adopt --dry-run flag-first "$TMP/source3"
[ ! -e "$WORKTREES/flag-first" ] || fail "adopt dry-run 创建了目标"
expect_ok "find 可用 unit 限定范围" silvae_cmd find --unit svc/demo base
expect_ok "ports 正常读取配置" silvae_cmd ports

# 工具软链 + 可重建构建产物：写命令和 done 都可用，worker 源目录不受影响。
mkdir -p "$WORKER/svc/demo/.claude" "$WORKER/svc/demo/.vscode"
printf 'worker settings\n' > "$WORKER/svc/demo/.claude/settings.json"
printf 'worker ide\n' > "$WORKER/svc/demo/.vscode/settings.json"
LOCAL="SAFE-201-本地文件"
expect_ok "创建带工具软链的任务" silvae_cmd new "$LOCAL" svc/demo
LOCAL_DEV="$WORKTREES/$LOCAL/dev/svc/demo"
if [ "$IS_WIN" = 0 ]; then
  [ -L "$LOCAL_DEV/.claude" ] && [ -L "$LOCAL_DEV/.vscode" ] || fail "工具目录未按配置建立软链"
else
  [ -f "$LOCAL_DEV/.claude/settings.json" ] && [ -f "$LOCAL_DEV/.vscode/settings.json" ] || fail "Windows 下工具目录链接未生效"
fi
expect_ok "工具软链不阻断 sync" silvae_cmd sync "$LOCAL"
expect_ok "工具软链不阻断 preflight" silvae_cmd preflight "$LOCAL" test
mkdir -p "$LOCAL_DEV/target" "$LOCAL_DEV/node_modules/pkg"
printf 'build\n' > "$LOCAL_DEV/target/app.jar"
printf 'module\n' > "$LOCAL_DEV/node_modules/pkg/index.js"
expect_ok "工具软链与构建产物可正常清理" silvae_cmd done "$LOCAL" --yes
[ -f "$WORKER/svc/demo/.claude/settings.json" ] && [ -f "$WORKER/svc/demo/.vscode/settings.json" ] || fail "done 删除软链影响了 worker 源文件"
[ ! -e "$WORKTREES/$LOCAL" ] || fail "含构建产物的任务未清理"

# 真实工具目录可能含本地状态，仍须阻断，不能按构建产物静默删除。
REAL_TOOL="SAFE-202-真实工具目录"
expect_ok "创建真实工具目录测试任务" silvae_cmd new "$REAL_TOOL" svc/demo
REAL_DEV="$WORKTREES/$REAL_TOOL/dev/svc/demo"
unlink "$REAL_DEV/.claude"
mkdir "$REAL_DEV/.claude"
printf 'local state\n' > "$REAL_DEV/.claude/local.json"
expect_fail "真实工具目录仍阻断 done" silvae_cmd done "$REAL_TOOL" --yes
[ -f "$REAL_DEV/.claude/local.json" ] || fail "真实工具目录被静默删除"
rm -f "$REAL_DEV/.claude/local.json"
rmdir "$REAL_DEV/.claude"
expect_ok "人工处理真实工具目录后可清理" silvae_cmd done "$REAL_TOOL" --yes

# 仓库自己跟踪工具路径（如 .claude/CLAUDE.md）：属仓库内容，不建软链、不报错，done 正常清理。
TRACKED_TOOL="SAFE-203-仓库跟踪工具路径"
TRACKED_REMOTE="$TMP/remotes/tracked.git"
git init -q --bare "$TRACKED_REMOTE"
git clone -q "$TRACKED_REMOTE" "$TMP/tracked-seed" >/dev/null 2>&1
git -C "$TMP/tracked-seed" config user.name "silvae safety"
git -C "$TMP/tracked-seed" config user.email "silvae-safety@example.invalid"
mkdir -p "$TMP/tracked-seed/.claude" && printf 'tracked claude\n' > "$TMP/tracked-seed/.claude/CLAUDE.md"
git -C "$TMP/tracked-seed" add .claude/CLAUDE.md >/dev/null
git -C "$TMP/tracked-seed" commit -q -m "track .claude" >/dev/null
git -C "$TMP/tracked-seed" push -q origin HEAD:main >/dev/null
git -C "$TRACKED_REMOTE" symbolic-ref HEAD refs/heads/main >/dev/null 2>&1 || true
git clone -q "$TRACKED_REMOTE" "$WORKER/svc/tracked" >/dev/null 2>&1
git -C "$WORKER/svc/tracked" config user.name "silvae safety"
git -C "$WORKER/svc/tracked" config user.email "silvae-safety@example.invalid"
expect_ok "仓库跟踪工具路径时 new 不报错" silvae_cmd new "$TRACKED_TOOL" svc/tracked
TRACKED_DEV="$WORKTREES/$TRACKED_TOOL/dev/svc/tracked"
[ -f "$TRACKED_DEV/.claude/CLAUDE.md" ] || fail "仓库跟踪的工具文件丢失"
[ -L "$TRACKED_DEV/.claude" ] && fail "仓库跟踪的工具目录被建成了软链"
expect_ok "仓库跟踪工具路径的任务可清理" silvae_cmd done "$TRACKED_TOOL" --yes
rm -rf "$WORKER/svc/tracked" "$TMP/tracked-seed" "$TRACKED_REMOTE"

# 残锁：活锁拒绝、死锁可清、无 PID 旧锁需显式确认。
mkdir -p "$WORKTREES/.locks/active-lock"
printf '%s\n' "$$" > "$WORKTREES/.locks/active-lock/pid"
expect_fail "活锁拒绝 unlock" silvae_cmd unlock active-lock
[ -d "$WORKTREES/.locks/active-lock" ] || fail "活锁被错误删除"
rm -f "$WORKTREES/.locks/active-lock/pid"
rmdir "$WORKTREES/.locks/active-lock"
mkdir "$WORKTREES/.locks/dead-lock"
printf '999999\n' > "$WORKTREES/.locks/dead-lock/pid"
expect_ok "死锁可 unlock" silvae_cmd unlock dead-lock
mkdir "$WORKTREES/.locks/legacy-lock"
expect_fail "无 PID 旧锁默认拒绝" silvae_cmd unlock legacy-lock
expect_ok "无 PID 旧锁显式确认后可清" silvae_cmd unlock legacy-lock --yes

# 只有空目录、没有 worktree 的空壳任务也可清理；文件残留仍拒绝。
mkdir -p "$WORKTREES/empty-task/dev/svc"
printf 'empty-task\t9\n' >> "$WORKTREES/.ports"
expect_ok "空壳任务可由 done 清理" silvae_cmd done empty-task --yes
[ ! -e "$WORKTREES/empty-task" ] || fail "空壳任务目录仍存在"
if awk -F '\t' '$1=="empty-task"{found=1} END{exit !found}' "$WORKTREES/.ports"; then fail "空壳任务端口记录仍残留"; fi
mkdir -p "$WORKTREES/nonempty-shell/dev/svc"
printf 'keep\n' > "$WORKTREES/nonempty-shell/dev/svc/file.txt"
expect_fail "含文件的空壳任务仍拒绝" silvae_cmd done nonempty-shell --yes
[ -f "$WORKTREES/nonempty-shell/dev/svc/file.txt" ] || fail "空壳清理误删文件"

# 客户交付策略：独立基线、逻辑 test/deploy、生产确认和任务客户绑定。
git -C "$SEED" switch main >/dev/null 2>&1
git -C "$SEED" switch -c customer/acme-prod >/dev/null 2>&1
printf 'acme custom\n' > "$SEED/acme.txt"
git -C "$SEED" add acme.txt
git -C "$SEED" commit -m "acme custom" >/dev/null
git -C "$SEED" push -u origin customer/acme-prod >/dev/null
git -C "$SEED" branch customer/acme-test customer/acme-prod
git -C "$SEED" push origin customer/acme-test >/dev/null
cat > "$POLICY" <<'EOF'
silvae_customers() { case "$1" in svc/demo|svc/context) echo "acme";; *) echo "";; esac; }
silvae_delivery_policy() {
  case "$1:$2" in
    svc/demo:acme|svc/context:acme) echo "customer/acme-prod|customer/acme-test|customer/acme-prod";;
    *) return 1;;
  esac
}
EOF

expect_fail "未登记客户被 new 拒绝" silvae_cmd new --customer ghost ACME-GHOST svc/demo
expect_ok "客户基线可显式 fetch" silvae_cmd fetch --customer acme svc/demo
expect_ok "客户 new dry-run 正常" silvae_cmd new --dry-run --customer acme ACME-DRY svc/demo
[ ! -e "$WORKTREES/ACME-DRY" ] || fail "客户 dry-run 创建目录"
if awk -F '\t' '$1=="ACME-DRY"{found=1} END{exit !found}' "$WORKTREES/.tasks" 2>/dev/null; then fail "客户 dry-run 写入任务登记"; fi
git -C "$SEED" switch customer/acme-prod >/dev/null 2>&1
expect_fail "直接 adopt 客户交付分支被拒绝" silvae_cmd adopt --customer acme direct-delivery "$SEED"
expect_ok "无目录失败任务可注销" silvae_cmd done direct-delivery --yes
git -C "$SEED" switch main >/dev/null 2>&1

expect_ok "按客户基线创建任务" silvae_cmd new --customer acme ACME-1 svc/demo
ACME_DEV="$WORKTREES/ACME-1/dev/svc/demo"
[ -f "$ACME_DEV/acme.txt" ] || fail "客户任务没有使用客户交付基线"
assert_eq "客户任务开发分支" "ACME-1" "$(git -C "$ACME_DEV" symbolic-ref --short HEAD)"
expect_fail "活动任务不能改绑默认流程" silvae_cmd new ACME-1 svc/demo
expect_fail "客户任务拒绝直接 main 预检" silvae_cmd preflight ACME-1 main
printf 'acme feature\n' > "$ACME_DEV/acme-feature.txt"
git -C "$ACME_DEV" add acme-feature.txt
git -C "$ACME_DEV" commit -m "acme feature" >/dev/null
expect_ok "客户逻辑 test 映射到客户测试分支" silvae_cmd preflight ACME-1 test
expect_ok "客户逻辑 deploy 映射到客户交付分支" silvae_cmd preflight ACME-1 deploy
if ! awk 'index($0,"customer/acme-prod"){found=1} END{exit !found}' "$TMP/last.out"; then fail "deploy 未解析到客户物理分支"; fi
expect_fail "客户 deploy 缺少生产确认" silvae_cmd mrg ACME-1 deploy
expect_ok "客户 deploy 确认后创建沙盘" silvae_cmd mrg ACME-1 deploy --confirm-production
ACME_MRG="$WORKTREES/ACME-1/mrg-deploy/svc/demo"
[ -f "$ACME_MRG/acme.txt" ] && [ -f "$ACME_MRG/acme-feature.txt" ] || fail "客户沙盘基线或特性内容错误"
assert_eq "客户沙盘分支使用逻辑目标" "mrg/ACME-1-deploy" "$(git -C "$ACME_MRG" symbolic-ref --short HEAD)"
expect_ok "status 覆盖客户 deploy 沙盘" silvae_cmd status
if ! awk 'index($0,"mrg-deploy"){found=1} END{exit !found}' "$TMP/last.out"; then fail "status 未展示 mrg-deploy"; fi
git -C "$ACME_MRG" merge --abort
expect_ok "客户任务正常清理" silvae_cmd done ACME-1 --yes
[ ! -e "$WORKTREES/ACME-1" ] || fail "客户任务目录未清理"
expect_fail "已收尾任务也不能改绑默认流程" silvae_cmd new ACME-1 svc/demo

# 策略文件变化后，旧任务不能悄悄切换到新基线/交付分支。
expect_ok "默认任务在策略漂移前创建" silvae_cmd new DEFAULT-POLICY svc/demo
expect_ok "创建策略漂移测试任务" silvae_cmd new --customer acme ACME-POLICY svc/demo
cp "$POLICY" "$TMP/policy.before-drift"
printf '\n# policy drift fixture\n' >> "$POLICY"
expect_ok "策略变化后默认任务不受影响" silvae_cmd preflight DEFAULT-POLICY test
cat >> "$POLICY" <<'EOF'
silvae_customers() { case "$1" in svc/demo|svc/context) echo "acme bravo";; *) echo "";; esac; }
silvae_delivery_policy() {
  case "$1:$2" in
    svc/demo:acme|svc/context:acme) echo "customer/acme-prod|customer/acme-test|customer/acme-prod";;
    svc/demo:bravo|svc/context:bravo) echo "main|-|main";;
    *) return 1;;
  esac
}
EOF
expect_ok "新增其他客户策略不影响既有客户任务" silvae_cmd preflight ACME-POLICY test
cp "$TMP/policy.before-drift" "$POLICY"
printf '\nsilvae_delivery_policy() { case "$1:$2" in svc/demo:acme|svc/context:acme) echo "customer/acme-test|customer/acme-test|customer/acme-test";; *) return 1;; esac; }\n' >> "$POLICY"
expect_fail "自己客户策略变化后旧任务 preflight 拒绝" silvae_cmd preflight ACME-POLICY test
expect_ok "人工重钉后旧客户任务可继续" silvae_cmd re-pin ACME-POLICY
expect_ok "重钉后旧客户任务可 preflight" silvae_cmd preflight ACME-POLICY test
cp "$TMP/policy.before-drift" "$POLICY"
expect_fail "重钉后恢复旧策略再次拦下" silvae_cmd preflight ACME-POLICY test
expect_ok "人工重钉承认旧策略恢复" silvae_cmd re-pin ACME-POLICY
expect_ok "默认任务可清理" silvae_cmd done DEFAULT-POLICY --yes
expect_ok "重钉后的客户任务可清理" silvae_cmd done ACME-POLICY --yes

# 客户 adopt 正常路径：合法特性分支可迁移、预检并清理。
git clone "$REMOTE" "$TMP/source4" >/dev/null 2>&1
git -C "$TMP/source4" config user.name "silvae safety"
git -C "$TMP/source4" config user.email "silvae-safety@example.invalid"
git -C "$TMP/source4" switch -c acme-feature origin/customer/acme-prod >/dev/null 2>&1
printf 'adopt customer\n' > "$TMP/source4/adopt-customer.txt"
git -C "$TMP/source4" add adopt-customer.txt
git -C "$TMP/source4" commit -m "adopt customer feature" >/dev/null
expect_ok "客户 adopt 合法特性分支" silvae_cmd adopt --customer acme ACME-ADOPT "$TMP/source4"
ACME_ADOPT="$WORKTREES/ACME-ADOPT/dev/svc/context"
[ -f "$ACME_ADOPT/acme.txt" ] && [ -f "$ACME_ADOPT/adopt-customer.txt" ] || fail "客户 adopt 基线或提交缺失"
expect_ok "客户 adopt 后可做 deploy 预检" silvae_cmd preflight ACME-ADOPT deploy
expect_ok "客户 adopt 任务可清理" silvae_cmd done ACME-ADOPT --yes

# 默认 adopt 不能把客户交付历史带入默认 main 流程。
expect_fail "默认 adopt 拒绝客户历史" silvae_cmd adopt DEFAULT-CUSTOMER-HIST "$TMP/source4"
expect_ok "默认 adopt 拒绝后的空任务可注销" silvae_cmd done DEFAULT-CUSTOMER-HIST --yes

# 客户交付分支与逻辑沙盘名碰撞时，首次 worktree add 前就必须拒绝。
cp "$POLICY" "$TMP/policy.normal"
cat > "$POLICY" <<'EOF'
silvae_customers() { case "$1" in svc/demo) echo "acme";; *) echo "";; esac; }
silvae_delivery_policy() {
  case "$1:$2" in
    svc/demo:acme) echo "customer/acme-prod|customer/acme-test|mrg/acme-deploy";;
    *) return 1;;
  esac
}
EOF
expect_ok "创建沙盘碰撞测试任务" silvae_cmd new --customer acme acme svc/demo
COLLISION_DEV="$WORKTREES/acme/dev/svc/demo"
printf 'collision feature\n' > "$COLLISION_DEV/collision.txt"
git -C "$COLLISION_DEV" add collision.txt
git -C "$COLLISION_DEV" commit -m "collision feature" >/dev/null
expect_fail "沙盘分支撞客户交付分支时拒绝" silvae_cmd mrg acme deploy --confirm-production
[ ! -e "$WORKTREES/acme/mrg-deploy" ] || fail "碰撞后仍创建 mrg-deploy 目录"
if git -C "$WORKER/svc/demo" rev-parse --verify --quiet refs/heads/mrg/acme-deploy >/dev/null; then fail "碰撞后仍创建客户同名沙盘分支"; fi
expect_ok "碰撞拒绝后任务可清理" silvae_cmd done acme --yes
cp "$TMP/policy.normal" "$POLICY"

# 复用已有分支（INHERIT）：未推送提交数必须是数字（回归 rev-parse --count 误用）。
git -C "$WORKER/svc/demo" branch SAFE-204 origin/main
expect_ok "复用已有分支建任务（INHERIT 路径）" silvae_cmd new SAFE-204 svc/demo
if grep -q '含 0 个未推送提交' "$TMP/last.out" && ! grep -q -- '--count' "$TMP/last.out"; then
  pass "INHERIT 提交数为数字"
else
  fail "INHERIT 输出异常: $(grep INHERIT "$TMP/last.out" | head -1)"
fi
expect_ok "INHERIT 任务可清理" silvae_cmd done SAFE-204 --yes
git -C "$WORKER/svc/demo" branch -D SAFE-204 >/dev/null 2>&1 || true

# 已吸收测试环境历史的 dev 不允许 sync 继续前进。
expect_ok "创建历史污染同步测试任务" silvae_cmd new HIST-SYNC svc/demo
HIST_DEV="$WORKTREES/HIST-SYNC/dev/svc/demo"
git -C "$WORKER/svc/demo" fetch --quiet origin test
git -C "$HIST_DEV" merge --no-ff origin/test >/dev/null 2>&1
expect_fail "dev 含测试历史时 sync 拒绝" silvae_cmd sync HIST-SYNC
expect_ok "历史污染测试任务可清理" silvae_cmd done HIST-SYNC --yes

# 目录被手工删除但 Git 仍登记 worktree 时，不能伪装成无目录失败任务。
expect_ok "创建悬挂元数据测试任务" silvae_cmd new HANG-1 svc/demo
HANG_ROOT="$WORKTREES/HANG-1"
case "$HANG_ROOT" in "$WORKTREES"/HANG-1) rm -rf "$HANG_ROOT";; *) fail "悬挂测试路径异常";; esac
expect_fail "目录缺失但 Git 有登记时拒绝注销" silvae_cmd done HANG-1 --yes
git -C "$WORKER/svc/demo" worktree prune
expect_ok "prune 悬挂登记后可注销" silvae_cmd done HANG-1 --yes

# adopt 反查回退：源目录无 origin 时，按目录 basename 与单元唯一同名定位。
mkdir -p "$TMP/legacy"
git clone "$REMOTE" "$TMP/legacy/context" >/dev/null 2>&1
git -C "$TMP/legacy/context" remote remove origin
git -C "$TMP/legacy/context" switch -c ctx-feature >/dev/null 2>&1
printf 'ctx\n' > "$TMP/legacy/context/ctx.txt"
git -C "$TMP/legacy/context" add ctx.txt
git -C "$TMP/legacy/context" commit -m "ctx feature" >/dev/null
expect_ok "adopt 反查回退：basename 唯一匹配" silvae_cmd adopt BN-TASK "$TMP/legacy/context"
expect_ok "basename adopt 任务可清理" silvae_cmd done BN-TASK --yes

# 配置分层：用户配置文件补齐目录与策略（env 未设时生效）；显式策略缺失快速失败。
USERCFG="$TMP/user-config.sh"
cat > "$USERCFG" <<EOF
WORKER_DIR="\${WORKER_DIR:-$WORKER}"
WORKTREE_DIR="\${WORKTREE_DIR:-$WORKTREES}"
SILVAE_POLICY_FILE="$POLICY"
EOF
expect_ok "用户配置文件可补齐目录与策略" env SILVAE_USER_CONFIG="$USERCFG" "$SILVAE_HOME/silvae" units
BADCFG="$TMP/bad-user-config.sh"
printf 'SILVAE_POLICY_FILE="%s"\n' "$TMP/no-such-policy.sh" > "$BADCFG"
expect_fail "显式策略文件缺失时快速失败" env SILVAE_USER_CONFIG="$BADCFG" "$SILVAE_HOME/silvae" units

# repo_meta 覆盖（回归：默认 silvae_repo_meta 定义在用户配置之后，会把用户的覆盖函数冲掉）。
META_CFG="$TMP/meta-config.sh"
cat > "$META_CFG" <<'EOF'
silvae_repo_meta() {
  case "$1" in
    svc/demo) echo "master|meta-local.txt=copy";;
    *) echo "auto|";;
  esac
}
EOF
meta_out="$(env SILVAE_USER_CONFIG="$META_CFG" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" bash -c 'source "'"$SILVAE_HOME"'/silvae.lib.sh"; meta_of svc/demo')"
if [ "$meta_out" = "master|meta-local.txt=copy" ]; then pass "用户配置可覆盖 silvae_repo_meta"; else fail "用户配置覆盖 silvae_repo_meta 被默认定义冲掉: [$meta_out]"; fi
meta_def="$(env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" bash -c 'source "'"$SILVAE_HOME"'/silvae.lib.sh"; meta_of svc/demo')"
assert_eq "未覆盖时 silvae_repo_meta 保持默认" "auto|" "$meta_def"
printf 'meta local\n' > "$WORKER/svc/demo/meta-local.txt"
expect_ok "repo_meta 显式基线与 copy 规则建任务" env SILVAE_USER_CONFIG="$META_CFG" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" "$SILVAE_HOME/silvae" new META-1 svc/demo
META_DEV="$WORKTREES/META-1/dev/svc/demo"
[ -f "$META_DEV/meta-local.txt" ] || fail "repo_meta copy 规则未搬运本地文件"
assert_eq "repo_meta 显式基线生效" "$(git -C "$WORKER/svc/demo" rev-parse origin/master)" "$(git -C "$META_DEV" rev-parse HEAD)"
expect_ok "repo_meta 规则任务可清理" env SILVAE_USER_CONFIG="$META_CFG" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" "$SILVAE_HOME/silvae" done META-1 --yes
rm -f "$WORKER/svc/demo/meta-local.txt"

# where 诊断：worker/工作区等管理目录不是 git 仓时，明确说明并给出下一步，不再只说"不是 git 仓"。
# （注意：不要用 `cmd | grep -q` —— grep -q 提前退出会让写端吃 SIGPIPE，配合 pipefail 误报失败）
mkdir -p "$TMP/plain"
expect_ok "where 识别 worker 总管目录" silvae_cmd where "$WORKER"
where_out="$(silvae_cmd where "$WORKER")"
case "$where_out" in *"仓库总管"*) pass "where 说明 worker 总管与下一步";; *) fail "where 未说明 worker 总管: $where_out";; esac
case "$where_out" in *"worker : "*"$WORKER"*) pass "where 打印配置根路径";; *) fail "where 未打印配置根: $where_out";; esac
expect_ok "where 识别任务工作区根" silvae_cmd where "$WORKTREES"
where_out="$(silvae_cmd where "$WORKTREES")"
case "$where_out" in *"任务工作区根"*) pass "where 说明工作区根与下一步";; *) fail "where 未说明工作区根: $where_out";; esac
expect_fail "where 对无关目录仍返回非零" silvae_cmd where "$TMP/plain"

# 体系外 git 仓：提示放入 worker/adopt，不得建议"新任务走 silvae new"（照做必撞单元不存在）。
where_out="$(silvae_cmd where "$SILVAE_HOME" || true)"
case "$where_out" in *"先放入 worker"*) pass "体系外仓提示正确";; *) fail "体系外仓提示缺失: $where_out";; esac
if printf '%s' "$where_out" | grep -q "新任务走 silvae new"; then fail "体系外仓仍误导走 silvae new"; else pass "体系外仓不再误导"; fi

# 端口唯一性：并行任务的 dev server 端口不得重复（回归 port_for_task 索引 bug）。
dup="$(silvae_cmd ports | awk '{print $2}' | sort | uniq -d | wc -l | tr -d ' ')"
if [ "$dup" = 0 ]; then pass "并行任务端口唯一"; else fail "端口分配重复: $(silvae_cmd ports | awk '{print $2}' | sort | uniq -d)"; fi

# 端口序号：新环境从 0 起（首个任务端口 = PORT_BASE）；已有旧登记（1 起）解析不变、新任务取最大 + 1。
PC_FRESH="$TMP/ports-fresh"
p1="$(env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$PC_FRESH" SILVAE_POLICY_FILE="$POLICY" PORT_BASE=5173 PORT_STEP=100 bash -c 'source "'"$SILVAE_HOME"'/silvae.lib.sh"; port_for_task fresh-a')"
p2="$(env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$PC_FRESH" SILVAE_POLICY_FILE="$POLICY" PORT_BASE=5173 PORT_STEP=100 bash -c 'source "'"$SILVAE_HOME"'/silvae.lib.sh"; port_for_task fresh-b')"
if [ "$p1" = 5173 ] && [ "$p2" = 5273 ]; then pass "新环境首个任务端口 = PORT_BASE（序号 0 起）"; else fail "新环境端口起点错误: [$p1] [$p2]"; fi
PC_LEGACY="$TMP/ports-legacy"; mkdir -p "$PC_LEGACY"
printf 'legacy-a\t1\n' > "$PC_LEGACY/.ports"
p3="$(env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$PC_LEGACY" SILVAE_POLICY_FILE="$POLICY" PORT_BASE=5173 PORT_STEP=100 bash -c 'source "'"$SILVAE_HOME"'/silvae.lib.sh"; port_for_task legacy-a')"
p4="$(env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$PC_LEGACY" SILVAE_POLICY_FILE="$POLICY" PORT_BASE=5173 PORT_STEP=100 bash -c 'source "'"$SILVAE_HOME"'/silvae.lib.sh"; port_for_task fresh-c')"
if [ "$p3" = 5273 ] && [ "$p4" = 5373 ]; then pass "已有旧序号（1 起）解析不变，新任务取最大 + 1"; else fail "已有端口登记被改动: [$p3] [$p4]"; fi

# 并发分配：两个任务同时请求端口，哨兵锁应保证端口不重复（回归端口竞态）。
env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" bash -c 'source "'"$SILVAE_HOME"'/silvae.lib.sh"; port_for_task race-a' >"$TMP/pa" 2>/dev/null &
pa=$!
env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" bash -c 'source "'"$SILVAE_HOME"'/silvae.lib.sh"; port_for_task race-b' >"$TMP/pb" 2>/dev/null &
pb=$!
wait "$pa" "$pb" || true
pa_v="$(cat "$TMP/pa" 2>/dev/null)"; pb_v="$(cat "$TMP/pb" 2>/dev/null)"
if [ -n "$pa_v" ] && [ -n "$pb_v" ] && [ "$pa_v" != "$pb_v" ]; then pass "并发端口分配不重复"; else fail "并发端口分配撞车: [$pa_v] [$pb_v]"; fi

# 默认模式（未设策略文件）：不得报未绑定变量，指纹列允许为 missing，流程可走通。
expect_ok "无策略文件模式可建任务" env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" "$SILVAE_HOME/silvae" new NOPOLICY-1 svc/demo
if grep -qE "未绑定的变量|unbound variable" "$TMP/last.out"; then fail "默认模式 stderr 报未绑定变量"; else pass "默认模式无未绑定变量报错"; fi
expect_ok "无策略模式任务可清理" env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" "$SILVAE_HOME/silvae" done NOPOLICY-1 --yes

# 单元名写错时 new 必须在动手前拒绝：不登记任务、不分配端口、不建任何检出（回归：曾留下没有检出对应的空登记）。
REG_BEFORE="$(cat "$WORKTREES/.tasks" "$WORKTREES/.ports" 2>/dev/null | cksum)"
expect_fail "new 拒绝不存在的单元" silvae_cmd new BADUNIT-1 svc/demo nosuch/repo
if grep -q 'nosuch/repo' "$TMP/last.out" && grep -q '不存在' "$TMP/last.out"; then pass "拒绝信息点名了不存在的单元"; else fail "拒绝信息没有点名不存在的单元: $(cat "$TMP/last.out")"; fi
if grep -qE '未绑定的变量|unbound variable' "$TMP/last.out"; then fail "拒绝路径上报未绑定变量"; else pass "拒绝路径无未绑定变量报错"; fi
REG_AFTER="$(cat "$WORKTREES/.tasks" "$WORKTREES/.ports" 2>/dev/null | cksum)"
[ "$REG_BEFORE" = "$REG_AFTER" ] || fail "被拒绝的 new 改动了任务登记或端口登记"
[ ! -e "$WORKTREES/BADUNIT-1" ] || fail "被拒绝的 new 仍创建了任务目录"
[ -z "$(ls "$WORKTREES/.locks" 2>/dev/null | grep BADUNIT)" ] || fail "被拒绝的 new 泄漏了任务锁"
git -C "$WORKER/svc/demo" rev-parse --verify -q refs/heads/BADUNIT-1 >/dev/null && fail "被拒绝的 new 仍创建了分支"
pass "被拒绝的 new 没有任何副作用（登记、端口、检出、分支、锁均未动）"
expect_fail "new --dry-run 也拒绝不存在的单元" silvae_cmd new BADUNIT-2 nosuch/repo --dry-run

# 硬边界①：客户基线登记为环境分支（test）时，策略解析直接拒绝。
cp "$POLICY" "$TMP/policy.before-envbase"
cat > "$POLICY" <<'EOF'
silvae_customers() { case "$1" in svc/demo) echo "acme";; *) echo "";; esac; }
silvae_delivery_policy() {
  case "$1:$2" in
    svc/demo:acme) echo "test|-|customer/acme-prod";;
    *) return 1;;
  esac
}
EOF
expect_fail "客户基线为环境分支时拒绝" silvae_cmd new --customer acme ENVBASE svc/demo
[ ! -e "$WORKTREES/ENVBASE" ] || fail "非法客户基线仍建检出"
cp "$TMP/policy.before-envbase" "$POLICY"

# SIGPIPE 不泄漏任务锁（写命令输出接 | true / | head 的日常用法）。
env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" bash -c 'source "'"$SILVAE_HOME"'/silvae.lib.sh"; silvae_acquire_lock PIPETEST-1; kill -PIPE $$' || true
if [ -d "$WORKTREES/.locks/PIPETEST-1" ]; then fail "SIGPIPE 泄漏任务锁"; else pass "SIGPIPE 触发清理不泄漏锁"; fi

# 登记篡改：追加伪造活动行 → 响亮告警 + 写层 fail closed（拒绝收尾）。
expect_ok "登记客户任务供篡改测试" silvae_cmd new --customer acme TAMPER-1 svc/demo
tp_fp="$(awk -F '\t' -v t="TAMPER-1" '$1==t {print $4; exit}' "$WORKTREES/.tasks")"
printf 'TAMPER-1\tcust-evil\t1\t%s\n' "$tp_fp" >> "$WORKTREES/.tasks"
st_out="$(silvae_cmd status 2>&1)"
if printf '%s' "$st_out" | grep -q "疑似篡改"; then pass "篡改检测告警可见"; else fail "篡改未告警: $st_out"; fi
if printf '%s' "$st_out" | grep -q "cust-evil"; then fail "伪造绑定仍被采信"; else pass "伪造绑定失效（以最早活动行为准）"; fi
expect_ok "篡改后仍按原绑定收尾" silvae_cmd done TAMPER-1 --yes

# init 注入防护：含 $/`/" 的路径值被拒绝（%q 转义 + 白名单双保险）。
IHOME3="$TMP/home3"
expect_fail "init 拒绝含注入特征的路径值" env HOME="$IHOME3" WORKER_DIR='$({ touch /tmp/silvae-pwn-check; })' WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" "$SILVAE_HOME/silvae" init
[ ! -e /tmp/silvae-pwn-check ] || fail "注入被执行（破防）"

# ── init 安装状态治理（以下用例都在隔离的 HOME 里运行，不触碰真实的 ~/.claude）──
RULE_SRC="$SILVAE_HOME/agent-rule.md"
INIT_ENV=(env WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY")

# init 在策略文件缺失时可自举（bootstrap 死锁回归断言）；缺失的策略路径不能写进配置，否则之后所有命令都会拒绝运行。
IHOME4="$TMP/home4"
expect_ok "init 在策略文件缺失时可自举" env HOME="$IHOME4" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$TMP/no-such-policy.sh" "$SILVAE_HOME/silvae" init
[ -f "$IHOME4/.config/silvae/config.sh" ] || fail "自举未生成配置"
if grep -q 'SILVAE_POLICY_FILE' "$IHOME4/.config/silvae/config.sh"; then fail "缺失的策略文件路径被写进了配置"; fi
expect_ok "自举后的配置不会让其他命令失败" env -u SILVAE_POLICY_FILE HOME="$IHOME4" "$SILVAE_HOME/silvae" units
# 配置手工指向缺失的策略文件时，体检必须报出来（常规命令会因此拒绝运行）。
printf 'SILVAE_POLICY_FILE=%q\n' "$TMP/no-such-policy.sh" >> "$IHOME4/.config/silvae/config.sh"
expect_fail "配置指向缺失的策略文件时常规命令拒绝运行" env -u SILVAE_POLICY_FILE HOME="$IHOME4" "$SILVAE_HOME/silvae" units
expect_fail "init --check 把缺失的客户策略文件记为缺失" env -u SILVAE_POLICY_FILE HOME="$IHOME4" "$SILVAE_HOME/silvae" init --check

# init 全新机器回归：不设任何 SILVAE_* 环境变量也必须生成配置并以 0 退出（配置命令组退出码回归）。
IHOME7="$TMP/home7"
expect_ok "init 全新环境不依赖任何 SILVAE_* 变量" env -u SILVAE_POLICY_FILE -u SILVAE_FULL_GROUPS -u SILVAE_USER_CONFIG HOME="$IHOME7" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" "$SILVAE_HOME/silvae" init
[ -f "$IHOME7/.config/silvae/config.sh" ] || fail "全新环境未生成配置"
if grep -q '^WORKER_DIR=' "$IHOME7/.config/silvae/config.sh"; then pass "全新环境的配置写入了 worker 目录"; else fail "全新环境的配置缺少 worker 目录"; fi
expect_ok "全新环境 init 之后命令可用" env -u SILVAE_POLICY_FILE -u SILVAE_USER_CONFIG HOME="$IHOME7" "$SILVAE_HOME/silvae" units

# 规则软链悬空：体检只报错、不改写；写入模式重写为指向仓库 agent-rule.md；不写穿链外文件。
if [ "$IS_WIN" = 0 ]; then
  IHOME5="$TMP/home5"; mkdir -p "$IHOME5/.claude/rules"
  ln -sfn /tmp/silvae-nonexistent-target "$IHOME5/.claude/rules/silvae.md"
  expect_fail "init --check 把悬空规则软链记为缺失" "${INIT_ENV[@]}" HOME="$IHOME5" "$SILVAE_HOME/silvae" init --check
  [ "$(readlink "$IHOME5/.claude/rules/silvae.md")" = "/tmp/silvae-nonexistent-target" ] || fail "--check 改写了悬空的规则软链"
  expect_ok "init 重写悬空规则软链" "${INIT_ENV[@]}" HOME="$IHOME5" "$SILVAE_HOME/silvae" init
  [ ! -e /tmp/silvae-nonexistent-target ] || fail "软链被写穿"
  [ "$(readlink "$IHOME5/.claude/rules/silvae.md")" = "$RULE_SRC" ] || fail "规则软链未指向仓库 agent-rule.md"
  [ -e "$IHOME5/.claude/rules/silvae.md" ] || fail "规则软链仍悬空"
fi

# 真实 EPIPE（自然写失败，非合成信号）：任务锁不泄漏。
env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" bash -c 'source "'"$SILVAE_HOME"'/silvae.lib.sh"; silvae_acquire_lock PIPETEST-2; echo line1; echo line2' | head -1 || true
if [ -d "$WORKTREES/.locks/PIPETEST-2" ]; then fail "真实 EPIPE 泄漏任务锁"; else pass "真实 EPIPE 触发清理不泄漏锁"; fi


# 整组检出：根仓工作树内嵌子单元检出 —— 清洁校验豁免嵌套检出；清理顺序子仓先、组根后。
git clone -q "$REMOTE" "$WORKER/gq"
git -C "$WORKER/gq" config user.name "silvae safety"; git -C "$WORKER/gq" config user.email "silvae-safety@example.invalid"
echo r > "$WORKER/gq/root.txt"; git -C "$WORKER/gq" add root.txt; git -C "$WORKER/gq" commit -q -m r
git -C "$WORKER/gq" push -q origin main
git clone -q "$REMOTE" "$WORKER/gq/sub"
git -C "$WORKER/gq/sub" config user.name "silvae safety"; git -C "$WORKER/gq/sub" config user.email "silvae-safety@example.invalid"
expect_ok "整组检出建任务（组根+子仓嵌套）" env SILVAE_FULL_GROUPS=gq SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" "$SILVAE_HOME/silvae" new GQ-1 gq/sub
[ -e "$WORKTREES/GQ-1/dev/gq/sub/.git" ] || fail "嵌套子单元检出不存在"
[ -e "$WORKTREES/GQ-1/dev/gq/.git" ] || fail "组根检出不存在"
expect_ok "整组任务 sync 豁免根仓内嵌检出" silvae_cmd sync GQ-1
expect_ok "整组任务一次 done（子仓先、组根后）" silvae_cmd done GQ-1 --yes
[ ! -d "$WORKTREES/GQ-1" ] || fail "整组任务目录未清理"
git -C "$WORKER/gq" rev-parse --verify -q refs/heads/GQ-1 >/dev/null && fail "组根自建分支未删除"
[ -f "$WORKER/gq/root.txt" ] || fail "worker 组根源文件被动过"

# 整组嵌套子单元目录被手工删除 → done 拒绝注销（不留孤儿登记）。
expect_ok "建整组任务供孤儿测试" env SILVAE_FULL_GROUPS=gq WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" "$SILVAE_HOME/silvae" new GQ-E gq/sub
rm -rf "$WORKTREES/GQ-E/dev/gq/sub"
expect_fail "嵌套子单元目录缺失时拒绝注销" silvae_cmd done GQ-E --yes
if awk -F '\t' -v t=GQ-E '$1==t && $6==1' "$WORKTREES/.branches" 2>/dev/null | grep -q "gq/sub"; then pass "登记未被孤儿化注销"; else fail "活动登记被孤儿化"; fi

# silvae init：HOME 隔离生成 + 幂等 + 规则零私有语境 + --check 只报告 + 各种安装状态的治理。
IHOME="$TMP/home"
expect_ok "init 生成全部产物" "${INIT_ENV[@]}" HOME="$IHOME" "$SILVAE_HOME/silvae" init
[ -f "$IHOME/.config/silvae/config.sh" ] || fail "init 未生成配置"
if [ "$IS_WIN" = 0 ]; then
  [ "$(readlink "$IHOME/.claude/rules/silvae.md")" = "$RULE_SRC" ] || fail "agent rules 软链未指向仓库 agent-rule.md"
  [ "$(readlink "$IHOME/.claude/skills/silvae")" = "$SILVAE_HOME" ] || fail "skill 软链未指向仓库目录"
  [ "$(readlink "$IHOME/.local/bin/silvae")" = "$SILVAE_HOME/silvae" ] || fail "命令软链未指向仓库入口脚本"
else
  [ -f "$IHOME/.claude/skills/silvae/SKILL.md" ] || fail "Windows 下 skill 未就位"
  [ -f "$IHOME/.local/bin/silvae" ] && grep -q '^# silvae wrapper' "$IHOME/.local/bin/silvae" || fail "Windows 下 wrapper 未就位"
  cmp -s "$IHOME/.claude/rules/silvae.md" "$RULE_SRC" || fail "Windows 下 agent rules 拷贝未就位"
fi
expect_ok "init --check 在健康安装上通过" "${INIT_ENV[@]}" HOME="$IHOME" "$SILVAE_HOME/silvae" init --check
out="$( "${INIT_ENV[@]}" HOME="$IHOME" "$SILVAE_HOME/silvae" init --check 2>&1 )" || fail "init --check 文本捕获失败"
case "$out" in *"不在 PATH"*) pass "init 提示 ~/.local/bin 不在 PATH";; *) fail "init 未提示 PATH";; esac

# 私有词表（可选）：~/.config/silvae/private-words（每行一个词，不入任何 git 仓）。
# 先做阳性对照（用一个规则里确实存在的词，必须命中）证明扫描机制有效，再扫真实的 agent-rule.md。
printf 'worktree\n' > "$TMP/pw-positive.txt"
if grep -qFf "$TMP/pw-positive.txt" "$RULE_SRC"; then pass "私有词扫描机制有效（阳性对照命中）"; else fail "私有词扫描机制失效（阳性对照未命中）"; fi
PW_FILE="$HOME/.config/silvae/private-words"
if [ -f "${PW_FILE}" ] && grep -qFf "${PW_FILE}" "$RULE_SRC"; then
  fail "agent-rule.md 含私有语境词（词表: ${PW_FILE}）"
else
  pass "agent-rule.md 零私有语境（配置了词表则已校验）"
fi

if grep -q '{{' "$RULE_SRC"; then fail "agent-rule.md 残留占位符"; else pass "agent-rule.md 零占位符（环境运行时查询）"; fi
RULE_SUM_BEFORE="$(cksum < "$RULE_SRC")"
expect_ok "init 重跑幂等（已就位的软链不动）" "${INIT_ENV[@]}" HOME="$IHOME" "$SILVAE_HOME/silvae" init
RULE_SUM_AFTER="$(cksum < "$RULE_SRC")"
[ "$RULE_SUM_BEFORE" = "$RULE_SUM_AFTER" ] || fail "init 重跑改写了仓库 agent-rule.md"
if [ "$IS_WIN" = 0 ]; then
  [ "$(readlink "$IHOME/.claude/rules/silvae.md")" = "$RULE_SRC" ] || fail "重跑改变了规则软链指向"
fi

# 同一个文件的另一种路径写法（经由指向仓库的软链目录）不能被误判为"指向他处"。
if [ "$IS_WIN" = 0 ]; then
  ln -sfn "$SILVAE_HOME" "$TMP/silvae-alias"
  ln -sfn "$TMP/silvae-alias/agent-rule.md" "$IHOME/.claude/rules/silvae.md"
  ln -sfn "$TMP/silvae-alias" "$IHOME/.claude/skills/silvae"
  out="$( "${INIT_ENV[@]}" HOME="$IHOME" "$SILVAE_HOME/silvae" init --check 2>&1 )" || fail "经由别名路径的软链在体检时不应报错: $out"
  case "$out" in *指向他处*) fail "同一文件的另一种路径写法被误报为指向他处: $out";; *) pass "软链比较按物理路径（别名路径不误报）";; esac
  ln -sfn "$SILVAE_HOME" "$IHOME/.claude/skills/silvae"
  ln -sfn "$RULE_SRC" "$IHOME/.claude/rules/silvae.md"
fi

# 规则软链指向别处：保持不动；指向目录：体检记为失败。
if [ "$IS_WIN" = 0 ]; then
  printf '# another rule\n' > "$TMP/other-rule.md"
  ln -sfn "$TMP/other-rule.md" "$IHOME/.claude/rules/silvae.md"
  expect_ok "init 对指向他处的规则软链保持不动" "${INIT_ENV[@]}" HOME="$IHOME" "$SILVAE_HOME/silvae" init
  [ "$(readlink "$IHOME/.claude/rules/silvae.md")" = "$TMP/other-rule.md" ] || fail "指向他处的规则软链被改写"
  ln -sfn "$TMP" "$IHOME/.claude/rules/silvae.md"
  expect_fail "init --check 把指向目录的规则软链记为失败" "${INIT_ENV[@]}" HOME="$IHOME" "$SILVAE_HOME/silvae" init --check
  ln -sfn "$RULE_SRC" "$IHOME/.claude/rules/silvae.md"
fi

# 普通文件规则（旧版渲染的拷贝或手工版本）：不覆盖、不改成软链，只提示迁移；体检把它记为缺失，但同样不改写。
IHOME6="$TMP/home6"; mkdir -p "$IHOME6/.claude/rules"
printf '# 手工规则\nUSER EDIT\n' > "$IHOME6/.claude/rules/silvae.md"
out="$( "${INIT_ENV[@]}" HOME="$IHOME6" "$SILVAE_HOME/silvae" init 2>&1 )" || fail "init 遇到普通文件规则时仍应完成: $out"
case "$out" in *不覆盖*) ;; *) fail "init 没有提示普通文件规则不会被覆盖: $out";; esac
if grep -q "USER EDIT" "$IHOME6/.claude/rules/silvae.md" && [ ! -L "$IHOME6/.claude/rules/silvae.md" ]; then pass "普通文件规则原样保留并得到迁移提示"; else fail "普通文件规则被覆盖或被改成软链"; fi
expect_fail "init --check 把普通文件规则记为缺失" "${INIT_ENV[@]}" HOME="$IHOME6" "$SILVAE_HOME/silvae" init --check
if grep -q "USER EDIT" "$IHOME6/.claude/rules/silvae.md" && [ ! -L "$IHOME6/.claude/rules/silvae.md" ]; then pass "--check 不改写普通文件规则"; else fail "--check 改写了普通文件规则"; fi

# 规则路径被目录占用：拒绝，且不往该目录里写任何东西。
IHOME8="$TMP/home8"; mkdir -p "$IHOME8/.claude/rules/silvae.md"
expect_fail "init 在规则路径被目录占用时拒绝" "${INIT_ENV[@]}" HOME="$IHOME8" "$SILVAE_HOME/silvae" init
[ ! -e "$IHOME8/.claude/rules/silvae.md/agent-rule.md" ] || fail "规则路径是目录时被写入了软链"
[ -d "$IHOME8/.claude/rules/silvae.md" ] || fail "init 动了占用规则路径的目录"

# 命令与 skill 软链悬空：体检记为缺失且不改写；写入模式真正重写。
if [ "$IS_WIN" = 0 ]; then
  IHOME9="$TMP/home9"; mkdir -p "$IHOME9/.local/bin" "$IHOME9/.claude/skills"
  ln -sfn /tmp/silvae-nonexistent-target "$IHOME9/.local/bin/silvae"
  ln -sfn /tmp/silvae-nonexistent-target "$IHOME9/.claude/skills/silvae"
  expect_fail "init --check 把悬空的命令与 skill 软链记为缺失" "${INIT_ENV[@]}" HOME="$IHOME9" "$SILVAE_HOME/silvae" init --check
  [ -L "$IHOME9/.local/bin/silvae" ] && [ ! -e "$IHOME9/.local/bin/silvae" ] || fail "--check 改写了悬空的命令软链"
  expect_ok "init 重写悬空的命令与 skill 软链" "${INIT_ENV[@]}" HOME="$IHOME9" "$SILVAE_HOME/silvae" init
  [ "$(readlink "$IHOME9/.local/bin/silvae")" = "$SILVAE_HOME/silvae" ] || fail "命令软链重写后未指向仓库入口脚本"
  [ "$(readlink "$IHOME9/.claude/skills/silvae")" = "$SILVAE_HOME" ] || fail "skill 软链重写后未指向仓库目录"
  [ ! -e /tmp/silvae-nonexistent-target ] || fail "悬空软链的目标被写穿"
fi

# 命令与 skill 是拷贝（普通文件、普通目录）：不能被报成"软链已就位"，也不能被改动。
IHOME12="$TMP/home12"; mkdir -p "$IHOME12/.local/bin" "$IHOME12/.claude/skills/silvae"
printf '#!/bin/sh\necho copy\n' > "$IHOME12/.local/bin/silvae"
printf '# copy\n' > "$IHOME12/.claude/skills/silvae/SKILL.md"
out="$( "${INIT_ENV[@]}" HOME="$IHOME12" "$SILVAE_HOME/silvae" init --check 2>&1 )" && fail "--check 对拷贝式的命令与 skill 应报缺失"
case "$out" in *软链已就位*) fail "拷贝式的命令或 skill 被报成软链已就位: $out";; *) pass "拷贝式的命令与 skill 不被报成软链已就位";; esac
[ -f "$IHOME12/.claude/skills/silvae/SKILL.md" ] && [ ! -L "$IHOME12/.claude/skills/silvae" ] || fail "--check 动了拷贝式的 skill 目录"
expect_ok "init 对拷贝式的命令与 skill 不做改动" "${INIT_ENV[@]}" HOME="$IHOME12" "$SILVAE_HOME/silvae" init
[ -f "$IHOME12/.local/bin/silvae" ] && [ ! -L "$IHOME12/.local/bin/silvae" ] || fail "init 把拷贝式的命令文件改成了软链"
[ -f "$IHOME12/.claude/skills/silvae/SKILL.md" ] && [ ! -L "$IHOME12/.claude/skills/silvae" ] || fail "init 把拷贝式的 skill 目录改成了软链"

# 仓库里的 agent-rule.md 为空：安装源不完整，拒绝安装。
# （复制工作区里的当前文件而不是 git clone：克隆得到的是已提交的旧版本，测不到正在修改的代码）
mkdir "$TMP/srclone"
cp "$SILVAE_HOME/silvae" "$SILVAE_HOME"/silvae*.sh "$SILVAE_HOME/agent-rule.md" "$TMP/srclone/"
: > "$TMP/srclone/agent-rule.md"
expect_fail "init 在 agent-rule.md 为空时拒绝安装" env HOME="$TMP/home13" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" "$TMP/srclone/silvae" init

out="$( "${INIT_ENV[@]}" HOME="$IHOME" "$SILVAE_HOME/silvae" init --foo 2>&1 )" && fail "init 应拒绝未知参数"
case "$out" in *"command not found"*) fail "未知参数的报错里出现 command not found: $out";; *) pass "init 拒绝未知参数（报错信息正常）";; esac

IHOME2="$TMP/home2"
expect_fail "init --check 缺配置时报缺失" env HOME="$IHOME2" "$SILVAE_HOME/silvae" init --check
[ ! -e "$IHOME2/.claude/rules/silvae.md" ] || fail "--check 不应写文件"
[ ! -e "$IHOME2/.local/bin/silvae" ] || fail "--check 不应建命令软链"
[ ! -e "$IHOME2/.claude/skills/silvae" ] || fail "--check 不应建 skill 软链"
[ ! -f "$IHOME2/.config/silvae/config.sh" ] || fail "--check 不应生成配置"
pass "--check 只报告不写入（规则、命令、skill 软链与配置均未写）"

# ── 多 Agent 安装：--agents codex,opencode + AGENTS.md 托管块幂等 ──
IHOME_AG="$TMP/home-agents"
AGENTS_ENV=(env HOME="$IHOME_AG" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY")
expect_ok "init --agents codex,opencode 安装成功" "${AGENTS_ENV[@]}" "$SILVAE_HOME/silvae" init --agents codex,opencode
[ "$(readlink "$IHOME_AG/.codex/skills/silvae")" = "$SILVAE_HOME" ] || fail "codex skill 软链未指向仓库目录"
[ "$(readlink "$IHOME_AG/.config/opencode/skills/silvae")" = "$SILVAE_HOME" ] || fail "opencode skill 软链未指向仓库目录"
[ -f "$IHOME_AG/.codex/AGENTS.md" ] || fail "codex AGENTS.md 未生成"
[ -f "$IHOME_AG/.config/opencode/AGENTS.md" ] || fail "opencode AGENTS.md 未生成"
grep -qF '<!-- silvae:begin' "$IHOME_AG/.codex/AGENTS.md" || fail "codex AGENTS.md 缺托管块"
grep -qF '<!-- silvae:begin' "$IHOME_AG/.config/opencode/AGENTS.md" || fail "opencode AGENTS.md 缺托管块"
grep -q 'worktree' "$IHOME_AG/.codex/AGENTS.md" || fail "codex AGENTS.md 托管块没有 agent-rule 内容"
expect_ok "多 agent 安装 --check 通过" "${AGENTS_ENV[@]}" "$SILVAE_HOME/silvae" init --check --agents codex,opencode
AGENTS_MD_BEFORE="$(cksum < "$IHOME_AG/.codex/AGENTS.md")"
expect_ok "多 agent 安装重跑幂等" "${AGENTS_ENV[@]}" "$SILVAE_HOME/silvae" init --agents codex,opencode
AGENTS_MD_AFTER="$(cksum < "$IHOME_AG/.codex/AGENTS.md")"
[ "$AGENTS_MD_BEFORE" = "$AGENTS_MD_AFTER" ] || fail "init 重跑改写了 AGENTS.md（应幂等）"

# AGENTS.md 已有用户内容时：托管块追加，不覆盖用户内容
IHOME_AG2="$TMP/home-agents2"
mkdir -p "$IHOME_AG2/.codex/skills" "$IHOME_AG2/.config/opencode/skills"
printf '# my custom agents rules\n' > "$IHOME_AG2/.codex/AGENTS.md"
AGENTS_ENV2=(env HOME="$IHOME_AG2" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY")
expect_ok "已有 AGENTS.md 可追加托管块" "${AGENTS_ENV2[@]}" "$SILVAE_HOME/silvae" init --agents codex,opencode
grep -q 'my custom agents rules' "$IHOME_AG2/.codex/AGENTS.md" || fail "已有 AGENTS.md 用户内容被覆盖"
grep -qF '<!-- silvae:begin' "$IHOME_AG2/.codex/AGENTS.md" || fail "已有 AGENTS.md 未追加托管块"

# init 未知 agent 被拒绝
out="$( "${AGENTS_ENV[@]}" "$SILVAE_HOME/silvae" init --agents zcode 2>&1 )" && fail "未知 agent 应被拒绝"
case "$out" in *未知\ agent*) pass "init 拒绝未知 agent";; *) fail "未知 agent 报错缺失: $out";; esac

# 子命令 --help：每个都返回 0 且输出"用法"
for _sc in new mrg sync preflight backfill resync adopt done unlock re-pin; do
  _help_out="$(env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" "$SILVAE_HOME/silvae" "$_sc" --help 2>&1)"
  if [ $? -eq 0 ] && printf '%s' "$_help_out" | grep -q '用法: silvae'; then
    pass "$_sc --help 有用法出口"
  else
    fail "$_sc --help 缺用法出口: $_help_out"
  fi
done

# ── Windows(Git Bash) 安装模式：wrapper + 目录链接 + 规则托管拷贝（非 Windows 上用 SILVAE_WINDOWS=1 模拟）──
IHOME_W="$TMP/home-win"
WIN_ENV=(env HOME="$IHOME_W" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" SILVAE_WINDOWS=1)
expect_ok "Windows 模式 init 生成安装件" "${WIN_ENV[@]}" "$SILVAE_HOME/silvae" init
[ -f "$IHOME_W/.local/bin/silvae" ] && grep -q '^# silvae wrapper' "$IHOME_W/.local/bin/silvae" || fail "Windows 模式未生成 wrapper"
grep -q "$SILVAE_HOME/silvae" "$IHOME_W/.local/bin/silvae" || fail "Windows 模式 wrapper 未指向仓库入口"
[ -f "$IHOME_W/.claude/skills/silvae/SKILL.md" ] || fail "Windows 模式未安装 skill"
cmp -s "$IHOME_W/.claude/rules/silvae.md" "$SILVAE_HOME/agent-rule.md" || fail "Windows 模式规则未拷贝"
expect_ok "Windows 模式 init --check 通过" "${WIN_ENV[@]}" "$SILVAE_HOME/silvae" init --check
out="$( "${WIN_ENV[@]}" "$SILVAE_HOME/silvae" init --check 2>&1 )" || fail "Windows 模式 init --check 复跑失败"
case "$out" in *"Windows + Git Bash"*) pass "Windows 模式 init 识别运行环境";; *) fail "Windows 模式 init 未识别运行环境";; esac
case "$out" in *core.autocrlf*) pass "Windows 模式 init 提示 core.autocrlf";; *) fail "Windows 模式 init 未提示 core.autocrlf";; esac
expect_ok "Windows 模式 init 重跑幂等" "${WIN_ENV[@]}" "$SILVAE_HOME/silvae" init
printf '\n# local edit\n' >> "$IHOME_W/.claude/rules/silvae.md"
expect_fail "Windows 模式改过的规则拷贝 --check 报缺失" "${WIN_ENV[@]}" "$SILVAE_HOME/silvae" init --check
expect_ok "Windows 模式不覆盖改过的规则拷贝" "${WIN_ENV[@]}" "$SILVAE_HOME/silvae" init
grep -q 'local edit' "$IHOME_W/.claude/rules/silvae.md" || fail "Windows 模式覆盖了手工改过的规则"
expect_ok "Windows 模式建任务（工具目录链接）" env SILVAE_WINDOWS=1 SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" "$SILVAE_HOME/silvae" new WINLOCAL-1 svc/demo
if [ -e "$WORKER/svc/demo/.claude" ] || [ -L "$WORKER/svc/demo/.claude" ]; then
  [ -e "$WORKTREES/WINLOCAL-1/dev/svc/demo/.claude" ] || fail "Windows 模式工具目录链接未生效"
fi
expect_ok "Windows 模式任务清理" env SILVAE_WINDOWS=1 SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" "$SILVAE_HOME/silvae" done WINLOCAL-1 --yes

# ── mrg --branch / --pick：MR 合并分支持久化在任务沙盘目录内并登记 ──
BR_TASK="PUB-301-合并分支"
expect_ok "建 MR 合并分支测试任务" silvae_cmd new "$BR_TASK" svc/demo
BR_DEV="$WORKTREES/$BR_TASK/dev/svc/demo"
printf 'mb feature\n' > "$BR_DEV/mb.txt"
git -C "$BR_DEV" add mb.txt
git -C "$BR_DEV" commit -q -m "mb feature"
MB_SHA="$(git -C "$BR_DEV" rev-parse HEAD)"
expect_fail "mrg --pick 非完整 SHA 被拒绝" silvae_cmd mrg "$BR_TASK" test --branch "${BR_TASK}_to_test" --pick abc
BR_MRG="$WORKTREES/$BR_TASK/mrg-test/svc/demo"
expect_ok "mrg --branch 建合并分支（test 目标不要求例外参数）" silvae_cmd mrg "$BR_TASK" test --branch "${BR_TASK}_to_test"
[ -d "$BR_MRG" ] || fail "mrg --branch 未创建沙盘目录"
assert_eq "mrg --branch 分支名" "${BR_TASK}_to_test" "$(git -C "$BR_MRG" symbolic-ref --short HEAD)"
grep -q "${BR_TASK}_to_test" "$WORKTREES/.branches" || fail "mrg --branch 分支未登记到 .branches"
git -C "$BR_MRG" commit -q -m "merge test into mrg branch"
expect_ok "mrg --branch 重跑认登记分支" silvae_cmd mrg "$BR_TASK" test --branch "${BR_TASK}_to_test"
expect_ok "mrg --branch 任务可清理" silvae_cmd done "$BR_TASK" --yes

# --pick：只 cherry-pick 并暂存（不合并整个 dev HEAD、不自动提交）；非法候选被拒。
PK_TASK="PUB-302-cherry-pick"
expect_ok "建 cherry-pick 合并分支测试任务" silvae_cmd new "$PK_TASK" svc/context
PK_DEV="$WORKTREES/$PK_TASK/dev/svc/context"
printf 'pk feature\n' > "$PK_DEV/pk.txt"
git -C "$PK_DEV" add pk.txt
git -C "$PK_DEV" commit -q -m "pk feature"
PK_SHA="$(git -C "$PK_DEV" rev-parse HEAD)"
PK_BASE="$(git -C "$WORKER/svc/context" merge-base origin/main origin/test)"
# 歧义短 SHA：报错必须列出候选（回归：--quiet + 2>/dev/null 把 git 的候选提示吞掉）。
ambig_raw="$(perl -MDigest::SHA=sha1_hex -e '
  my %seen;
  for my $i (0..200000) {
    my $d = "silvae-ambig-$i";
    my $h = sha1_hex("blob " . length($d) . "\0" . $d);
    my $p = substr($h, 0, 4);
    if (exists $seen{$p} && $seen{$p}->[0] ne $h) {
      print "$p\n$seen{$p}->[1]\n$d\n"; last;
    }
    $seen{$p} = [$h, $d];
  }')"
ambig_prefix="$(printf '%s\n' "$ambig_raw" | sed -n '1p')"
[ -n "$ambig_prefix" ] || fail "无法构造歧义短 SHA 测试样本"
printf '%s' "$(printf '%s\n' "$ambig_raw" | sed -n '2p')" | git -C "$WORKER/svc/context" hash-object -w --stdin >/dev/null
printf '%s' "$(printf '%s\n' "$ambig_raw" | sed -n '3p')" | git -C "$WORKER/svc/context" hash-object -w --stdin >/dev/null
ambig_out="$(env SILVAE_USER_CONFIG="$TMP/tests-no-user-config.sh" WORKER_DIR="$WORKER" WORKTREE_DIR="$WORKTREES" SILVAE_POLICY_FILE="$POLICY" bash -c 'source "'"$SILVAE_HOME"'/silvae.lib.sh"; silvae_resolve_pick_sha "$1" "$2" >/dev/null || printf "%s\n" "$SILVAE_RESOLVE_SHA_ERR"' _ "$WORKER/svc/context" "$ambig_prefix")"
case "$ambig_out" in
  *有歧义*候选*"$ambig_prefix"*"$ambig_prefix"*) pass "歧义短 SHA 报错并列出候选";;
  *) fail "歧义短 SHA 未列出候选: $ambig_out";;
esac
expect_fail "mrg --pick 已在目标历史里的提交被拒" silvae_cmd mrg "$PK_TASK" test --branch "${PK_TASK}_to_test" --pick "$PK_BASE"
PK_MRG="$WORKTREES/$PK_TASK/mrg-test/svc/context"
PK_SHORT="$(printf '%s' "$PK_SHA" | cut -c1-9)"
expect_ok "mrg --pick 短 SHA 自动展开并 cherry-pick" silvae_cmd mrg "$PK_TASK" test --branch "${PK_TASK}_to_test" --pick "$PK_SHORT"
[ -f "$PK_MRG/pk.txt" ] || fail "mrg --pick 未应用候选提交"
git -C "$PK_MRG" rev-parse -q --verify MERGE_HEAD >/dev/null 2>&1 && fail "cherry-pick 模式不应处于 merge 状态" || true
git -C "$PK_MRG" diff --cached --quiet -- pk.txt && fail "mrg --pick 改动未暂存" || true
assert_eq "mrg --pick 不自动提交" "$(git -C "$WORKER/svc/context" rev-parse refs/remotes/origin/test)" "$(git -C "$PK_MRG" rev-parse HEAD)"
git -C "$PK_MRG" commit -q -m "pk cherry-pick"
expect_ok "cherry-pick 合并分支任务可清理" silvae_cmd done "$PK_TASK" --yes

# ── resync：主基线 → 测试类分支整体回灌（工作区仍在 WORKTREE_DIR/<任务>/mrg-<目标>/ 内）──
expect_fail "resync 拒绝 main 作为回灌目标" silvae_cmd resync main svc/demo
expect_fail "resync 拒绝不存在的单元" silvae_cmd resync test nosuch/repo
RS_REMOTE="$TMP/remotes/rs.git"
RS_SEED="$TMP/rs-seed"
git init --bare -q "$RS_REMOTE"
git init -q "$RS_SEED"
git -C "$RS_SEED" checkout -q -b main
git -C "$RS_SEED" config user.name "silvae safety"; git -C "$RS_SEED" config user.email "silvae-safety@example.invalid"
printf 'rs base\n' > "$RS_SEED/a.txt"
git -C "$RS_SEED" add a.txt
git -C "$RS_SEED" commit -q -m "rs base"
git -C "$RS_SEED" remote add origin "$RS_REMOTE"
git -C "$RS_SEED" push -q -u origin main
git -C "$RS_SEED" branch test main
git -C "$RS_SEED" push -q origin test
git -C "$RS_REMOTE" symbolic-ref HEAD refs/heads/main
git -C "$RS_SEED" switch -q main
printf 'rs main ahead\n' > "$RS_SEED/a.txt"
git -C "$RS_SEED" commit -q -am "rs main ahead"
git -C "$RS_SEED" push -q origin main
git clone -q "$RS_REMOTE" "$WORKER/svc/rs"
git -C "$WORKER/svc/rs" config user.name "silvae safety"; git -C "$WORKER/svc/rs" config user.email "silvae-safety@example.invalid"
RS_DATE="$(date +%Y%m%d)"
RS_TASK="resync-test-$RS_DATE"
RS_DIR="$WORKTREES/$RS_TASK/mrg-test/svc/rs"
expect_ok "resync 建回灌工作区（main 领先 test）" silvae_cmd resync test svc/rs
[ -d "$RS_DIR" ] || fail "resync 未在 WORKTREE_DIR 下创建回灌工作区"
assert_eq "resync 回灌分支名" "sync/main-to-test-$RS_DATE" "$(git -C "$RS_DIR" symbolic-ref --short HEAD)"
[ "$(git -C "$RS_DIR" rev-list --count "origin/test..HEAD")" -gt 0 ] || fail "回灌分支未包含主基线提交"
grep -q "sync/main-to-test-$RS_DATE" "$WORKTREES/.branches" || fail "回灌分支未登记到 .branches"
expect_ok "resync 回灌任务可清理" silvae_cmd done "$RS_TASK" --yes
[ ! -d "$WORKTREES/$RS_TASK" ] || fail "resync 任务目录未清理"

# 主基线已在测试分支历史里 → 跳过（不建工作区）。
RS2_REMOTE="$TMP/remotes/rs2.git"
RS2_SEED="$TMP/rs2-seed"
git init --bare -q "$RS2_REMOTE"
git init -q "$RS2_SEED"
git -C "$RS2_SEED" checkout -q -b main
git -C "$RS2_SEED" config user.name "silvae safety"; git -C "$RS2_SEED" config user.email "silvae-safety@example.invalid"
printf 'rs2\n' > "$RS2_SEED/a.txt"
git -C "$RS2_SEED" add a.txt
git -C "$RS2_SEED" commit -q -m "rs2 base"
git -C "$RS2_SEED" remote add origin "$RS2_REMOTE"
git -C "$RS2_SEED" push -q -u origin main
git -C "$RS2_SEED" branch test main
git -C "$RS2_SEED" push -q origin test
git -C "$RS2_REMOTE" symbolic-ref HEAD refs/heads/main
git clone -q "$RS2_REMOTE" "$WORKER/svc/rs2"
git -C "$WORKER/svc/rs2" config user.name "silvae safety"; git -C "$WORKER/svc/rs2" config user.email "silvae-safety@example.invalid"
expect_ok "resync 对已在测试分支里的主基线跳过" silvae_cmd resync test svc/rs2
[ ! -d "$WORKTREES/$RS_TASK/mrg-test/svc/rs2" ] || fail "无需回灌仍创建了工作区"

# main/test 同文件冲突：回灌沙盘保留冲突现场、非零退出。
git -C "$RS_SEED" switch -q test
printf 'rs test side\n' > "$RS_SEED/a.txt"
git -C "$RS_SEED" commit -q -am "rs test side"
git -C "$RS_SEED" push -q origin test
git clone -q "$RS_REMOTE" "$WORKER/svc/rs3"
git -C "$WORKER/svc/rs3" config user.name "silvae safety"; git -C "$WORKER/svc/rs3" config user.email "silvae-safety@example.invalid"
expect_fail "resync 冲突时非零退出并保留沙盘" silvae_cmd resync test svc/rs3
RS3_DIR="$WORKTREES/$RS_TASK/mrg-test/svc/rs3"
[ -d "$RS3_DIR" ] || fail "resync 冲突后未保留沙盘"
printf 'rs resolved\n' > "$RS3_DIR/a.txt"
git -C "$RS3_DIR" add a.txt
git -C "$RS3_DIR" commit -q -m "resolve resync conflict"
expect_ok "resync 冲突沙盘解完可清理" silvae_cmd done "$RS_TASK" --yes

# ── 体系外 worktree：status 列出、done 告警（只告警不删）──
git -C "$WORKER/svc/demo" worktree add -q --detach "$TMP/stray-wt" HEAD
out="$(silvae_cmd status 2>&1)"
case "$out" in *"$TMP/stray-wt"*) pass "status 列出体系外 worktree";; *) fail "status 未列出体系外 worktree";; esac
STRAY_TASK="STRAY-1"
expect_ok "建体系外告警测试任务" silvae_cmd new "$STRAY_TASK" svc/demo
silvae_cmd done "$STRAY_TASK" --yes > "$TMP/last.out" 2>&1 || fail "体系外告警任务清理失败"
if grep -q "$TMP/stray-wt" "$TMP/last.out"; then pass "done 告警体系外 worktree"; else fail "done 未告警体系外 worktree"; fi
[ -d "$TMP/stray-wt" ] || fail "done 不应删除体系外 worktree"
git -C "$WORKER/svc/demo" worktree remove "$TMP/stray-wt"

# bash 5.3 解析防护：$var 后紧跟多字节字符会被并进变量名（set -u 下 fatal）——全部 shell 文件扫描必须为 0。
# 先用阳性对照确认扫描本身能命中（样本用拼接方式生成，避免测试文件自己被这条规则命中），再扫全部文件，含测试自身。
lint_scan() { perl -ne 'print "x\n" if /\$[A-Za-z_][A-Za-z0-9_]*(?=[^\x00-\x7F])/' "$@"; }
printf 'x="$ta%s"\n' 'sk中文' > "$TMP/lint-positive.sh"
if [ "$(lint_scan "$TMP/lint-positive.sh" | wc -l | tr -d ' ')" -ge 1 ]; then pass "bash 5.3 lint 扫描机制有效（阳性对照命中）"; else fail "bash 5.3 lint 扫描机制失效（阳性对照未命中）"; fi
lint_bad="$(lint_scan "$SILVAE_HOME/silvae" "$SILVAE_HOME/silvae.lib.sh" "$SILVAE_HOME/silvae.config.sh" "$SILVAE_HOME"/silvae-*.sh "$SILVAE_HOME/examples/config.sh" "$SILVAE_HOME/tests/safety.sh" 2>/dev/null | wc -l | tr -d ' ')"
if [ "$lint_bad" = 0 ]; then pass "bash 5.3 变量名解析防护（全部 shell 文件无裸变量拼接多字节）"; else fail "存在裸变量紧跟多字节字符 $lint_bad 处（应加花括号）"; fi

printf '\nPASS: %d 项安全断言全部通过（合成仓）\n' "$PASS"
