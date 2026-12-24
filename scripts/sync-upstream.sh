#!/bin/sh
# Sync with upstream jhao941/Vitro and check for untranslated Chinese UI strings.
set -e
cd "$(dirname "$0")/.."

if ! git remote get-url upstream >/dev/null 2>&1; then
  git remote add upstream https://github.com/jhao941/Vitro.git
fi

echo "==> 正在拉取上游 jhao941/Vitro ..."
git fetch upstream main --tags

BEHIND=$(git rev-list --count HEAD..upstream/main)
if [ "$BEHIND" = "0" ]; then
  echo "✅ 当前已与上游 main 保持同步。"
else
  echo "==> 上游领先 $BEHIND 个提交，正在合并 upstream/main ..."
  git merge upstream/main
fi

echo "==> 校验 Localizable.strings 语法 ..."
if command -v plutil >/dev/null 2>&1; then
  plutil -lint Resources/zh-Hans.lproj/Localizable.strings
fi

echo "==> 检查新增未翻译文案 ..."
python3 scripts/check-l10n.py
