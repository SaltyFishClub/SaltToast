/// ComfyUI 原生 REST + WebSocket 客户端服务。
///
/// 零第三方自定义节点依赖，直接对接 ComfyUI 原生 HTTP 端点与 `/ws` 实时通道：
/// - 服务探活：`GET /system_stats`
/// - 选项与模型清单：`GET /object_info/<class_type>`
/// - 一键捕获最近工作流：`GET /history?max_items=...`
/// - 队列提交与中断：`POST /prompt`、`POST /interrupt`、`POST /queue`
/// - 结果与拉图：`GET /history/{prompt_id}`、`GET /view`
/// - 实时步数、节点状态与潜空间预览：`WS /ws?clientId=<uuid>`
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:novelai_harness/core/diagnostics/diagnostic_logger.dart';
import 'package:novelai_harness/core/utils/http_protocol_helpers.dart';
import 'package:novelai_harness/core/utils/json_read_helpers.dart';
import 'package:novelai_harness/data/models/comfyui_models.dart';
import 'package:novelai_harness/data/services/comfyui_workflow_graph.dart';

/// ComfyUI 原生 WebSocket 实时事件会话句柄
class ComfyUiWebSocketSession {
  final WebSocket _socket;
  final StreamController<ComfyUiExecutionEvent> _controller =
      StreamController<ComfyUiExecutionEvent>.broadcast();
  StreamSubscription<Object?>? _subscription;
  bool _closed = false;

  ComfyUiWebSocketSession._(this._socket) {
    _socket.pingInterval = const Duration(seconds: 20);
    _subscription = _socket.listen(
      (Object? raw) {
        final event = ComfyUiService.parseWebSocketMessage(raw);
        if (event != null && !_controller.isClosed) {
          _controller.add(event);
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        DiagnosticLogger.logError(
          scope: 'ComfyUiWebSocketSession',
          operation: 'socketError',
          error: error,
          stackTrace: stackTrace,
        );
        if (!_controller.isClosed) {
          _controller.addError(error, stackTrace);
        }
      },
      onDone: () {
        if (!_controller.isClosed) {
          unawaited(_controller.close());
        }
      },
    );
  }

  Stream<ComfyUiExecutionEvent> get events => _controller.stream;

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _socket.close();
    } catch (error, stackTrace) {
      DiagnosticLogger.logError(
        scope: 'ComfyUiWebSocketSession',
        operation: 'closeSocket',
        error: error,
        stackTrace: stackTrace,
      );
    }
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

/// ComfyUI 原生通信服务 (无状态，可按 baseUrl 随时重建)。
class ComfyUiService {
  /// 服务基地址（已去除末尾斜杠），如 `http://127.0.0.1:8188`
  final String baseUrl;

  final http.Client _httpClient;
  final bool _ownsClient;

  ComfyUiService({required String baseUrl, http.Client? httpClient})
    : baseUrl = normalizeBaseUrl(baseUrl),
      _httpClient = httpClient ?? http.Client(),
      _ownsClient = httpClient == null;

  /// 标准化服务基地址（去空白与末尾多余斜杠）
  static String normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed.isEmpty ? 'http://127.0.0.1:8188' : trimmed;
  }

  void close() {
    if (_ownsClient) _httpClient.close();
  }

  Uri _uri(String path, [Map<String, String>? query]) {
    final parsed = Uri.parse('$baseUrl$path');
    return query == null || query.isEmpty
        ? parsed
        : parsed.replace(queryParameters: query);
  }

  /// 构建原生 `/ws?clientId=<clientId>` WebSocket 连接 URI。
  Uri buildWebSocketUri(String clientId) {
    final httpUri = Uri.parse(baseUrl);
    final wsScheme = httpUri.scheme == 'https' ? 'wss' : 'ws';
    final basePath = httpUri.path.endsWith('/')
        ? httpUri.path.substring(0, httpUri.path.length - 1)
        : httpUri.path;
    return httpUri.replace(
      scheme: wsScheme,
      path: '$basePath/ws',
      queryParameters: {'clientId': clientId},
    );
  }

  // ------------------------- 原生探测与选项目录 -------------------------

  /// 探测原生 ComfyUI 存活并读取服务器/GPU 信息 (`GET /system_stats`)。
  Future<ComfyUiServerInfo> fetchServerInfo({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final body = await _getJson('/system_stats', timeout);
    return ComfyUiServerInfo.fromSystemStats(body, baseUrl: baseUrl);
  }

  /// 按节点类名拉取单个 `/object_info/<classType>` 定义。
  Future<Map<String, dynamic>> fetchNodeObjectInfo(
    String classType, {
    Duration timeout = const Duration(seconds: 5),
  }) {
    final encoded = Uri.encodeComponent(classType);
    return _getJson('/object_info/$encoded', timeout);
  }

  /// 拉取服务器可用的采样器、调度器、LoRA 与指定节点类的全部下拉枚举选项。
  ///
  /// 固定查询 `KSampler` 与 `LoraLoader`，并按当前工作流模型组件并行查询
  /// [extraNodeClasses]（如 `CheckpointLoaderSimple`、`UNETLoader`、`DualCLIPLoader`、`VAELoader`）。
  Future<ComfyUiOptionCatalog> fetchOptionCatalog({
    Set<String> extraNodeClasses = const {},
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final classesToFetch = <String>{
      'KSampler',
      'LoraLoader',
      ...extraNodeClasses.where((c) => c.trim().isNotEmpty),
    };

    Future<(String, Map<String, dynamic>?)> fetchSafe(String cls) async {
      try {
        final body = await fetchNodeObjectInfo(cls, timeout: timeout);
        return (cls, body);
      } on ComfyUiException {
        return (cls, null);
      }
    }

    final results = await Future.wait(classesToFetch.map(fetchSafe));
    final samplers = <String>[];
    final schedulers = <String>[];
    final loras = <String>[];
    final fieldOptions = <String, List<String>>{};

    for (final (requestedClass, body) in results) {
      if (body == null || body.isEmpty) continue;
      final nodeSpec =
          asStringMap(body[requestedClass]) ??
          (body.values.isNotEmpty ? asStringMap(body.values.first) : null);
      if (nodeSpec == null) continue;

      final extracted = extractAllComboFields(nodeSpec);
      for (final entry in extracted.entries) {
        fieldOptions['$requestedClass::${entry.key}'] = entry.value;
      }

      if (requestedClass == 'KSampler') {
        samplers.addAll(extracted['sampler_name'] ?? const []);
        schedulers.addAll(extracted['scheduler'] ?? const []);
      } else if (requestedClass == 'LoraLoader') {
        loras.addAll(extracted['lora_name'] ?? const []);
      }
    }

    if (samplers.isEmpty &&
        schedulers.isEmpty &&
        loras.isEmpty &&
        fieldOptions.isEmpty) {
      throw const ComfyUiException('服务器未返回可用的 ComfyUI 节点定义 (/object_info)');
    }

    return ComfyUiOptionCatalog(
      samplers: samplers,
      schedulers: schedulers,
      loras: loras,
      fieldOptions: fieldOptions,
    );
  }

  /// 从 `/object_info/<Node>` 单节点定义中提取全部下拉枚举字段。
  ///
  /// 兼容传统格式 `[[opt1, opt2], {meta}]` 与 ComfyUI V3 格式 `['COMBO', {'options': [...]}]`。
  static Map<String, List<String>> extractAllComboFields(
    Map<Object?, Object?> nodeSpec,
  ) {
    final input = asStringMap(nodeSpec['input']);
    if (input == null) return const {};

    final result = <String, List<String>>{};
    for (final sectionKey in const ['required', 'optional']) {
      final section = asStringMap(input[sectionKey]);
      if (section == null) continue;
      for (final entry in section.entries) {
        final values = extractComboFieldValues(entry.value);
        if (values != null && values.isNotEmpty) {
          result[entry.key] = values;
        }
      }
    }
    return result;
  }

  /// 解析单个字段定义中的枚举值列表。
  static List<String>? extractComboFieldValues(Object? fieldSpec) {
    if (fieldSpec is! List<Object?> || fieldSpec.isEmpty) return null;
    final first = fieldSpec.first;
    // 经典 ComfyUI 格式: [["euler", "dpmpp_2m"], {...}]
    if (first is List<Object?>) {
      return [
        for (final item in first)
          if (item is String) item,
      ];
    }
    // 新版 COMBO 格式: ["COMBO", {"options": ["euler", "dpmpp_2m"]}]
    if (first == 'COMBO' && fieldSpec.length >= 2) {
      final meta = asStringMap(fieldSpec[1]);
      final options = meta?['options'];
      if (options is List<Object?>) {
        return [
          for (final item in options)
            if (item is String) item,
        ];
      }
    }
    return null;
  }

  // ------------------------- 工作流捕获与执行 -------------------------

  /// 拉取最近运行的历史记录 (`GET /history?max_items=...`)。
  Future<Map<String, dynamic>> fetchHistory({
    int maxItems = 5,
    Duration timeout = const Duration(seconds: 8),
  }) {
    return _getJson('/history', timeout, {'max_items': '$maxItems'});
  }

  /// 一键捕获 ComfyUI 服务器上最近一次运行的完整工作流（含 API 图与原画布坐标）。
  Future<ComfyUiWorkflowPreset> captureLatestWorkflow({
    required String id,
    String? name,
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final history = await fetchHistory(maxItems: 10, timeout: timeout);
    if (history.isEmpty) {
      throw const ComfyUiException('ComfyUI 历史记录为空，请先在 ComfyUI 中运行任意工作流一次后再捕获');
    }

    Map<String, dynamic>? latestItem;
    var bestNumber = -1;
    for (final value in history.values) {
      final item = asStringMap(value);
      if (item == null) continue;
      final promptTuple = item['prompt'];
      if (promptTuple is! List<Object?> || promptTuple.length < 3) continue;
      final number = coerceJsonDouble(promptTuple.first).toInt();
      if (latestItem == null || number >= bestNumber) {
        bestNumber = number;
        latestItem = item;
      }
    }

    if (latestItem == null) {
      throw const ComfyUiException('历史记录中未找到可执行的工作流条目');
    }

    return ComfyUiWorkflowGraph.extractPresetFromHistoryItem(
      latestItem,
      id: id,
      name: name,
    );
  }

  /// 提交编译后的 API 节点图至原生 `POST /prompt`。
  Future<ComfyUiQueuedPrompt> queuePrompt({
    required Map<String, Map<String, dynamic>> prompt,
    required String clientId,
    Map<String, dynamic>? extraData,
  }) async {
    final payload = <String, dynamic>{
      'prompt': prompt,
      'client_id': clientId,
      'extra_data': ?extraData,
    };
    final body = await _postJson('/prompt', payload);
    final promptId = body['prompt_id'] as String? ?? '';
    if (promptId.isEmpty) {
      throw const ComfyUiException('ComfyUI 未返回有效的 prompt_id');
    }
    final nodeErrors = asStringMap(body['node_errors']) ?? const {};
    return ComfyUiQueuedPrompt(
      promptId: promptId,
      number: readJsonInt(body, 'number'),
      nodeErrors: nodeErrors,
    );
  }

  /// 查询指定 `prompt_id` 的执行历史与输出 (`GET /history/{prompt_id}`)。
  ///
  /// 若任务尚未完成返回 `null`。
  Future<Map<String, dynamic>?> fetchHistoryItem(
    String promptId, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final encoded = Uri.encodeComponent(promptId);
    final body = await _getJson('/history/$encoded', timeout);
    return asStringMap(body[promptId]);
  }

  /// 通过原生 `GET /view` 拉取指定成品图片的全分辨率字节。
  Future<Uint8List> fetchViewImageBytes(
    ComfyUiOutputImageRef ref, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final response = await _run(
      () => _httpClient.get(_uri('/view', ref.toViewQuery())),
      timeout,
    );
    if (response.statusCode != 200) {
      throw ComfyUiException(
        '拉取图片失败 (HTTP ${response.statusCode})',
        isConnectionError: false,
      );
    }
    return response.bodyBytes;
  }

  /// 发送原生中断请求，立即停止当前正在推理的 ComfyUI 任务 (`POST /interrupt`)。
  Future<void> interrupt({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final response = await _run(
      () => _httpClient.post(
        _uri('/interrupt'),
        headers: const {'Content-Type': 'application/json'},
        body: '{}',
      ),
      timeout,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _buildStatusError(response.statusCode, response.body);
    }
  }

  /// 从服务端待执行队列中移除指定任务 (`POST /queue`)。
  Future<void> deleteFromQueue(
    List<String> promptIds, {
    Duration timeout = const Duration(seconds: 5),
  }) async {
    if (promptIds.isEmpty) return;
    final response = await _run(
      () => _httpClient.post(
        _uri('/queue'),
        headers: const {'Content-Type': 'application/json'},
        body: jsonEncode({'delete': promptIds}),
      ),
      timeout,
    );
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw _buildStatusError(response.statusCode, response.body);
    }
  }

  // ------------------------- 原生 WebSocket -------------------------

  /// 建立到 ComfyUI `/ws?clientId=...` 的实时 WebSocket 连接。
  Future<ComfyUiWebSocketSession> connectWebSocket(
    String clientId, {
    Duration timeout = const Duration(seconds: 8),
  }) async {
    final uri = buildWebSocketUri(clientId);
    try {
      return ComfyUiWebSocketSession._(
        await WebSocket.connect(uri.toString()).timeout(timeout),
      );
    } on TimeoutException {
      throw ComfyUiException('连接 WebSocket ($uri) 超时', isConnectionError: true);
    } on SocketException catch (e) {
      throw ComfyUiException(
        '无法连接 WebSocket ($uri: ${e.message})',
        isConnectionError: true,
      );
    } on WebSocketException catch (e) {
      throw ComfyUiException(
        'WebSocket 握手失败 ($uri: ${e.message})',
        isConnectionError: true,
      );
    }
  }

  /// 将单帧 WebSocket 消息（JSON 文本帧或二进制预览帧）解码为强类型事件。
  static ComfyUiExecutionEvent? parseWebSocketMessage(Object? raw) {
    if (raw is Uint8List) {
      return _parseBinaryPreviewFrame(raw);
    }
    if (raw is List<int>) {
      return _parseBinaryPreviewFrame(Uint8List.fromList(raw));
    }
    if (raw is! String || raw.isEmpty) return null;

    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }
    final map = asStringMap(decoded);
    if (map == null) return null;

    final type = map['type'] as String? ?? '';
    final data = asStringMap(map['data']) ?? const <String, dynamic>{};

    switch (type) {
      case 'status':
        final status = asStringMap(data['status']);
        final execInfo = asStringMap(status?['exec_info']);
        return ComfyUiStatusEvent(
          queueRemaining: execInfo != null
              ? readJsonInt(execInfo, 'queue_remaining')
              : 0,
        );
      case 'execution_start':
        final promptId = data['prompt_id'] as String? ?? '';
        if (promptId.isEmpty) return null;
        return ComfyUiExecutionStartEvent(promptId: promptId);
      case 'execution_cached':
        final promptId = data['prompt_id'] as String? ?? '';
        final rawNodes = data['nodes'];
        final nodes = <String>[
          if (rawNodes is List<Object?>)
            for (final n in rawNodes)
              if (n != null) n.toString(),
        ];
        return ComfyUiExecutionCachedEvent(promptId: promptId, nodes: nodes);
      case 'executing':
        final rawNode = data['node'];
        return ComfyUiNodeExecutingEvent(
          promptId: data['prompt_id'] as String?,
          nodeId: rawNode?.toString(),
        );
      case 'progress':
        return ComfyUiNodeProgressEvent(
          promptId: data['prompt_id'] as String?,
          nodeId: data['node']?.toString(),
          value: readJsonInt(data, 'value'),
          max: readJsonInt(data, 'max'),
        );
      case 'executed':
        final promptId = data['prompt_id'] as String? ?? '';
        final nodeId = data['node']?.toString() ?? '';
        final output = asStringMap(data['output']);
        final images = output != null
            ? ComfyUiWorkflowGraph.extractOutputImagesFromOutputs({
                nodeId: output,
              })
            : const <ComfyUiOutputImageRef>[];
        return ComfyUiNodeExecutedEvent(
          promptId: promptId,
          nodeId: nodeId,
          images: images,
        );
      case 'execution_error':
        final promptId = data['prompt_id'] as String? ?? '';
        final message =
            (data['exception_message'] as String?)?.trim() ??
            (data['exception_type'] as String?)?.trim() ??
            'ComfyUI execution error';
        return ComfyUiExecutionErrorEvent(
          promptId: promptId,
          nodeId: data['node_id']?.toString(),
          nodeType: data['node_type'] as String?,
          message: message,
        );
      case 'execution_interrupted':
        return ComfyUiExecutionInterruptedEvent(
          promptId: data['prompt_id'] as String?,
        );
      default:
        return null;
    }
  }

  /// 解析 ComfyUI WebSocket 二进制潜空间预览帧。
  ///
  /// - 类型 1 (`PREVIEW_IMAGE`): 4B eventType + 4B format(1=JPEG/2=PNG) + 图像字节
  /// - 类型 4 (`PREVIEW_IMAGE_WITH_METADATA`): 4B eventType + 4B metadataLen + metadata + 图像字节
  static ComfyUiPreviewImageEvent? _parseBinaryPreviewFrame(Uint8List bytes) {
    if (bytes.length <= 8) return null;
    final view = ByteData.sublistView(bytes);
    final eventType = view.getUint32(0);
    if (eventType == 1) {
      return ComfyUiPreviewImageEvent(imageBytes: bytes.sublist(8));
    }
    if (eventType == 4) {
      final metaLength = view.getUint32(4);
      final imageStart = 8 + metaLength;
      if (imageStart < bytes.length) {
        return ComfyUiPreviewImageEvent(imageBytes: bytes.sublist(imageStart));
      }
    }
    return null;
  }

  // ------------------------- Phase 1B 迁移前过渡兼容方法 -------------------------
  // 下方旧版 PromptToolkit Bridge 方法仅用于 Phase 1A 过渡编译，将在 Phase 1B 删除。

  Future<ComfyUiBridgeState> fetchBridgeState({
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final promptsFuture = _getJson('/pt/ai/prompt', timeout);
    final resolutionsFuture = _getJson('/pt/ai/resolution', timeout);
    final paramsFuture = _getJson('/pt/ai/params', timeout)
        .then<Map<String, dynamic>>(
          (value) => value,
          onError: (Object error, StackTrace stackTrace) {
            if (error is ComfyUiException) {
              return const <String, dynamic>{};
            }
            Error.throwWithStackTrace(error, stackTrace);
          },
        );
    final results = await Future.wait<Map<String, dynamic>>([
      promptsFuture,
      resolutionsFuture,
      paramsFuture,
    ]);
    return ComfyUiBridgeState.fromResponses(
      prompts: results[0],
      resolutions: results[1],
      params: results[2],
      baseUrl: baseUrl,
    );
  }

  Future<void> setPrompt(String nodeId, String positive) =>
      _postJson('/pt/ai/prompt/set', {'node_id': nodeId, 'positive': positive});

  Future<void> setResolution(String nodeId, int width, int height) => _postJson(
    '/pt/ai/resolution/set',
    {'node_id': nodeId, 'width': width, 'height': height},
  );

  Future<void> setParams(String nodeId, ComfyUiParamsPatch patch) {
    if (patch.isEmpty) return Future.value();
    return _postJson('/pt/ai/params/set', {
      'node_id': nodeId,
      ...patch.toJson(),
    });
  }

  Future<void> queue() => _postJson('/pt/ai/queue', const {});

  Future<List<ComfyUiBridgeImage>> latestImages({
    int limit = 5,
    Duration timeout = const Duration(seconds: 5),
  }) async {
    final body = await _getJson('/pt/ai/image/latest', timeout, {
      'limit': '$limit',
    });
    final list = body['images'];
    if (list is! List<Object?>) return const [];
    return [
      for (final e in list)
        if (asStringMap(e) case final Map<String, dynamic> map)
          ComfyUiBridgeImage.fromJson(map),
    ];
  }

  Future<Uint8List> rawImageBytes({
    int index = 0,
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final response = await _run(
      () => _httpClient.get(_uri('/pt/ai/image/raw', {'index': '$index'})),
      timeout,
    );
    if (response.statusCode != 200) {
      throw ComfyUiException(
        '拉取图片失败 (HTTP ${response.statusCode})',
        isConnectionError: false,
      );
    }
    return response.bodyBytes;
  }

  // ------------------------- HTTP 基础设施 -------------------------

  ComfyUiException _buildStatusError(int statusCode, String rawBody) {
    // 优先提取 ComfyUI /prompt 的结构化 error.message 与 node_errors 详情
    try {
      final decoded = asStringMap(jsonDecode(rawBody));
      if (decoded != null) {
        final errorObj = asStringMap(decoded['error']);
        final errMsg = (errorObj?['message'] as String?)?.trim();
        final errDetails = (errorObj?['details'] as String?)?.trim();
        final nodeErrors = asStringMap(decoded['node_errors']);
        final parts = <String>[];
        if (errMsg != null && errMsg.isNotEmpty) {
          parts.add(errMsg);
        }
        if (errDetails != null && errDetails.isNotEmpty) {
          parts.add(errDetails);
        }
        if (nodeErrors != null && nodeErrors.isNotEmpty) {
          for (final entry in nodeErrors.entries) {
            final nodeErr = asStringMap(entry.value);
            final errors = nodeErr?['errors'];
            if (errors is List<Object?> && errors.isNotEmpty) {
              final firstErr = asStringMap(errors.first);
              final msg = (firstErr?['message'] as String?)?.trim();
              final details = (firstErr?['details'] as String?)?.trim();
              final summary = [
                if (msg != null && msg.isNotEmpty) msg,
                if (details != null && details.isNotEmpty) details,
              ].join(': ');
              if (summary.isNotEmpty) {
                parts.add('#${entry.key} $summary');
                break;
              }
            }
          }
        }
        if (parts.isNotEmpty) {
          return ComfyUiException(parts.join(' — '));
        }
      }
    } on FormatException catch (error, stackTrace) {
      DiagnosticLogger.logError(
        scope: 'ComfyUiService',
        operation: 'buildStatusError.decodeJson',
        error: error,
        stackTrace: stackTrace,
      );
    }

    final detail = extractHttpErrorMessage(
      rawBody,
      acceptTopLevelMessage: false,
      emptyFallback: '',
    );
    return ComfyUiException(
      detail.isEmpty || detail == rawBody.trim()
          ? (rawBody.trim().startsWith('{') && detail.isNotEmpty
                ? detail
                : 'HTTP $statusCode')
          : detail,
    );
  }

  Future<Map<String, dynamic>> _getJson(
    String path,
    Duration timeout, [
    Map<String, String>? query,
  ]) async {
    final decoded = await getJsonWithStatusMapping<ComfyUiException>(
      client: _httpClient,
      uri: _uri(path, query),
      timeout: timeout,
      statusPrefixBuilder: (code) => 'HTTP $code',
      invalidJsonMessage: '响应不是有效的 JSON 对象',
      timeoutMessage: '连接 $baseUrl 超时',
      failurePrefix: '无法连接 $baseUrl',
      exceptionBuilder: (message, {statusCode}) => ComfyUiException(message),
      expectJsonObject: true,
      timeoutExceptionBuilder: () =>
          ComfyUiException('连接 $baseUrl 超时', isConnectionError: true),
      clientExceptionBuilder: (e) => ComfyUiException(
        '无法连接 $baseUrl (${e.message})',
        isConnectionError: true,
      ),
      statusErrorBuilder: _buildStatusError,
      formatExceptionBuilder: (_, _) =>
          const ComfyUiException('响应不是有效的 JSON 对象'),
    );
    return asStringMap(decoded) ?? const <String, dynamic>{};
  }

  Future<Map<String, dynamic>> _postJson(
    String path,
    Map<String, dynamic> body,
  ) {
    return postJsonObjectWithStatusMapping<ComfyUiException>(
      client: _httpClient,
      uri: _uri(path),
      headers: const {'Content-Type': 'application/json'},
      body: body,
      timeout: const Duration(seconds: 10),
      statusPrefixBuilder: (code) => 'HTTP $code',
      invalidJsonMessage: '响应不是有效的 JSON 对象',
      timeoutMessage: '连接 $baseUrl 超时',
      failurePrefix: '无法连接 $baseUrl',
      exceptionBuilder: (message, {statusCode}) => ComfyUiException(message),
      timeoutExceptionBuilder: () =>
          ComfyUiException('连接 $baseUrl 超时', isConnectionError: true),
      clientExceptionBuilder: (e) => ComfyUiException(
        '无法连接 $baseUrl (${e.message})',
        isConnectionError: true,
      ),
      statusErrorBuilder: _buildStatusError,
      formatExceptionBuilder: (_, _) =>
          const ComfyUiException('响应不是有效的 JSON 对象'),
    );
  }

  /// 执行请求并统一把连接层异常翻译成 [ComfyUiException]
  Future<http.Response> _run(
    Future<http.Response> Function() action,
    Duration timeout,
  ) async {
    try {
      return await action().timeout(timeout);
    } on TimeoutException {
      throw ComfyUiException('连接 $baseUrl 超时', isConnectionError: true);
    } on http.ClientException catch (e) {
      throw ComfyUiException(
        '无法连接 $baseUrl (${e.message})',
        isConnectionError: true,
      );
    }
  }
}
