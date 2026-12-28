Pod::Spec.new do |s|
  s.name = 'ModoraRegistry'
  s.version = '1.0.0'
  s.summary = 'Type registration and host macro plugin for Modora.'
  s.homepage = 'https://github.com/zhangguozhong/Modora'
  s.author = 'zhangguozhong'
  s.license = { :type => 'MIT', :file => 'LICENSE' }
  s.source = { :git => "#{s.homepage}.git", :tag => s.version.to_s }
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '12.0'
  s.swift_versions = ['5.0']
  s.source_files = 'ModoraRegistry/**/*.swift'

  # Registry 是 Core 的底层注册依赖。宏实现保留在源码包中供宿主编译，
  # 不加入运行时 Swift 编译列表，也不在每个功能 Pod 重复执行构建脚本。
  inputs = %w[build.sh build_plugin.py ModoraCompilerPlugin.swift]
  # 宿主与 Pod 都需要加载宏。按 Xcode 版本隔离插件，避免误用旧编译器生成的动态库。
  # BUILD_DIR 不带目标平台后缀，Pod 与业务 target 共享同一份 Mac 插件。
  plugin = '$(BUILD_DIR)/ModoraPlugins/$(XCODE_VERSION_ACTUAL)/libModoraMacros.dylib'
  response = plugin.sub(/\.dylib$/, '.resp')
  s.preserve_paths = ['ModoraMacros/Implementation/**/*.swift'] + inputs.map { |file| "ModoraMacros/#{file}" }
  s.script_phase = {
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

  flags = %Q($(inherited) "@#{response}" -load-plugin-library "#{plugin}")
  # package 访问权限仅在框架内部生效，不能经 user_target_xcconfig 传到业务工程。
  s.pod_target_xcconfig = {
    'OTHER_SWIFT_FLAGS' => "#{flags} -package-name Modora",
    'ENABLE_USER_SCRIPT_SANDBOXING' => 'NO'
  }
  s.user_target_xcconfig = {
    'OTHER_SWIFT_FLAGS' => flags,
    'OTHER_LDFLAGS' => '$(inherited) -ObjC'
  }
end
