# 支持 Git 标签和本地路径接入，注册层与核心层编译到同一个模块。
Pod::Spec.new do |s|
  s.name = 'Modora'
  s.version = '0.7.0'
  s.summary = 'Composable modules, typed routes and standalone services for Swift.'
  s.description = 'Session isolation, shared service dependencies, typed navigation and transactional module activation for Swift, UIKit and SwiftUI.'
  s.homepage = 'https://github.com/zhangguozhong/Modora'
  s.author = 'zhangguozhong'
  s.license = { :type => 'MIT', :file => 'LICENSE' }
  s.source = { :git => "#{s.homepage}.git", :tag => s.version.to_s }
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '12.0'
  s.swift_versions = ['5.0']
  # 业务只需服务时可以单独选择 Core，不链接 SwiftUI 适配层。
  s.default_subspecs = 'SwiftUI', 'UIKit'
  # 宿主与 Pod 都需要加载宏。按 Xcode 版本隔离插件，避免误用旧编译器生成的动态库。
  # BUILD_DIR 不带目标平台后缀，Pod 与业务 target 共享同一份 Mac 插件。
  plugin = '$(BUILD_DIR)/ModoraPlugins/$(XCODE_VERSION_ACTUAL)/libModoraMacros.dylib'
  response = plugin.sub(/\.dylib$/, '.resp')
  # 每次先验证摘要，只有内容变化或产物损坏才运行 swiftc。
  inputs = %w[build.sh build_plugin.py ModoraCompilerPlugin.swift]
  # 编译脚本必须属于 Core，否则仅选择子规格的工程会丢失宏插件。
  s.subspec 'Core' do |core|
    # Git 安装会按选中的子规格裁剪文件。把插件和脚本归入所有入口依赖的 Core，
    # 确保只选 UIKit、SwiftUI 或 Core 时也能从干净检出构建宿主插件。
    core.preserve_paths = ['ModoraMacros/Implementation/**/*.swift'] + inputs.map { |file| "ModoraMacros/#{file}" }
    core.script_phase = {
      :name => 'Build Modora host macro plugin',
      :execution_position => :before_compile,
      :always_out_of_date => '1',
      :input_files => inputs.map { |file| "$(PODS_TARGET_SRCROOT)/ModoraMacros/#{file}" } + ['$(PODS_TARGET_SRCROOT)/ModoraMacros/Implementation'],
      :output_files => [plugin, response],
      :script => <<-SH
        set -eu
        SRCROOT="$PODS_TARGET_SRCROOT" sh "$PODS_TARGET_SRCROOT/ModoraMacros/build.sh"
      SH
    }
    # 与 SwiftPM 共用全部核心子目录，宏展开所需的公开辅助函数也随 Core 分发。
    core.source_files = 'ModoraRegistry/**/*.swift', 'ModoraCore/**/*.swift'
  end
  s.subspec 'UIKit' do |ui|
    ui.dependency 'Modora/Core'
    ui.source_files = 'ModoraUIKit/**/*.swift'
  end
  s.subspec 'SwiftUI' do |ui|
    ui.dependency 'Modora/Core'
    ui.source_files = 'ModoraSwiftUI/**/*.swift'
  end

  flags = %Q($(inherited) "@#{response}" -load-plugin-library "#{plugin}")
  s.pod_target_xcconfig = {
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS' => '$(inherited) MODORA_COCOAPODS',
    'OTHER_SWIFT_FLAGS' => flags,
    'ENABLE_USER_SCRIPT_SANDBOXING' => 'NO'
  }
  s.user_target_xcconfig = {
    'OTHER_SWIFT_FLAGS' => flags,
    'OTHER_LDFLAGS' => '$(inherited) -ObjC'
  }
end
