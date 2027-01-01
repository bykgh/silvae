#!/usr/bin/env bash
# silvae 客户交付策略 —— 内置 no-op：默认不启用任何客户流程。
# 启用方式：在你的用户配置（~/.config/silvae/config.sh）里设置
#   SILVAE_POLICY_FILE="${SILVAE_POLICY_FILE:-$HOME/.config/silvae/policies.sh}"
# 指向你自己的私有策略文件（不要提交进任何公开仓库）。
#
# 策略文件必须定义两个函数：
#   silvae_customers <单元>
#       输出该单元登记的客户（空格分隔），无客户输出空串
#   silvae_delivery_policy <单元> <客户>
#       输出 "<开发基线>|<测试目标>|<生产交付目标>"；测试目标写 - 表示不走测试沙盘
#       物理分支名不含 origin/ 前缀；该组合未登记时返回非零
# 策略文件改动后，既有任务会被指纹校验拦下（防策略漂移），属预期行为。
#
# 示例（仅注释，不启用）：
# silvae_customers() {
#   case "$1" in
#     silvae/app) echo "acme";;
#     *) echo "";;
#   esac
# }
# silvae_delivery_policy() {
#   case "$1:$2" in
#     silvae/app:acme) echo "customer/acme-prod|customer/acme-test|customer/acme-prod";;
#     *) return 1;;
#   esac
# }

silvae_customers() { echo ""; }
silvae_delivery_policy() { return 1; }
