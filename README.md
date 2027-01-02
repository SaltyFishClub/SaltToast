<p align="center">
  <img src="assets/images/app_icon.png" alt="SaltToast" width="128" />
</p>

<h1 align="center">SaltToast</h1>

<p align="center">
  基于 Flutter 的跨平台 NovelAI 客户端与 AI 对话绘画工作台，支持 Windows、macOS、Linux 和 Android。
</p>

<p align="center">
  <a href="#安装与运行"><img src="https://img.shields.io/badge/Platform-Windows%20%7C%20macOS%20%7C%20Linux%20%7C%20Android-blue?style=flat-square" alt="Platforms" /></a>
  <a href="https://dart.dev"><img src="https://img.shields.io/badge/Dart-%3E%3D3.14-0175C2?style=flat-square&logo=dart" alt="Dart" /></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/License-MIT-green?style=flat-square" alt="License" /></a>
</p>

## 界面预览

![工作台展开视图](assets/images/preview_workbench.jpg)
*完整工作台：参数设置、画板与历史记录、AI 对话*

![侧栏收起视图](assets/images/preview_compact.jpg)
*收起侧栏后的专注看图与对话模式*

<table>
  <tr>
    <td align="center" width="50%">
      <img src="assets/images/preview_mobile_canvas.jpg" alt="移动端画布与悬浮栏" width="320" />
      <br />
      <sub>窄屏 / 移动端画布与可定制底栏</sub>
    </td>
    <td align="center" width="50%">
      <img src="assets/images/preview_mobile_chat.jpg" alt="移动端 AI 对话视图" width="320" />
      <br />
      <sub>窄屏 / 移动端 AI 对话与工具执行</sub>
    </td>
  </tr>
</table>

## 主要功能

### 图像生成与参数
- **NovelAI 协议适配**：支持 NovelAI Diffusion V5 / V4.5 / V4 / V3 及 Furry 系列模型，提供 2D 分辨率画板、采样器与调度器配置、单并发排队和 429 重试。
- **额度与计费提示**：内置 Anlas 消耗计算、Opus 免费档提示以及 V5 体力状态显示。
- **参考与重绘**：支持精准参考（Character / Style / Outfit）、Vibe Transfer、多角色提示词与位置定位、局部重绘、焦点重绘与自由批注画布。
- **ComfyUI 模式**：可通过 PromptToolkit AI Bridge 连接本地 ComfyUI 下发参数并出图。

### AI 对话、工具与工作区
- **多协议 LLM 接入**：支持 OpenAI Chat / Responses、Anthropic Messages 和 Google Gemini Interactions 接口，支持流式输出、思考强度切换、Prompt Cache 策略与用量统计、多模态看图、上下文后台压缩、树形会话分支（编辑/回溯/分叉）、`/` 快捷指令与历史会话引用，以及会话上下文与附件打包导出。
- **工作台工具协同**：AI 可在对话中调用工作台能力，包括调整参数、生图与重绘、查看画板和批注、检索标签、联网搜索与正文提取（AnySearch）、管理词库，并支持按预设配置工具权限与批量编排。
- **沙箱工作区与跨平台终端**：支持多项目隔离的沙箱工作区文件操作、受策略约束的 Shell 执行与视频/音频媒体桥接（桌面端调用本机 `ffmpeg`；Android 端内置基于 PRoot 的无 Root 微型 Linux 沙箱，按需支持 Ubuntu Base 24.04 / Alpine Linux 3.21 并通过系统文件选择器暴露工作区）。
- **技能包与双向 MCP 扩展**：支持导入管理 `SKILL.md` 技能包（含分类与批量管理）按需加载文档与资源；支持接入外部 HTTP / Stdio MCP 服务，并内置仅绑定 `127.0.0.1` 的本地 Streamable HTTP MCP 服务端，供外部 Agent 安全控制工作台。

### 提示词、词库与同步
- **标签补全与语法编辑**：内置 Danbooru 离线词库与 NovelAI 专属标签，支持语法高亮、权重快捷键、SD/NAI 语法互转、本地语义向量/Rerank 检索以及 T5 / Qwen 3.5 Token 计数。
- **词组合预设库与云同步**：支持按分类保存提示词组合与预览图、待整理区整理、导入导出，以及基于 Cloudflare Workers + D1 的可选增量云同步 v2（支持端到端加密与应用内一键部署/升级 Worker）。

### 导出、后处理与界面定制
- **元数据与水印**：支持 PNG 元数据读取、一键回填参数、脱敏导出、可见水印与 Koch-Zhao DCT 盲水印。
- **外部绘图与本地放大**：支持通过 Google Interactions、OpenAI 兼容或 `/images/generations`（如 Seedream）接入外部绘图模型做整图编辑、透明背景和图层拆分；Windows 端另支持基于 NVIDIA 驱动的 RTX VSR 本地放大。
- **外观、引导与多端适配**：Material 3 动态强调色体系（出厂默认摩卡棕 `#B18164` 跟随背景微染，支持系统强调色 / 跟随当前图片主色 / 手动种子色 / 亮暗主题与界面缩放）、中英双语、宽屏三栏与窄屏双舞台自适应布局，以及首次配置引导与交互式工作台导览。

## 安装与运行

### 下载预构建版本

前往 [GitHub Releases](https://github.com/saltysalrua/SaltToast/releases) 下载对应平台产物：
- **Windows (x64)**：`SaltToast-v*-windows-x64.zip`
- **macOS (Apple Silicon / arm64)**：`SaltToast-v*-macos-arm64.zip`
- **Linux (x64)**：`SaltToast-v*-linux-x64.tar.gz`
- **Android**：按设备架构选择对应 `SaltToast-v*-android-*.apk`

每次正式版与预发布均附带 `SHA256SUMS.txt` 与 GitHub Artifact Attestations 构建溯源证明，下载后可校验文件完整性与来源：

```bash
# 验证已下载文件的 SHA-256 校验和（GNU coreutils；确认输出中包含 <file>: OK）
sha256sum -c --ignore-missing SHA256SUMS.txt

# 验证 GitHub Artifact Attestation 构建溯源（需要 GitHub CLI）
gh attestation verify <file> --owner saltysalrua
```

### 从源码运行

需要 Flutter SDK（CI 固定 `3.50.4 stable`）与 Dart SDK (`>= 3.14.0`)：

```bash
flutter pub get

flutter run -d windows
flutter run -d macos
flutter run -d linux
flutter run -d android
```

### 检查与测试

```bash
# 格式与 Lint 检查
dart run tool/gates.dart format

# 19 合 1 静态与架构门禁
dart run tool/gates.dart analyze

# 运行单元测试
dart run tool/gates.dart test

# 运行云同步 Worker 干跑打包与测试
dart run tool/gates.dart cloudflare
```

## 相关文档

- [ARCHITECTURE.md](ARCHITECTURE.md)：架构分层、目录结构、核心子系统与工程不变量
- [LLM_CACHING.md](LLM_CACHING.md)：多协议 LLM Prompt Cache 策略、前缀稳定性与用量口径
- [MACOS.md](MACOS.md)：macOS 构建、签名、桌面行为与验证边界
- [cloudflare/prompt-library-sync/README.md](cloudflare/prompt-library-sync/README.md)：云同步后端协议与部署说明
- [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)：第三方依赖、资产、外部服务与参考项目声明

## 说明与许可

- 本项目为非官方第三方客户端，与 NovelAI (Anlatan, Inc.) 无从属关系，使用需自备合法账号。
- NovelAI Anlas 点数与外部 LLM / 绘图 API 费用均由用户自行承担；API 密钥仅保存在本地设备（开启云同步 E2EE 时仅密文同步至用户自建 Worker）。
- 本项目基于 [MIT License](LICENSE) 开源。
