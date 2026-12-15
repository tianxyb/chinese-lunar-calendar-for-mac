#!/bin/bash
# 在有图形界面的 macOS 27+ 上验证日历内容、程序性 NSMenu 跟踪和辅助窗口。
# --native-events：额外验证真实菜单栏中心/边缘及快速点击，需要已授予系统鼠标注入权限。
set -euo pipefail
cd "$(dirname "$0")/.."
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
swiftc -parse-as-library -emit-object -emit-module -whole-module-optimization \
    -module-name LunarCore -emit-module-path "$WORK/LunarCore.swiftmodule" \
    Sources/LunarCore/*.swift -o "$WORK/LunarCore.o"
sources=()
for source in Sources/WanNianLi/*.swift; do
    case "$source" in */main.swift|*/Snapshot.swift) ;; *) sources+=("$source");; esac
done
swiftc -parse-as-library -D DEBUG -I "$WORK" "${sources[@]}" Tests/WindowRegressionTests.swift \
    "$WORK/LunarCore.o" -o "$WORK/window-regressions"
"$WORK/window-regressions" "$@"
