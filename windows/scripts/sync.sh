#!/bin/zsh
# 把 Mac 版的界面和资源同步过来（界面两边共用同一份 index.html）
set -e
ROOT="${0:A:h}/.."
SRC="${1:-$ROOT/../.动画快审源码}"
mkdir -p "$ROOT/app/licenses"
rm -f "$ROOT/app/动画快审导入.lua"   # 改名前的旧脚本
cp "$SRC/index.html" "$SRC/vk-presets.js" "$SRC/速剪坊导入.lua" "$ROOT/app/"
cp "$SRC"/fonts/*.ttf "$ROOT/app/"
rm -rf "$ROOT/app/licenses"; cp -R "$SRC/fonts/licenses/" "$ROOT/app/licenses/"
echo "已同步：$SRC → app/"
