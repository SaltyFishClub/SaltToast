# SaltToast — ComfyUI 原生直连与工作流画板演进计划

本文档记录 SaltToast 将 ComfyUI 集成从旧版 PromptToolkit Bridge (`/pt/ai/*`) 彻底升级为 **ComfyUI 原生 REST + WebSocket 直连** 的完整架构设计、分阶段实施清单与演进路线，便于跨会话持续推进。

---

## 1. 设计原则与核心边界

1. **零自定义节点依赖**：完全基于 ComfyUI 原生 HTTP API（`/system_stats`、`/object_info`、`/prompt`、`/history`、`/view`、`/interrupt`、`/queue`、`/upload/image`）与 WebSocket（`ws://<host>:<port>/ws?clientId=<uuid>`），无需安装 PromptToolkit，也无需保持 ComfyUI 浏览器画布打开。
2. **工作流即能力声明（Workflow = Capability Schema）**：不在应用内为每种本地模型架构（SDXL / Illustrious / Flux / Qwen / SD3 等）硬编码节点图；通过**一键捕获 ComfyUI 最近一次运行的工作流**（`GET /history` 中的 `prompt[2]` + `extra_pnginfo.workflow` 原始布局）或**导入 ComfyUI PNG / API JSON** 建立模板，由图拓扑自动反推槽位与模型组件。
3. **动态适配本地模型生态**：
   - **模型组件自动反推**：扫描当前工作流中的加载器节点（`CheckpointLoaderSimple`、`UNETLoader` / `UnetLoaderGGUF`、`CLIPLoader` / `DualCLIPLoader` / `TripleCLIPLoader`、`VAELoader` 等），按需向 `/object_info/<class_type>` 拉取服务端已安装的模型列表并动态渲染选择器。
   - **无侵入动态 LoRA 栈**：在提交 `POST /prompt` 前对内存中的 API 图执行图注入，将启用的 LoRA 列表以 ComfyUI 内置 `LoraLoader`（或无 CLIP 连线时 `LoraLoaderModelOnly`）串联到主模型输出链路尾端，不修改原模板文件，不依赖任何第三方 LoRA 节点。
4. **明确差异，不做假功能**：
   - ComfyUI 模式下隐藏/禁用 NovelAI 专属的多角色空间定位（`PromptExtensionDeck` 中仅保留固定词缀），质量词/UC 预设与 Token 计数保持旁路，Anlas 恒为 0。
   - 参考图与局部修复仅在绑定了对应能力槽位的工作流时启用（Phase 2）。
5. **交互式工作流画布定位**：
   - 作为独立主画布交互模式（`CanvasInteractionMode.comfyWorkflow`），与现有图片/批注大画布（`boardAnnotation`）彻底隔离数据，复用点阵背景、平移缩放与贝塞尔连线体系。
   - 定位为 **「原版排版检视 + 点选槽位绑定 + 原地改参 + WebSocket 实时执行高亮」**，不尝试在 Flutter 内重造支持自定义 JS 插件的完整 LiteGraph 节点连线编辑器。

---

## 2. 数据流架构

```mermaid
graph LR
    Capture["一键捕获 /history 或导入 PNG / JSON"] --> Preset["ComfyUiWorkflowPreset (API 图 + 布局坐标 + 槽位绑定)"]
    Preset --> Inspector["ComfyUiWorkflowGraph (拓扑槽位识别 + 模型组件扫描)"]
    Inspector --> Catalog["GET /object_info/<class> (采样器/模型/TE/VAE/LoRA 清单)"]
    Preset --> Compiler["ComfyUiGraphCompiler (参数覆写 + 模型替换 + 动态 LoRA 链注入)"]
    Compiler --> Submit["POST /prompt (附 client_id)"]
    Submit --> WS["WS /ws?clientId=... (节点进度 / 缓存 / 预览帧 / 报错)"]
    WS --> History["GET /history/{prompt_id} + GET /view (精准取全分辨率成品)"]
    History --> Repo["NovelAiRepository 统一落盘与导出管道"]
```

---

## 3. 分阶段实施清单

### Phase 1A — 原生通信、工作流解析、图注入与存储底座 ✅
- [x] **数据模型** (`lib/data/models/comfyui_models.dart`)：
  - `ComfyUiConnectionStatus`、`ComfyUiServerInfo`（解析 `/system_stats`：ComfyUI 版本、PyTorch、GPU/显存）
  - `ComfyUiWorkflowPreset`（`id`、`name`、`apiGraph`、`nodeLayouts`、`bindings`、`createdAt`、`updatedAt`）
  - `ComfyUiWorkflowBindings`（正/负向提示词、分辨率、采样器/Seed/Steps/CFG/Sampler/Scheduler 节点及字段映射）
  - `ComfyUiModelComponentSlot`（自动发现的 Checkpoint / UNET / CLIP(TE) / VAE 槽位定义与当前覆盖值）
  - `ComfyUiLoraEntry` 与 `ComfyUiLoraComboPreset`（LoRA 名称、启用开关、模型权重、CLIP 权重、常用组合预设）
  - `ComfyUiOptionCatalog`（采样器、调度器、LoRA 列表、按 `class_type::field` 索引的动态下拉选项表）
  - `ComfyUiExecutionEvent`（WebSocket 实时状态事件：队列、节点执行中、步数进度、潜空间预览帧、节点命中缓存、执行完成、执行报错）
- [x] **纯 Dart 工作流图引擎** (`lib/data/services/comfyui_workflow_graph.dart`)：
  - 从 `/history` 条目及 PNG `tEXt`/`iTXt` 块解析提取 `apiGraph` + `nodeLayouts`（`extra_pnginfo.workflow` 的节点坐标/尺寸/标题/颜色，缺失坐标时自动分层拓扑排布）
  - 沿图连线拓扑自动识别：主采样器（`KSampler` / `KSamplerAdvanced` / `SamplerCustom` / `SamplerCustomAdvanced`）、正向/负向文本节点（沿 `positive`/`negative` 边向上回溯至 `CLIPTextEncode*` / `String` 文本节点）、分辨率节点（`EmptyLatentImage` / `EmptySD3LatentImage` / `EmptyFlux2LatentImage` 等）、所有模型组件加载器（Checkpoint / UNET / CLIP / DualCLIP / TripleCLIP / VAE）
  - 编译管线 `compileForExecution(...)`：深拷贝 API 图 → 写入提示词/分辨率/步数/CFG/种子/采样器/调度器 → 应用模型/TE/VAE 覆写 → 动态注入 `LoraLoader` / `LoraLoaderModelOnly` 链并重接下游引用
- [x] **原生通信服务** (`lib/data/services/comfyui_service.dart`)：
  - 实现 `/system_stats`、`/object_info/<node>`、`/history`（含最新工作流捕获）、`/prompt`、`/view`、`/interrupt`、`/queue`（队列取消）
  - 基于 `dart:io` `WebSocket` 实现原生 `/ws?clientId=...` 连接、JSON 事件解码与二进制预览帧解码（8 字节头：type + imageFormat，紧随 JPEG/PNG 字节）
- [x] **工作流与 LoRA 组合持久化** (`lib/data/services/comfyui_workflow_store.dart`)：
  - 托管于应用支持目录 `comfyui_workflows.json`（原子写，不膨胀 SharedPreferences），保存工作流模板列表、激活模板 ID、模型覆盖项、当前 LoRA 栈及 LoRA 组合预设
- [x] **纯 Dart 单元测试** (`test/comfyui_service_test.dart`)：
  - 覆盖原生 REST 接口、`/history` 工作流捕获与坐标提取、SDXL/Flux 拓扑自动槽位识别、模型/TE/VAE 覆写、动态 LoRA 链图注入（单/多 LoRA、仅 Model 无 CLIP 回退 `LoraLoaderModelOnly`、禁用跳过）、WebSocket 二进制预览帧与事件解析

### Phase 1B — 控制器重构、参数工作台（模型/TE/VAE + LoRA 栈）与全界面适配 ✅
- [x] **配置与控制器重构**：
  - 清理 `AppConfig` / `ConfigStorageKeys` / `ConfigSectionCodecs` / `SettingsDialog` 中废弃的 PromptToolkit Node ID 字段（`comfyUiPromptNodeId` / `comfyUiResolutionNodeId` / `comfyUiParamsNodeId`），保留旧键安全忽略以兼容老配置
  - 重构 `ComfyUiController`：连接 `/system_stats`、拉取当前工作流所需 `/object_info`（采样器/调度器/LoRA/模型组件）、一键捕获最近工作流、导入 PNG/API JSON、管理模板/模型组件/LoRA 栈与 LoRA 组合、WebSocket 实时驱动 `liveProgressController`（步数 + 潜空间预览帧）、真正中止（`POST /interrupt` + `POST /queue` 删除）与按 `prompt_id` 精确拉取 Batch 全部分辨率图片
- [x] **参数页与提示词页 UI**：
  - 重写 `parameters_comfy_sections.dart` 并新增 `parameters_comfy_lora_section.dart`：
    1. 连接状态与工作流管理卡（服务状态 + GPU 信息、当前工作流切换、一键捕获最近工作流、导入 PNG/JSON、重命名/删除）
    2. 动态模型组件区（按当前工作流自动显示 Checkpoint / UNET / TE / VAE 下拉选择器，支持「跟随工作流」）
    3. 采样器 / 调度器区
    4. 动态 LoRA 栈卡片（添加 LoRA、独立开关、模型/CLIP 双权重调节、删除、保存与加载 LoRA 组合预设）
  - `PromptExtensionDeck`：ComfyUI 模式下隐藏多角色定位页签（仅保留固定词缀），避免无效入口
  - 同步更新引导页 (`OnboardingController` / `OnboardingDrawingStep` / `OnboardingView`)、设置页 (`DrawingSettingsTab`)、中英文 ARB 文案并执行 `flutter gen-l10n`
- [x] **测试与门禁**：更新 `test/comfyui_mode_ui_test.dart`，跑通 `dart run tool/gates.dart analyze`（19/19 全绿）与相关测试，提交并推送

### Phase 1C — 交互式工作流画布（Workflow Blueprint Canvas） ✅
- [x] **主画布互斥模式**：在 `CanvasInteractionMode` 新增 `comfyWorkflow`，与普通看图 / 批注大画布 / 水印 / 角色定位互斥，不污染 `canvas_board.json`（含桌面 Esc、Android 返回键与移动端横滑手势锁定）
- [x] **工作流节点与连线渲染** (`lib/ui/features/studio/widgets/comfyui/comfyui_workflow_canvas.dart`)：
  - 复用 `BoardDotGridPainter` 与平滑缩放/平移视口，按原始 `extra_pnginfo.workflow` 坐标（或自动分层布局）渲染全部可执行节点卡片与贝塞尔连线
  - 节点卡片展示节点标题、`#id`、自动/手动绑定的能力槽位徽标（正向词 / 负向词 / 分辨率 / 采样器 / 模型）与关键参数预览
- [x] **交互能力** (`lib/ui/features/studio/widgets/comfyui/comfyui_workflow_node_inspector.dart`)：
  - 点击节点弹出轻量检视面板：一键指定/切换为「正向词 / 负向词 / 分辨率 / 采样器」槽位（覆盖自动识别结果），并支持直接修改节点标量参数值（下拉 / 开关 / 文本与数值，支持恢复默认）
  - 支持直接拖拽 PNG / API JSON 到工作流画布导入模板
  - **WebSocket 实时执行高亮**：生图期间按节点 ID 实时高亮正在执行的节点（含步数进度条）、命中缓存的节点（绿色标记）与出错节点（红色边框与报错条）
  - 顶部悬浮工具栏提供：同步最近工作流、适应视图（Fit to View）、退出工作流画布
- [x] **测试与门禁**：全量 19 项静态门禁全绿 + 测试通过，同步更新 `ARCHITECTURE.md` 与本文档进度，提交并推送

---

### Phase 2 — 图生图 / 局部修复 / 参考图闭环（后续阶段）
- [ ] 接入原生 `POST /upload/image` 与 `POST /upload/mask`（带内容哈希去重缓存，避免重复上传同一底图）
- [ ] 工作流模板支持角色标签与多槽位绑定：文生图主模板 / 局部修复模板（`LoadImage` + 蒙版 + `denoise`）/ 参考图模板（1~N `LoadImage` + 强度权重）
- [ ] 复用现有 `InpaintService` 焦点特写裁剪、量化蒙版与羽化回贴管线，驱动本地 ComfyUI 局部修复
- [ ] 复用现有参考图页，在绑定了参考图工作流时解除 ComfyUI 禁用提示并透传参考图与权重

### Phase 3 — 任意节点参数钉选 & 连接便利性增强（后续阶段）
- [ ] 任意节点字段钉选（Pin）：在工作流画布点击任意节点的标量/枚举字段（如 Flux `guidance`、Hires 放大倍率、ControlNet 权重），自动按 `/object_info` 类型在左侧参数页渲染控件
- [ ] 可选 HTTP 鉴权头配置（Bearer Token / Basic Auth，经 `SecretStore` 加密持久化），适配 Cloudflare Tunnel / Nginx 反代 / Comfy Cloud
- [ ] 桌面端本机端口自动探活（`8188` 等）与移动端局域网配对扫码
