# Harbor AI Agent 任务包

## 准备
1. 用一个**单独的克隆**运行（Agent 拥有 shell 权限，不要放在存有密钥的目录）。
2. 环境二选一：
   - Mac + Xcode 16 以上 + iOS 18 以上模拟器；
   - 无 Mac：安装并登录 gh CLI，仓库启用 Actions（会消耗 macOS 分钟数）。
3. 默认使用 Claude Code（claude 命令）。换其他工具：设置 AGENT_CMD 为它的非交互命令，需从 stdin 读提示词并能改文件。
4. 把本包解压到仓库根目录，提交到 feature/epub-opds 并推送：
   git add .harbor-agent .github/workflows/verify.yml && git commit -m "chore: add agent kit"

## 运行
    bash .harbor-agent/run.sh            # 连续执行到下一个人工关卡
    bash .harbor-agent/run.sh status
    bash .harbor-agent/run.sh approve G1

建议第一次只看任务 00、01 的结果（在 plan.txt 的 01 后临时加一行 `GATE G0 检查测试基线`）。

## 机制
每个任务：从 ai/refactor 切出 ai/task-NN → Agent 执行 → 越界检查 → 构建/测试 → 通过才合并。
失败时带日志重试，最多 3 次。进度记录在提交信息里，中断后可直接重跑。
失败或中断后工作区可能留有改动：检查后用 git reset --hard && git clean -fd 丢弃（仅在单独克隆里这样做），再重跑。
脚本不会打 tag、发版或改 SideStore。合并回 feature/epub-opds 由你决定。
