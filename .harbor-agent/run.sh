#!/usr/bin/env bash
# 用法：run.sh            从下一个未完成任务开始，直到人工关卡或失败
#       run.sh approve G1  通过关卡
#       run.sh status      查看进度
set -uo pipefail

SOURCE_BRANCH="${SOURCE_BRANCH:-feature/epub-opds}"
WORK_BRANCH="${WORK_BRANCH:-ai/refactor}"
MAX_TRIES="${MAX_TRIES:-3}"

die(){ echo "✗ $*" >&2; exit 1; }
is_done(){ [ -n "$(git log "$WORK_BRANCH" --format=%h --grep="^$1\$" 2>/dev/null)" ]; }

run_agent(){ # stdin: prompt
  if [ -n "${AGENT_CMD:-}" ]; then
    bash -c "$AGENT_CMD"
  else
    claude -p --permission-mode acceptEdits \
      --allowedTools "Read" "Edit" "Write" "Grep" "Glob" "Bash" \
      --disallowedTools "Bash(git push *)" "Bash(git tag *)" "Bash(gh *)"
  fi
}

main(){
  cd "$(git rev-parse --show-toplevel)" || die "不在仓库内"
  [ -z "$(git status --porcelain)" ] || die "工作区不干净，请先提交或处理改动"
  if ! git rev-parse -q --verify "$WORK_BRANCH" >/dev/null; then
    git branch "$WORK_BRANCH" "$SOURCE_BRANCH" || die "无法从 $SOURCE_BRANCH 建分支"
  fi
  git checkout -q "$WORK_BRANCH" || die "无法切换到 $WORK_BRANCH"
  # 仓库没有 .gitignore，避免把 Xcode 本地文件提交进去
  ex=$(git rev-parse --git-path info/exclude); mkdir -p "$(dirname "$ex")"
  for p in "xcuserdata/" "build/" "DerivedData/" ".DS_Store"; do
    grep -qxF "$p" "$ex" 2>/dev/null || echo "$p" >> "$ex"
  done

  case "${1:-run}" in
    approve)
      [ -n "${2:-}" ] || die "缺少关卡编号"
      git commit -q --allow-empty -m "approve $2" -m "Harbor-Gate: $2" && echo "✓ 已通过 $2"; return ;;
    status)
      while read -r a b c; do
        case "$a" in
          "") ;;
          GATE) is_done "Harbor-Gate: $b" && s="✓" || s="·"; echo "$s 关卡 $b $c" ;;
          *) is_done "Harbor-Task: $a" && s="✓" || s="·"; echo "$s 任务 $a" ;;
        esac
      done < .harbor-agent/plan.txt; return ;;
    run) ;;
    *) die "未知命令 $1" ;;
  esac

  # 使用启动时的脚本副本，任务中对脚本的改动不会生效
  safe=$(mktemp -d); cp .harbor-agent/guard.sh .harbor-agent/verify.sh .harbor-agent/plan.txt "$safe/"

  while read -r id a b <&3; do
    [ -n "$id" ] || continue
    if [ "$id" = GATE ]; then
      is_done "Harbor-Gate: $a" && continue
      echo "■ 人工关卡 $a：$b"; echo "  完成后执行: bash .harbor-agent/run.sh approve $a"; exit 0
    fi
    is_done "Harbor-Task: $id" && continue

    echo "▶ 任务 $id"
    git checkout -q -B "ai/task-$id" "$WORK_BRANCH" || die "建任务分支失败"
    base=$(git rev-parse HEAD); tags=$(git tag); log="$safe/$id.log"; : > "$log"; ok=0
    for try in $(seq 1 "$MAX_TRIES"); do
      echo "  第 $try 次"
      {
        cat .harbor-agent/RULES.md; echo; cat ".harbor-agent/tasks/$id.md"
        if [ -s "$log" ]; then
          echo; echo "## 上一次验收失败，修复以下问题（当前改动仍在工作区）"; tail -120 "$log"
        fi
      } | run_agent > "$safe/$id.agent.log" 2>&1 || { cp "$safe/$id.agent.log" "$log"; continue; }

      [ "$(git tag)" = "$tags" ] || die "任务期间出现了新 tag，请人工检查"
      report=".harbor-agent/reports/$id.md"
      [ -f "$report" ] || { echo "缺少报告 $report" > "$log"; continue; }
      head -1 "$report" | grep -q '^BLOCKED' && die "任务 $id 被阻塞: $(head -1 "$report")"
      bash "$safe/guard.sh" "$base" > "$log" 2>&1 || { cat "$log"; die "任务 $id 越界，改动保留在 ai/task-$id 供检查"; }
      if bash "$safe/verify.sh" > "$log" 2>&1; then ok=1; break; fi
      echo "  验收失败"
    done
    [ $ok = 1 ] || die "任务 $id 连续失败，日志: $log"

    git reset -q --soft "$base"   # 合并掉中间提交
    git add -A
    git commit -q -m "task $id" || die "任务 $id 没有任何改动"
    git checkout -q "$WORK_BRANCH"
    git merge -q --no-ff "ai/task-$id" -m "merge task $id" -m "Harbor-Task: $id" || die "合并失败"
    echo "✓ 任务 $id"
  done 3< "$safe/plan.txt"
  echo "全部完成。请审阅 $WORK_BRANCH 后自行合并到 $SOURCE_BRANCH。"
}
main "$@"
