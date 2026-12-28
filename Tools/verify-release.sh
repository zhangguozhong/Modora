#!/bin/bash
# 将候选源码放入临时 Git 仓库，通过只读本地索引验证真实版本声明。
# 所有仓库都在临时目录，网络传输被禁用。不会触碰项目标签或用户已有的 Pod 索引。
set -euo pipefail
cd "$(dirname "$0")/.."
stage=${1:?请传入 release.py 输出目录}
stage=$(cd "$stage" && pwd)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
export COCOAPODS_DISABLE_STATS=true GIT_ALLOW_PROTOCOL=file
export CP_HOME_DIR="$tmp/home" CP_CACHE_DIR="$tmp/cache"
export GIT_AUTHOR_NAME=Modora GIT_AUTHOR_EMAIL=build@example.invalid
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
(cd "$stage" && shasum -a 256 -c SHA256SUMS)
unzip -q "$stage"/Modora-*.zip -d "$tmp"
source_dir="$tmp/Modora"
repo="$CP_HOME_DIR/repos/local"
mkdir -p "$repo" "$tmp/Client"
cp -R "$stage/Specs" "$repo/"
spec=("$repo"/Specs/Modora/*/Modora.podspec.json)
version=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["version"])' "${spec[0]}")
url=$(python3 -c 'import json,sys;print(json.load(open(sys.argv[1]))["source"]["git"])' "${spec[0]}")
for path in "$source_dir" "$repo"; do
    git init -q "$path"
    git -C "$path" add .
    git -C "$path" -c commit.gpgSign=false -c core.hooksPath=/dev/null commit -qm "Verify $version"
done
git -C "$source_dir" -c tag.gpgSign=false tag "$version"
git -C "$repo" remote add origin "file://$repo"
export GIT_CONFIG_COUNT=2
export GIT_CONFIG_KEY_1="url.file://$source_dir.insteadOf"
export GIT_CONFIG_VALUE_1="${url%.git}"
export GIT_CONFIG_KEY_0="url.file://$source_dir.insteadOf"
export GIT_CONFIG_VALUE_0="$url"
cd "$tmp/Client"
cat > Podfile <<RUBY
source 'file://$repo'
install! 'cocoapods', :integrate_targets => false
platform :ios, '15.0'
use_frameworks! :linkage => :static
target 'Full' do
  pod 'Modora', '$version'
end
target 'Partial' do
  pod 'Modora', '$version', :subspecs => %w[Module Router Service]
end
target "Optional" do
  pod "Modora", "$version", :subspecs => %w[DeepLink Testing]
end
target 'Standalone' do
  pod 'ModoraRouter', '$version'
end
RUBY
pod install --no-repo-update
for file in "$repo"/Specs/*/*/*.podspec.json; do
    pod_name=$(basename "$file" .podspec.json)
    grep -Fq "  - $pod_name ($version)" Podfile.lock || exit 1
done
echo "PASS local Specs $version"
# 使用精确版本依赖验证本地标签。只借用已解析的 SwiftSyntax Git 缓存，不从远端更新。
cat > Package.swift <<SWIFT
// swift-tools-version: 5.9
import PackageDescription
let package = Package(name: "ReleaseClient",
    platforms: [.macOS(.v12)],
    dependencies: [.package(url: "file://$source_dir", exact: "$version")],
    targets: [.executableTarget(name: "Client", dependencies: [.product(name: "Modora", package: "Modora")])])
SWIFT
mkdir -p Sources/Client
echo 'import Modora' > Sources/Client/main.swift
git -C "$source_dir" rev-parse HEAD > expected
# 使用独立的 file URL，避免用到已发布版本缓存或把演练标签写入正式缓存。
swift package --disable-experimental-prebuilts --skip-update resolve
python3 - "$version" <<'PY'
import json, pathlib, sys
pins = json.loads(pathlib.Path("Package.resolved").read_text())["pins"]
state, = [p["state"] for p in pins if p["identity"] == "modora"]
if state["version"] != sys.argv[1] or state["revision"] != pathlib.Path("expected").read_text().strip():
    raise SystemExit("SwiftPM 版本或提交不正确")
print("PASS local SwiftPM", state["version"])
PY
