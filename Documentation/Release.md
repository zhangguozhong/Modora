# 发布与源码兼容性检查

## 版本策略

3.x 维护现有业务入口、独立产品、宏生成代码所调用的公开辅助函数和转导出。当前以 3.2.0 为阶段性稳定版本，冻结架构和公开 API，暂停新增功能。3.2.x 仅修复已确认的缺陷、安全问题和兼容性问题。后续根据实际业务需求评审并确认变更范围后再恢复演进。变更公开类型、收紧协议要求、更改关联值或移除旧入口时必须先评估迁移和版本影响。冻结源码契约不代表 Swift 二进制 ABI 保证。

跨主版本对比时，[迁移清单](API-2-to-3.json) 逐项列出允许删除的接口和三个从可写计算属性转为可写存储属性的配置项。协议默认实现和协议要求分别检查。相同主版本不适用任何豁免。对照[中文迁移说明](Guide.md#迁移到-30)及[英文迁移说明](Guide.en.md#migrating-to-30)验证旧业务迁移路径。

3.2.0 已冻结[公开声明](PublicAPI.txt)。维护期运行 `bash Tools/check-api.sh 3.2.0`，通过 `--exact` 校验冻结清单，兼容性新增也不例外。结果路由与 UIKit 的迁移由 `Tests/plain.sh` 和 `Tests/UIKitContracts.sh` 从包外校验。后者依赖 `Examples/verify.sh` 生成的 SwiftPM 与 Pod 产物。核对旧方法时应分别编译两个返回重载，同时保留原生 UIKit 调用，避免全局替换。

## 候选版本

1. 以根 Podspec 为版本来源，同步实现 Pod 的版本、示例锁文件、两个 README。SPM 读取 Git 语义版本标签，保持清单的编译器选择逻辑。使用已有依赖缓存，缺少工具链时记录未覆盖版本。
2. 在完整 Git 检出运行 `bash Tests/api-check.sh` 和 `bash Tools/check-api.sh`。检查器对同一 SDK 编译的新旧模块进行比较，检查显式声明与转导出。使用 `bash Tools/check-api.sh <上一发布标签>` 可指定基线。只有审核过的新基线可通过设置 `MODORA_WRITE_API=1` 生成，并须人工核对 [PublicAPI.txt](PublicAPI.txt) 差异。不同 SDK 的注解差异也可能触发检查，先用同工具链复核。
3. 在准备好 SwiftSyntax 源码和锁文件后运行 `bash verify.sh`、`python3 Tools/check-spm.py`、`python3 Tools/check-pods.py --isolated`、`bash Tools/check-toolchains.sh`。检查独立导入、宏注册、回滚、链接裁剪及 Swift 语言模式。记录实际编译器版本，不能把语言模式测试当作完整编译器矩阵。
4. 运行 `bash verify-ios.sh`，再设置 `MODORA_TEST_CLASSLIST=1` 复测。指定已启动模拟器的 `SIMULATOR_ID` 并运行 `bash Examples/verify.sh` 检查四个示例。设备只做无签名编译。核对 CI 压力、内存、插件缓存与取消保护用例。
5. 运行 `python3 Tools/release.py`。检查实际压缩包、产品名、Pod 依赖、版本约束、示例锁及公开文档，输出源码包、SHA256SUMS 和版本化 Specs。输出仅保存在本地。候选检查允许未提交工作树。

6. 使用 `bash Tools/verify-release.sh <候选目录>` 复核校验和，临时创建独立源码仓库和标签，在本地 Specs 安装完整入口、组合入口及独立 Pod，并用精确版本解析 SwiftPM。Git 只允许文件传输，SwiftSyntax 使用本机缓存。此步骤不改变项目仓库或远端标签。

## 正式发布

确认审核通过后，在干净检出上创建对应的语义版本标签。执行 `python3 Tools/release.py --tag <版本>`，验证标签、当前提交及源码版本完全一致。先确认 GitHub 标签可访问，再将该次生成的全部 Specs 同步到 leo-podspecs，最后使用独立客户端按远端标签与索引版本安装验证。已发布标签不得移动，修复使用新的补丁版本。CI 仅执行检查，不写入远端仓库。

## 组合接入与迁移检查

- 以 `bash Tools/check-api.sh 3.0.0` 核对增量 API 与 3.0 的兼容性。`bash Tests/plain.sh` 还会确认已移除的入口和缺少手写钩子的实现无法编译。SPM 和 Pod 须覆盖三个基础功能的七种组合、两个可选产品各自独立、二者组合和五项全选。核对默认入口未引入可选依赖。
- 用 `bash Tests/RegistrationIdentity.sh` 验证条件分支、同数量错类型和作用域反例。`verify.sh` 另将静态库的预期声明与实际加载清单对比。多目标项目须为每个目标传入实际编译条件和模块名。不能从二进制段长度推断类型身份。
- 运行 RequestStress、TransactionStress、RouteMemory 和 IsolationStress。分别记录优化构建的空闲堆变化、弱引用和释放次数，以及 AddressSanitizer 的诊断。分配器隔离缓存会影响采样，不能只用进程峰值判断泄漏。
- 在模拟器验证外部链接时，检查当前窗口和目标页参数。另以单元测试覆盖来源不符、参数重名、非法路径和映射冲突。允许来源仅限制入口，业务仍需自行验证登录状态与资源访问权限。

## 回调验收

- `bash verify.sh` 在独立客户端编译回调契约。用 `MODORA_CALLBACK_ITERATIONS` 扩大双窗释放测试。负例同时检查参数诊断和必选服务失败信息。
- 用同一版本的编译器分别编译 `Tests/Callbacks/Performance.swift`。对照组与候选版本均添加 `-DWITH_CALLBACKS`。使用相同次数交替运行，记录普通打开、导航回执、订阅打开和事件发送的中位纳秒数。
- 用独立审核的基线、各目标实际源文件和宿主发现清单三方核对。报告可使用 `--report` 输出，发现异常先检查退出状态及报告完整性，再核对未确认的依赖。请勿自动使用待测产物更新基线。

## 页面保活验收

- 对照上一主版本的最后发布标签运行 API 检查。保持默认轻量重建，验证启用保留模式后能否恢复同一页面和作用域。
- `bash verify.sh` 覆盖保留与重建两条路径。可设置 `MODORA_RETENTION_ITERATIONS` 调整往返压力。退出后要求创建与释放次数相等，耗时只用于同机趋势分析。
- 使用 `python3 Tools/check-spm.py` 和 `python3 Tools/check-pods.py` 验证独立客户端的精确返回、链接导出及未选产品隔离。
- 串行运行 `bash verify-ios.sh` 和 `bash Tests/Navigation/check.sh`，避免前台应用互相抢占。后者要求 `SIMULATOR_ID`，发布前同时提供已启动且支持多窗口的 `IPAD_SIMULATOR_ID`。覆盖交互取消、返回允许、拒绝、超时、重置、SwiftUI 内容隔离及双窗口。

## 导航适配验收

沿用页面保活验收的构建和客户端矩阵。用 `NavigationPolicyTests` 验证跨层拒绝、无路由首页、同一访问再次激活、取消回调重入、竞争回退、旧任务迟到和窗口隔离。用 `RetainedNavigationTests` 验证动态卸载、延迟服务、超限回收和结果生命周期。

模拟器检查还要覆盖现有代理与路径、SwiftUI 同路径恢复后真实 dismiss、UIKit 转场中策略收紧，以及两个真实窗口中迟到回退的隔离。待审核期间必须观察页面是否挂载，不能只检查最终目标。使用相同编译选项交替运行新旧两组 `Tests/Callbacks/Performance.swift` 和 `Tests/Navigation/Retention.swift`，分别记录中位数及释放计数。

### 现有导航体系的接入验收

分别设置 `MODORA_NAV_SWIFT_VERSION=5` 和 `MODORA_NAV_SWIFT_VERSION=6`，配合手机与平板模拟器运行 `bash Tests/Navigation/check.sh`。检查同一栈的前缀和外部覆盖、退出中再次离栈、事务回滚、绑定切换、宿主确认重入、受控根越界、过期绑定、卸载、回调和页面释放计数。脚本按包内访问权限注入异常场景，外部客户端接入由下方四个示例独立验证。

`bash Examples/verify.sh` 对 UIKit 和 SwiftUI 的两种包管理方式逐一验证自定义导航、单页宿主和 `--navigation-adapter`。使用 `bash verify-ios.sh` 检查真实业务页面的受控返回及设备目标编译。相同模拟器上的前台测试必须串行。

导航收尾回归还需运行 `Tests/Navigation/Regression/HostBoundaries.swift` 所属的模拟器套件。确认生命周期信号可单独触发回收、解绑后旧候选被拒、转场前保护生效、页面模型可复用且失败释放。

## 一次性测试产物

导航、路由、场景、服务和性能测试完成或报错退出时，默认清理本次工作目录中的临时编译文件，保留日志、报告和 CSV。离线 Pod 检查逐项清理中间文件、构建产品和测试客户端，保留安装记录、源码快照和依赖缓存。共享构建目录、外部基准库和发布记录不参与清理。

需要调试或连续复用同一批产物时，给对应命令设置 `MODORA_KEEP_TEST_BUILDS=1`。例如先执行 `MODORA_KEEP_TEST_BUILDS=1 bash Tests/route-performance.sh`，再将输出目录下的 `before` 和 `after` 传给内存或压力测试。单独执行 `bash Tests/route-performance.sh --build-only` 成功后自动保留 `after`。强制终止进程或断电可能留下未清理的文件，下次测试不会扫描或删除历史目录。
