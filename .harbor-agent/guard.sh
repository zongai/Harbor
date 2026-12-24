#!/usr/bin/env bash
# 越界检查：guard.sh <base-commit>
set -uo pipefail
base="$1"; fail=0
bad(){ echo "GUARD: $*"; fail=1; }
changed=$( { git diff --name-only --no-renames "$base"; git ls-files --others --exclude-standard; } | sort -u )
while IFS= read -r f; do
  case "$f" in
    "") ;;
    sidestore-apps.json|CHANGELOG.md|README.md|.github/*) bad "禁止修改 $f" ;;
    .harbor-agent/reports/*) ;;
    .harbor-agent/*) bad "禁止修改调度文件 $f" ;;
  esac
done <<< "$changed"
if git diff "$base" -- Harbor.xcodeproj/project.pbxproj | grep -E '^-.*(MARKETING_VERSION|CURRENT_PROJECT_VERSION) =' >/dev/null; then
  bad "版本号被改动"
fi
deleted=$(git diff --name-only --no-renames --diff-filter=D "$base" -- HarborTests)
[ -n "$deleted" ] && bad "删除了测试文件: $deleted"
exit $fail
