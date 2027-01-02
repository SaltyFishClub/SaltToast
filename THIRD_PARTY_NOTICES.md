# 第三方许可与声明

本文件列出 SaltToast 使用的第三方开源库、开发工具链、原生工具、字体、数据集、外部服务以及参考项目。项目本身基于 [MIT License](LICENSE) 开源，下列各组件沿用其各自许可协议。

## 直接依赖（Flutter / Dart）

以下为 `pubspec.yaml` 中直接引入的 Dart / Flutter 依赖：

| 包名 | 版本约束 | 许可证 | 用途 |
| :--- | :--- | :--- | :--- |
| [flutter](https://flutter.dev) | SDK | BSD-3-Clause | 跨平台 UI 框架 |
| [flutter_localizations](https://api.flutter.dev/flutter/flutter_localizations/flutter_localizations-library.html) | SDK | BSD-3-Clause | 应用多语言本地化支持 |
| [http](https://pub.dev/packages/http) | `^1.7.0` | BSD-3-Clause | HTTP 请求与 SSE 流式传输 |
| [archive](https://pub.dev/packages/archive) | `^3.6.1` | MIT | 内存 ZIP 解包、上下文打包与技能包归档 |
| [yaml](https://pub.dev/packages/yaml) | `^3.1.3` | MIT | `SKILL.md` Frontmatter 解析 |
| [image](https://pub.dev/packages/image) | `^4.3.0` | MIT | 蒙版处理、水印合成、DCT 盲水印与图片缩放 |
| [desktop_drop](https://pub.dev/packages/desktop_drop) | `^0.8.3` | Apache-2.0 | 桌面端文件拖拽导入 |
| [sqlite3](https://pub.dev/packages/sqlite3) | `^3.9.4` | MIT | SQLite / FTS5 离线词库与向量存储绑定 |
| [window_manager](https://pub.dev/packages/window_manager) | `^0.5.2` | MIT | 桌面端窗口尺寸、位置与无边框控制 |
| [pasteboard](https://pub.dev/packages/pasteboard) | `^0.6.2` | Apache-2.0 | 桌面端剪贴板图片与文件读写 |
| [flutter_markdown_plus](https://pub.dev/packages/flutter_markdown_plus) | `^1.2.0` | BSD-3-Clause | 对话与文档 Markdown 渲染 |
| [markdown](https://pub.dev/packages/markdown) | `^7.4.0` | BSD-3-Clause | Markdown 解析支持 |
| [meta](https://pub.dev/packages/meta) | `^1.16.0` | BSD-3-Clause | 静态分析与不可变性注解 |
| [msgpack_dart](https://pub.dev/packages/msgpack_dart) | `^1.0.1` | MIT | MessagePack 流式编解码 |
| [shared_preferences](https://pub.dev/packages/shared_preferences) | `^2.2.3` | BSD-3-Clause | 本地键值配置存储 |
| [flutter_secure_storage](https://pub.dev/packages/flutter_secure_storage) | `^11.2.0` | BSD-3-Clause | 平台安全密钥存储 |
| [file_picker](https://pub.dev/packages/file_picker) | `^13.6.3` | MIT | 跨平台文件与目录选择器 |
| [path](https://pub.dev/packages/path) | `^1.9.0` | BSD-3-Clause | 跨平台路径处理 |
| [path_provider](https://pub.dev/packages/path_provider) | `^2.1.7` | BSD-3-Clause | 系统目录定位 |
| [intl](https://pub.dev/packages/intl) | `^0.20.2` | BSD-3-Clause | 本地化与日期数值格式化 |
| [crypto](https://pub.dev/packages/crypto) | `^3.0.8` | BSD-3-Clause | SHA-256 哈希、HMAC 与完整性校验 |
| [dart_sentencepiece_tokenizer](https://pub.dev/packages/dart_sentencepiece_tokenizer) | `^1.3.0` | MIT | NovelAI V4 / V4.5 T5 SentencePiece 分词计数 |
| [unorm_dart](https://pub.dev/packages/unorm_dart) | `^0.3.4` | MIT | Qwen 3.5 分词前的 Unicode NFC 归一化 |
| [material_color_utilities](https://pub.dev/packages/material_color_utilities) | `^0.13.0` | Apache-2.0 | 图片取色与 Material 3 HCT 动态配色 |
| [flutter_lints](https://pub.dev/packages/flutter_lints) | `^6.0.0` | BSD-3-Clause | 静态分析规则（开发依赖） |

## 云同步后端开发工具链（Cloudflare Worker）

以下为 `cloudflare/prompt-library-sync/package.json` 中的开发依赖（仅用于本地检查、类型校验、干跑打包与部署，不随客户端应用分发）：

| 包名 | 版本约束 | 许可证 | 用途 |
| :--- | :--- | :--- | :--- |
| [@biomejs/biome](https://github.com/biomejs/biome) | `2.6.12` | MIT / Apache-2.0 | Worker 代码格式化与 Lint |
| [typescript](https://github.com/microsoft/TypeScript) | `^7.1.2` | Apache-2.0 | Worker JSDoc 静态类型检查（`tsc -p jsconfig.json`） |
| [wrangler](https://github.com/cloudflare/workers-sdk) | `^4.177.0` | MIT / Apache-2.0 | Cloudflare Workers 离线打包验证与部署 |

## 打包原生工具

- **[PRoot](https://github.com/proot-me/proot)**（GPL-2.0）
  - 文件：`android/app/src/main/jniLibs/arm64-v8a/libproot_{exec,loader}.so`、`android/app/src/main/jniLibs/x86_64/libproot_{exec,loader}.so`
  - 上游来源：[proot-me/proot](https://github.com/proot-me/proot)（含 [termux/proot](https://github.com/termux/proot) Android 补丁，并沿用 [rikkahub/rikkahub](https://github.com/rikkahub/rikkahub) 的 Android 预编译打包方案）。
  - 用途：严格以独立子进程（`ProcessBuilder`）运行 Android 端无 Root 用户态 Linux 沙箱环境；完整许可正文与说明见 `assets/licenses/GPL-2.0.txt`、`android/app/src/main/jniLibs/PROOT_NOTICE.txt` 与应用内「开源许可」页面。

## 字体资产

- **MiSans**（`MiSans/ttf/MiSans-{Regular,Medium,Demibold,Bold}.ttf`，已做静态字重字符子集化以优化包体）
  - 版权：Xiaomi Inc.
  - 许可：《MiSans 字体知识产权许可协议》（允许在软件中免费商用、嵌入与分发，禁止单独转售字体文件）。
  - 主页：<https://hyperos.mi.com/font/zh/>

## 离线数据资产

- **Danbooru 标签中英对照词库**（`assets/danbooru.tsv.gz`）
  - 来自 [ffdkj/Danbooru_Tag-Chinese-English-Translation-Table](https://github.com/ffdkj/Danbooru_Tag-Chinese-English-Translation-Table) 与 Danbooru 官方别名接口（`https://danbooru.donmai.us/tag_aliases.json`），数据归原社区与贡献者所有。
- **本地分词器词表**（`assets/tokenizers/`）
  - `t5_spiece.model`（T5 SentencePiece 词表，Apache-2.0）：用于 NovelAI V4 / V4.5 本地离线提示词 Token 计数。
  - `qwen35_bpe.txt.gz`（Qwen 3.5 BPE 词表，Apache-2.0）：用于 NovelAI V5 本地离线提示词 Token 计数。

## 按需下载环境与外部服务

部分功能仅在用户主动启用、配置或调用时访问以下外部镜像与服务：

- **Android 沙箱 Linux Rootfs（按需下载，固定 SHA-256 校验）**：
  - **Ubuntu Base 24.04.5**（`https://cdimage.ubuntu.com/ubuntu-base/releases/24.04/release/`）：Canonical / Ubuntu 官方基础根文件系统，各软件包遵循其各自开源许可。
  - **Alpine Linux 3.21.3**（`https://dl-cdn.alpinelinux.org/alpine/v3.21/releases/`）：Alpine Linux 官方 minirootfs，遵循 MIT 及各内置组件许可。
- **NovelAI 官方接口**（`https://image.novelai.net`、`https://api.novelai.net`）：生图、超分、官方 Tag 联想与账号额度查询，需用户自备账号并遵守 [NovelAI 服务条款](https://novelai.net/terms)。
- **models.dev**（`https://models.dev/api.json`）：拉取远程模型列表时补充上下文长度、思考能力与模态元数据。
- **DanbooruSearch 在线服务**（`https://sakizuki-danboorusearch.hf.space/api`）：语义搜词、共现标签与画师推荐。
- **AnySearch**（`https://api.anysearch.com`）：可选网络搜索与网页正文提取。
- **Cloudflare API 与自部署云同步 Worker**（`https://api.cloudflare.com/client/v4` 及用户自建 `*.workers.dev`）：应用内一键部署/升级云同步 Worker 及多端增量数据同步。
- **用户自行配置的外部模型、本机工具与扩展服务**：包括各家 LLM 供应商、Embedding / Rerank 服务（OpenAI / Google Gemini / Cohere / SiliconFlow / Ollama）、外部绘图模型接口（Google Interactions、OpenAI 兼容、`/images/generations` 如火山方舟 Seedream）、本地 ComfyUI PromptToolkit AI Bridge、外部 HTTP / Stdio MCP 服务、桌面端本机 `ffmpeg` / `ffprobe` 及 Windows NVIDIA RTX Video Super Resolution 驱动扩展。

## 参考项目、规范与致谢

以下开源项目与公开规范为本项目的协议实现、算法或交互提供了参考：

- **[pi](https://github.com/earendil-works/pi)**（MIT）：事件驱动 Agent 调度循环、`SKILL.md` 渐进式加载、树形 JSONL 会话存储与检查点回溯、多协议 Prompt Cache 策略与互斥用量账本（含缓存击穿诊断）以及 `models.dev` 元数据集成思路。
- **[Aaalice_NAI_Launcher](https://github.com/Aaalice233/Aaalice_NAI_Launcher)**（MIT）：NovelAI Anlas 计费公式、Opus 免费区间与 V5 体力规则、T5 / Qwen 离线提示词 Token 计数对齐、多角色归一化坐标与协议字段封装。
- **[DanbooruSearch](https://github.com/SuzumiyaAkizuki/DanbooruSearch)**（GPL-3.0）：语义标签检索与 NPMI 画师推荐公开接口及向量检索方案。
- **[Plana-App](https://github.com/mc5024/Plana-App)**（GPL-3.0）：NovelAI 与 SD 权重语法互转 AST、中文标签别名首段匹配及按分类着色的提示词编辑思路。
- **[nai-autocomplete](https://github.com/Miint-Sunny/nai-autocomplete)** / **[nai5-prompting](https://github.com/Miint-Sunny/nai5-prompting)**（MIT）：悬浮标签自动补全卡片交互与 NovelAI V5 提示词结构参考。
- **[PromptToolkit](https://github.com/saltysalrua/PromptToolkit)**：ComfyUI AI Bridge HTTP 接口协议。
- **[Termux](https://github.com/termux/termux-app)** / **[termux/proot](https://github.com/termux/proot)**（GPL-3.0 / GPL-2.0）与 **[RikkaHub](https://github.com/rikkahub/rikkahub)**（AGPL-3.0）：Android 无 Root PRoot 沙箱打包方案与基于 Android SAF `DocumentsProvider` 暴露工作区目录的设计参考（本项目未内联 GPL / AGPL 源码，PRoot 仅作为独立子进程二进制调用）。
- **算法与协议规范**：[Model Context Protocol (MCP)](https://modelcontextprotocol.io/) Streamable HTTP（`2025-03-26`）、Koch-Zhao 8×8 频域 DCT 盲水印算法、RFC 8439 ChaCha20 与 PBKDF2-HMAC-SHA256、Material Design 3 HCT 色彩体系。
