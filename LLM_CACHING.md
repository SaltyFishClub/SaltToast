# LLM 提示缓存

## 请求策略

模型设置中的 `cacheConfig`（`LlmCacheConfig`）由 `LlmModelConfig` 持久化，经 `LlmProviderFactory` 注入 `OpenAiCompatibleProvider`（覆盖 Chat Completions、Anthropic Messages 与 OpenAI Responses 三类执行器）及 `GoogleInteractionsProvider`，由 `PromptCachePolicy` 按端点与模式构建缓存提示字段与会话亲和请求头（设计参考开源项目 [pi](https://github.com/earendil-works/pi) 的缓存策略与互斥用量口径）。

- **自动（`LlmCacheMode.auto`）**：
  - 原生 Anthropic Messages 端点（`/messages`）自动解析为 `anthropic` 模式，原生 OpenAI Responses 端点（`/responses`）自动解析为 `openai` 模式；
  - Chat Completions 端点仅在可信官方主机自动启用：`api.openai.com` 发送会话级 `prompt_cache_key`（最多 64 个 Unicode 码点），`api.anthropic.com` 与 `openrouter.ai` 的 `anthropic/` 模型发送 Anthropic `cache_control` 标记。未知中转站不猜测格式，不因模型名包含 GPT/Claude/Gemini 就注入供应商专有字段。
- **OpenAI（`LlmCacheMode.openai`）**：
  - 适用于 Chat Completions 兼容代理与原生 OpenAI Responses；发送会话键 `prompt_cache_key`，选择长保留（`LlmCacheRetention.long`）时增加 `prompt_cache_retention: "24h"`。
  - 原生 Anthropic `/messages` 执行器不会写入 OpenAI 专属字段。
- **Anthropic（`LlmCacheMode.anthropic`）**：
  - 在顶层 `system`（原生 `/messages`）或首条 `system`/`developer` 消息末尾文本块、最后一个工具定义，以及最后一条可标记会话消息（`user` / `assistant` / `tool`）的最后一个 `text` / `image` / `tool_result` 块上添加 `cache_control: {type: "ephemeral"}`；选择长保留时增加 `ttl: "1h"`。每次仅修改本次请求新建的 JSON，不修改原始会话或工具注册表。
  - 原生 OpenAI `/responses` 执行器不会写入依赖 `messages` 结构的 Anthropic `cache_control`。
- **关闭（`LlmCacheMode.off`）**：只停止客户端缓存提示字段与会话亲和请求头，不关闭服务端隐式缓存。
- **会话亲和请求头（`LlmCacheAffinity`）**：
  - 默认 `off`（按端点自动）：`openrouter.ai` 自动发送 `x-session-id`，`/responses` 端点自动发送 OpenAI 亲和头（`session_id` / `x-client-request-id` / `x-session-affinity`），未知中转站不发送；
  - `disabled`：强制不发送任何会话亲和请求头；
  - `openai` / `openrouter`：强制发送对应格式的会话亲和请求头（非官方 Google Interactions 中转端点亦遵循该头策略；官方 Google 端点不附加）。
- **保守降级与字段熔断**：
  - 相比 `pi` 的部分兼容端点长缓存推断，本项目更保守：未知中转站须显式选择格式才发送缓存字段，长保留时间（`24h` / `1h`）可能改变计费，默认关闭。
  - 对明确返回 HTTP 400 且拒绝缓存键、保留字段或 `tools.cache_control` 的端点，通过 `EndpointCapabilityCache` 按完整端点、模型与字段隔离记录并逐项降级重试，避免非法值误记为能力不支持。

`cached_tokens: 0` 只表示上游报告零命中，不证明请求最优，也不证明服务端不支持缓存。客户端提示不能保证网关保留字段、维持路由亲和、返回真实计费统计或提供折扣；缺字段不能推断为零。

## 前缀稳定性与图片

- 系统提示词和工具列表在单次 `send()` 的工具循环内保持不变，会话键来自 `recorder.sessionId` 而非每次请求的时间戳；请求侧已不再向助手消息正文注入 `[回复 #N]` 前缀（仅在流式/存储清洗阶段剥离模型偶发回显），避免污染前缀缓存。
- 图片默认遵守 `imageEpoch` 单次展示约束：下一次 `send()` 将旧图折叠为固定占位符（替换会改变从图片位置起的前缀，之后占位符保持稳定）；用户亦可按需配置滑动保留窗口 `agentRetainedHistoryImages`（滞后高水位批量折叠）或全量保留 `agentPersistentImages`，单次 `send()` 内的活跃工具图数量仍受 `maxActiveToolImagesPerSend`（默认 4）约束。不得为提高命中率而违背上述策略重复发送历史图片。
- Google Gemini Interactions API 通过 `HarnessMidConversationAnchor` 追踪中段系统提示与工具集合增量变更，避免无必要地重发完整前文破坏前缀缓存。

## 用量口径与缓存击穿诊断

- **互斥输入口径**：与 `pi` 一致，`input` 为未缓存输入，`cacheRead` / `cacheWrite` 为互斥输入类别；命中率 = `cacheRead / (input + cacheRead + cacheWrite)`，全缓存输入为 100%。
- **多协议解析规则**：
  - **Chat Completions**：缓存读取优先级 `prompt_tokens_details.cached_tokens` → `prompt_cache_hit_tokens` → 顶层 `cached_tokens`（零为有效读数，别名不相加）；缓存写入读取 `prompt_tokens_details.cache_write_tokens`；`input = max(0, prompt_tokens - cacheRead - cacheWrite)`；顶层 `usage` 优先，缺失时回退 `choices[0].usage`；`completion_tokens` 已含 reasoning，不重复相加。
  - **Anthropic Messages**：读取 `cache_read_input_tokens` 与 `cache_creation_input_tokens`，`input_tokens` 本身为未缓存输入。
  - **OpenAI Responses**：读取 `input_tokens_details.cached_tokens`，`input = max(0, input_tokens - cacheRead)`。
  - **Google Interactions**：读取 `total_cached_tokens`（回退 `cached_tokens`），`input = max(0, totalInput + toolUseInput - cacheRead)`。
  - `usage` 事件为请求级累计快照，Harness 取最后一个，不逐块相加；不拿不一致的 `total_tokens` 差额猜测缓存。
- **报告完整性标记**：`cacheReadReported` 区分「明确报告 0」与「上游未报告字段」。聚合统计中只要有输入请求未报告，就不显示看似精确的命中率；有已知缓存读数时显示「部分报告」，否则显示「未报告」。
- **会话级缓存击穿诊断（`cache_stats.dart`）**：`analyzeSessionCacheMisses` 沿助手消息时间线对比预期可缓存前缀与实际 `cacheRead`，以噪声阈值 `1024` Token 与默认短 TTL `5` 分钟归因为「模型/服务商切换」「闲置超时（TTL 过期）」或「前缀变动或网关路由漂移」，并在上下文压缩边界自动重置基线。

## 旧数据兼容

新用量 JSON 带 `inputAccounting: "exclusive"`，账本版本升级为 `2`。旧本应用 v1 账本及早期 `api: "openai-chat"` 会话曾把总输入存入 `input`：读取时减去已记录的缓存一次。新标记防止重复减去；外部 Pi 会话维持既有互斥口径，不做该迁移。原始 JSONL 不重写，旧账本只在下一次正常记账时按原子落盘流程保存。

旧日志没有原始 `usage`，因此无法恢复漏掉的缓存读写或判断历史零是否明确报告，不伪造历史命中。
