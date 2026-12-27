#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# 从本地 Pod 规范取得分发名，避免压缩包、根目录与入口模块发生分歧。
specs=(*.podspec)
[[ ${#specs[@]} -eq 1 && -f "${specs[0]}" ]] || exit 1
name="${specs[0]%.podspec}"
output="$PWD/$name.zip"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
distribution="$stage/$name"
mkdir -p "$distribution/Tools" "$distribution/Examples"
# 仅打包可复用源码和构建清单。排除本机依赖锁、工作区缓存和示例构建产物。
cp -R ModoraMacros ModoraRegistry ModoraCore ModoraSwiftUI ModoraUIKit "$name" "${specs[0]}" ModoraTests Package.swift "$distribution/"
cp Tools/check-product.py Tools/CheckGraph.swift Tools/check.sh "$distribution/Tools/"
cp -R Examples/Shared Examples/Native Examples/verify.sh "$distribution/Examples/"
for project in Examples/*/*.xcodeproj/project.pbxproj; do
    projectDir=$(dirname "$project")
    exampleDir=$(dirname "$projectDir")
    mkdir -p "$distribution/$projectDir"
    cp "$project" "$distribution/$project"
    cp "$exampleDir/project.yml" "$distribution/$exampleDir/"
    if [[ -f "$exampleDir/Podfile" ]]; then
        cp "$exampleDir/Podfile" "$distribution/$exampleDir/"
    fi
done
mkdir -p "$distribution/Tests"
cp -R Tests/RouteModules Tests/route-modules.sh "$distribution/Tests/"
cp Tests/{ReleaseBoundaryStress.swift,release-boundary.sh,TransactionStress.swift,TransactionPerformance.swift,transaction-performance.py,ScalePerformance.swift,scale-performance.py,ServicePerformance.swift,service-performance.sh,ScenePerformance.swift,scene-performance.sh,UIKitContracts.sh,PluginCache.py,PluginIndex.sh,PluginIncremental.sh,MacroExpansion.sh,MacroExpansion.swift,compare-routes.py,RouteMemory.swift,route-memory.sh,RouteStress.swift,route-stress.sh,RoutePerformance.swift,route-performance.sh,PlainSwift.swift,plain.sh} "$distribution/Tests/"
cp -R Documentation README.md README.en.md LICENSE .swift-format "$distribution/"
cp -R App UITests project.yml "$distribution/"
mkdir -p "$distribution/ModoraDemo.xcodeproj/xcshareddata/xcschemes"
cp ModoraDemo.xcodeproj/project.pbxproj "$distribution/ModoraDemo.xcodeproj/"
cp ModoraDemo.xcodeproj/xcshareddata/xcschemes/*.xcscheme "$distribution/ModoraDemo.xcodeproj/xcshareddata/xcschemes/"
(cd "$stage" && zip -q -r "$name.zip" "$name" -x '*/.DS_Store')
mv "$stage/$name.zip" "$output"
echo "$output"
