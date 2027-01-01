Pod::Spec.new do |s|
  s.name = 'Modora'
  s.version = '2.5.0'
  s.summary = 'Composable modules, typed routes and standalone services for Swift.'
  s.description = 'Session isolation, shared service dependencies, typed navigation and transactional module activation for Swift, UIKit and SwiftUI.'
  s.homepage = 'https://github.com/zhangguozhong/Modora'
  s.author = 'zhangguozhong'
  s.license = { :type => 'MIT', :file => 'LICENSE' }
  s.source = { :git => "#{s.homepage}.git", :tag => s.version.to_s }
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '12.0'
  s.swift_versions = ['5.0']

  # 纯依赖入口不生成同名 Swift 模块。多 target 工程可以分别选用不同功能，
  # 消费方按实际选择 import ModoraModule、ModoraRouter 或 ModoraService。
  s.default_subspecs = 'SwiftUI', 'UIKit'
  %w[Core Module Router Service DeepLink Testing].each do |name|
    s.subspec name do |feature|
      feature.dependency "Modora#{name}", s.version.to_s
    end
  end

  # 旧入口的源码仍编入 Modora，两个适配层各自导出全部功能，单选时也能 import Modora。
  # 模块实现只从独立根 Pod 链接，绝不重复匹配它们的 Swift 源文件。
  %w[UIKit SwiftUI].each do |name|
    s.subspec name do |ui|
      %w[Module Router Service].each { |feature| ui.dependency "Modora/#{feature}" }
      ui.dependency "ModoraPresentation", s.version.to_s
      ui.source_files = "Modora#{name}/**/*.swift"
    end
  end

  # 宿主与 Pod 都需要加载宏。按 Xcode 版本隔离插件，避免误用旧编译器生成的动态库。
  # BUILD_DIR 不带目标平台后缀，Pod 与业务 target 共享同一份 Mac 插件。
  plugin = '$(BUILD_DIR)/ModoraPlugins/$(XCODE_VERSION_ACTUAL)/libModoraMacros.dylib'
  response = plugin.sub(/\.dylib$/, '.resp')
  flags = %Q($(inherited) "@#{response}" -load-plugin-library "#{plugin}")
  s.pod_target_xcconfig = {
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS' => '$(inherited) MODORA_COCOAPODS',
    'OTHER_SWIFT_FLAGS' => "#{flags} -package-name Modora"
  }
end
