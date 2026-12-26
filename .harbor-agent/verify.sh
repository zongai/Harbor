#!/usr/bin/env bash
# 验收。有 Xcode 时本地构建/测试；否则推送当前任务分支，由 GitHub Actions 验证。
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"

if command -v xcodebuild >/dev/null 2>&1; then
  if grep -q 'HarborTests' Harbor.xcodeproj/project.pbxproj; then
    sim=$(xcrun simctl list devices available -j | python3 -c '
import json,sys,re
for rt,devs in sorted(json.load(sys.stdin)["devices"].items(), reverse=True):
    m=re.search(r"iOS-(\d+)",rt)
    if m and int(m.group(1))>=18:
        for d in devs:
            if d["name"].startswith("iPhone"):
                print(d["udid"]); sys.exit()
sys.exit("没有 iOS 18+ 的 iPhone 模拟器")')
    xcodebuild test -project Harbor.xcodeproj -scheme Harbor \
      -destination "id=$sim" -derivedDataPath "${TMPDIR:-/tmp}/harbor-agent-build" CODE_SIGNING_ALLOWED=NO -quiet
  else
    xcodebuild build -project Harbor.xcodeproj -scheme Harbor \
      -destination 'generic/platform=iOS Simulator' -derivedDataPath "${TMPDIR:-/tmp}/harbor-agent-build" CODE_SIGNING_ALLOWED=NO -quiet
  fi
  exit 0
fi

command -v gh >/dev/null 2>&1 || { echo "需要 Xcode，或已登录的 gh CLI"; exit 1; }
branch=$(git branch --show-current)
case "$branch" in
  ai/*|feature/harbor-refactor) ;;
  *) echo "远程验证只允许在 ai/* 或 feature/harbor-refactor 分支（当前: $branch）"; exit 1 ;;
esac
git add -A
git diff --cached --quiet || git commit -qm "wip: verify"
git push -qf origin "HEAD:$branch"
sha=$(git rev-parse HEAD); id=""
for _ in $(seq 1 30); do
  id=$(gh run list --workflow verify.yml --commit "$sha" --json databaseId -q '.[0].databaseId' 2>/dev/null || true)
  [ -n "$id" ] && break
  sleep 10
done
[ -n "$id" ] || { echo "未找到 Actions 运行记录（检查 Actions 是否启用）"; exit 1; }
gh run watch "$id" --exit-status >/dev/null || { gh run view "$id" --log-failed | tail -150; exit 1; }
