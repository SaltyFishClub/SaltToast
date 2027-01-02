# macOS 构建与验收

macOS 构建使用 Flutter 3.50.4 stable / Dart 3.14.4（与 CI 一致），部署目标为 macOS 12（`MACOSX_DEPLOYMENT_TARGET = 12.0`）。构建前需完成 Xcode 许可与 macOS 平台组件配置；目前 CI 与日常验证覆盖 Apple Silicon (`arm64`)，Intel (`x86_64`) 与最低支持系统的运行验证仍需单独补充。

## 构建与检查

在仓库根目录执行：

```sh
flutter pub get
dart run tool/gates.dart analyze
dart run tool/gates.dart test --concurrency=2 --dart-define=HARNESS_AUTO_IMPORT_CREDENTIALS=false
flutter build macos --release
codesign --verify --deep --strict build/macos/Build/Products/Release/novelai_harness.app
```

如需指定 Xcode，可在单次构建前设置 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer`。构建需保留正常 `flutter pub get` 准备阶段：测试阶段生成的 SwiftPM 清单可能不包含原生插件，直接跳过 pub 阶段会导致模块解析失败。

Windows / Linux / Android / macOS 四端构建工作流统一固定同一 Flutter 版本（见 `.github/workflows/_verify.yml` 与 `_build-artifacts.yml`）。本地执行 `flutter pub get` 时不应把仅由本机工具链引起的无关锁文件变化混入功能 PR；SwiftPM 的 `Package.resolved` 用于原生依赖锁定。

发布与预发布流水线分工如下：
- **正式发布（`.github/workflows/release.yml`）**：仅通过 `workflow_dispatch` 手动触发（需传入 `release_notes`，默认 `include_macos: true`），在 `master` 分支执行门禁校验与 Windows (x64) / Linux (x64) / Android (split ABI) / macOS (arm64) 四端 release 构建、macOS 签名与 App Sandbox 权限核验、`SHA256SUMS.txt` 与 GitHub Artifact Attestations 生成，最终创建 `v{version}` GitHub Release 并清理临时 Actions 产物（临时产物保留 1 天）。
- **滚动预发布（`.github/workflows/prerelease.yml`）**：在 `master` 上 `CI` 通过且 `pubspec.yaml` 版本号变化时自动触发（亦支持手动 `workflow_dispatch` 与 `build_only`），仅构建 Windows / Linux / Android，不构建 macOS。

本地打包 `.app` 可使用 `ditto -c -k --sequesterRsrc --keepParent`，解压后再次执行 `codesign --verify --deep --strict` 校验。本地 ad-hoc 签名不等于 Developer ID 签名或 Apple 公证。

## 桌面行为

- 保留 macOS 原生红黄绿窗口按钮，自定义标题栏自动避让且独立于应用内容缩放；宽窄布局均不重复绘制窗口控制按钮。
- 设置保存等待页面过渡完全退出（`route.completed`）后再应用语言、主题和缩放；取消时不应用草稿。
- macOS 使用 `Command+V` 粘贴；输入法组合候选阶段 `Enter` 不提交；`Shift+Enter` 插入换行。
- 启用 App Sandbox，同时声明 `com.apple.security.network.client` 与 `com.apple.security.files.user-selected.read-write` 权限。

## 验证边界

macOS 端保留应用根节点与工作台的辅助功能语义（侧栏提供按钮角色与选中状态，通用图标按钮以本地化文案作为名称并报告禁用/忙碌状态，同时保留鼠标 Tooltip）。

需要持续关注 Flutter macOS 原生语义桥接的已知上游问题（此前在 `AccessibilityBridge::CreateRemoveReparentedNodesUpdate` 观察过崩溃，相关追踪见 [Flutter #175041](https://github.com/flutter/flutter/issues/175041) 与 [#182444](https://github.com/flutter/flutter/issues/182444)），不要通过预先持有 `ensureSemantics()`、修改共享 SDK 或添加固定延时来规避。

- Dart 侧语义单测不执行 macOS 原生桥接，不能替代真机 VoiceOver 实测；原生验收需覆盖 VoiceOver 启停前后打开应用、长时间操作、焦点顺序与输入框朗读，部分输入框与非通用控件的可访问性仍需持续完善。
- 键盘回归测试通过平台通道与模拟事件覆盖组合区间、换行、Unicode 与选区替换；实体拼音输入法、`Command+V`、`Shift+Enter`、语言切换、100%/125% 缩放、文件选择器与退出重开仍须在原生应用中实测确认。
- `HARNESS_AUTO_IMPORT_CREDENTIALS=false` 是编译期选项，仅关闭环境变量与外部 Pi 配置的凭据自动发现，不隔离已保存配置或网络。原生 QA 应使用独立存储目录与空凭据，避免污染日常配置。
- 真实账号、外部模型/绘图调用、Intel 与旧版 macOS、VoiceOver 及正式 Developer ID 签名/公证均需单独验收。

参考：[对话框退出完成时机](https://api.flutter.dev/flutter/widgets/TransitionRoute/completed.html)、[Flutter SwiftPM 构建说明](https://docs.flutter.dev/packages-and-plugins/swift-package-manager/for-app-developers)、[macOS 工具链配置](https://docs.flutter.dev/platform-integration/macos/setup)。
