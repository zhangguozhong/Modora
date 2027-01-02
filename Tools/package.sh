#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# 入口和六个基础 Pod 各有一份规范。沿用直接编译测试中的模块清单，
# 缺少任一目录或规范时让 cp 直接失败，避免发出只能在源码树内使用的压缩包。
source Tests/modules.sh
name=Modora
optional=(ModoraDeepLink ModoraTesting)
specs=("$name.podspec" "${optional[@]/%/.podspec}" "${modora_modules[@]/%/.podspec}")
output="${1:-$PWD/$name.zip}"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
distribution="$stage/$name"
mkdir -p "$distribution/Tools" "$distribution/Examples"
# 仅打包可复用源码和构建清单。排除本机依赖锁、工作区缓存和示例构建产物。
cp -R "${optional[@]}" ModoraMacros "${modora_modules[@]}" ModoraSwiftUI ModoraUIKit "$name" "${specs[@]}" ModoraTests Package.swift "$distribution/"
cp Tools/modora Tools/check-toolchains.sh Tools/public-api.py Tools/compare-api.py Tools/check-api.sh Tools/check-spm.py Tools/check-pods.py Tools/check-product.py Tools/CheckGraph.swift Tools/check.sh "$distribution/Tools/"
cp -R Examples/Targets Examples/Shared Examples/Native Examples/Recipes Examples/verify.sh "$distribution/Examples/"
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
# 测试与脚本成对列出，避免把开发机的历史 CSV、临时源码和旧报告打进分发包。
cp -R Tests/Navigation Tests/Readme Tests/Recipes Tests/Callbacks Tests/api-check.sh Tests/Linkage Tests/core-contracts.sh Tests/linkage.sh Tests/Combination.swift Tests/modules.sh Tests/BuildCleanup.sh Tests/RouteModules Tests/route-modules.sh \
    Tests/{PlainSwift.swift,plain.sh,UIKitContracts.sh,PluginCache.py,PluginIndex.sh,PluginIncremental.sh} \
    Tests/{MacroExpansion.sh,MacroExpansion.swift,EntryStress.swift,IsolationStress.swift,EntryScene.swift,ReleaseBoundaryStress.swift,release-boundary.sh} \
    Tests/{TransactionStress.swift,TransactionPerformance.swift,transaction-performance.py} \
    Tests/{ScalePerformance.swift,scale-performance.py,ServicePerformance.swift,service-performance.sh} \
    Tests/{ScenePerformance.swift,scene-performance.sh,RouteMemory.swift,route-memory.sh} \
    Tests/{RouteStress.swift,route-stress.sh,RoutePerformance.swift,route-performance.sh,compare-routes.py} \
    "$distribution/Tests/"
cp -R Documentation AGENTS.md README.md README.en.md LICENSE .swift-format "$distribution/"
cp -R Tests/LinkHost Tests/LinkUI Tests/InjectionStress.swift Tests/ReviewStress.swift Tests/RequestStress.swift Tests/RegistrationIdentity.sh Tests/TargetCatalog.{py,sh} Tests/ScopeParity.py Tests/Fixtures Tests/{StaticChecks.sh,Verify.swift,Archive.swift,Regression.swift,BadRecord.swift} "$distribution/Tests/"
cp -R App UITests DemoInfo.plist project.yml verify.sh verify-ios.sh "$distribution/"
mkdir -p "$distribution/ModoraDemo.xcodeproj/xcshareddata/xcschemes"
cp ModoraDemo.xcodeproj/project.pbxproj "$distribution/ModoraDemo.xcodeproj/"
cp ModoraDemo.xcodeproj/xcshareddata/xcschemes/*.xcscheme "$distribution/ModoraDemo.xcodeproj/xcshareddata/xcschemes/"
(cd "$stage" && zip -q -r "$name.zip" "$name" -x '*/.DS_Store')
mv "$stage/$name.zip" "$output"
echo "$output"
