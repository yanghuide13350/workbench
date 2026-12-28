#!/bin/zsh
# 不依赖 Xcode / SwiftPM：直接用 swiftc 编译，打包成 .app。
# 本机命令行工具里残留了一个 2023 年的 module.modulemap，会和新的 bridging.modulemap 冲突，
# 用 VFS overlay 在编译时把它遮掉，不改系统文件。
set -euo pipefail
cd "$(dirname "$0")"
MODE=${1:-debug}
OUT=build
mkdir -p $OUT
OVERLAY=$OUT/overlay.yaml
EMPTY=$PWD/$OUT/empty.modulemap
: > $EMPTY
STALE=/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap
if [[ -f $STALE ]]; then
  cat > $OVERLAY <<EOF
{"version":0,"case-sensitive":"false","roots":[{"type":"directory","name":"/Library/Developer/CommandLineTools/usr/include/swift","contents":[{"type":"file","name":"module.modulemap","external-contents":"$EMPTY"}]}]}
EOF
  FIX=(-vfsoverlay $OVERLAY -Xcc -ivfsoverlay -Xcc $OVERLAY)
else
  FIX=()
fi
OPT=(-Onone -g)
[[ $MODE == release ]] && OPT=(-O)
COMMON=(-swift-version 5 -target arm64-apple-macos14.0 -lsqlite3 $FIX $OPT)
CORE=(Sources/Core/**/*.swift)

swiftc $COMMON -o $OUT/wbctl $CORE Sources/CLI/*.swift
swiftc $COMMON -o $OUT/wbtest $CORE Tests/*.swift
swiftc $COMMON -parse-as-library -o $OUT/GitWorkbench $CORE Sources/App/**/*.swift

APP=$OUT/纵览台.app
rm -rf $APP
mkdir -p $APP/Contents/MacOS $APP/Contents/Resources
cp $OUT/GitWorkbench $APP/Contents/MacOS/GitWorkbench
cp Info.plist $APP/Contents/Info.plist
cp Resources/AppIcon.icns $APP/Contents/Resources/AppIcon.icns
cp Resources/BrandMark.png $APP/Contents/Resources/BrandMark.png
codesign --force --sign - $APP >/dev/null 2>&1 || true
echo "built $APP"
