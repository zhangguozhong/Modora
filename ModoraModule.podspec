Pod::Spec.new do |s|
  s.name = 'ModoraModule'
  s.version = '3.2.0'
  s.summary = 'Module lifecycle and sub-application management for Modora.'
  s.homepage = 'https://github.com/zhangguozhong/Modora'
  s.author = 'zhangguozhong'
  s.license = { :type => 'MIT', :file => 'LICENSE' }
  s.source = { :git => "#{s.homepage}.git", :tag => s.version.to_s }
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '12.0'
  s.swift_versions = ['5.0']
  s.source_files = 'ModoraModule/**/*.swift'
  s.dependency 'ModoraCore', s.version.to_s
  s.dependency 'ModoraPresentation', s.version.to_s

  # 宿主与 Pod 都需要加载宏。按 Xcode 版本隔离插件，避免误用旧编译器生成的动态库。
  # BUILD_DIR 不带目标平台后缀，Pod 与业务 target 共享同一份 Mac 插件。
  plugin = '$(BUILD_DIR)/ModoraPlugins/$(XCODE_VERSION_ACTUAL)/libModoraMacros.dylib'
  response = plugin.sub(/\.dylib$/, '.resp')
  flags = %Q($(inherited) "@#{response}" -load-plugin-library "#{plugin}")
  # package 访问权限仅在框架内部生效，不能经 user_target_xcconfig 传到业务工程。
  s.pod_target_xcconfig = {
    'OTHER_SWIFT_FLAGS' => "#{flags} -package-name Modora"
  }
end
